using System.Globalization;
using System.Security.AccessControl;
using System.Security.Principal;
using Serilog;

namespace PleaseTweakWindows.Services;

internal static class AppPaths
{
    private static readonly object ProtectedDirectoryLock = new();
    private static readonly Lazy<bool> IsElevated = new(() => new AdminChecker().IsRunningAsAdministrator());
    // Hidden and system entries count too; a folder that cannot be listed is not trusted.
    private static readonly EnumerationOptions AllEntries = new() { AttributesToSkip = 0, IgnoreInaccessible = false };

    // Shared identifier for storage paths, logs, dialogs, and the HTTP user agent.
    public const string ProductName = "PleaseTweakWindows";
    private const string LogsFolder = "logs";
    private const string StateFolder = "state";
    private const string ScriptsFolderPrefix = ProductName + ".scripts-";

    // Tests redirect logs to a temporary folder so a test run never writes to the application's log folders.
    // The application itself never sets this.
    internal static string? LogsDirectoryOverride { get; set; }

    // Where the last entry that another account could change was moved, so the app can report it once logging runs.
    internal static string? SetAsidePath { get; private set; }

    public static string GetLogsDirectory()
    {
        if (LogsDirectoryOverride is { } overrideDirectory)
        {
            Directory.CreateDirectory(overrideDirectory);
            return overrideDirectory;
        }

        // Without elevation the app stops at the "run as administrator" message, and its own profile is safe for that log.
        if (!OperatingSystem.IsWindows() || !IsElevated.Value)
            return GetUserLogsDirectory();

        lock (ProtectedDirectoryLock)
        {
            return GetProtectedLogsDirectory(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData));
        }
    }

    public static string GetStateDirectory()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("Protected persistent state is available only on Windows.");

        lock (ProtectedDirectoryLock)
        {
            return GetProtectedStateDirectory(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData));
        }
    }

    // True when only Administrators and SYSTEM own and may change the folder; other accounts may at most read it.
    internal static bool IsAdminOnly(DirectorySecurity security) =>
        security.AreAccessRulesProtected && OthersMayOnlyRead(security);

    // True when Administrators or SYSTEM own the file or folder and every other account may at most read it.
    internal static bool OthersMayOnlyRead(FileSystemSecurity security)
    {
        if (!IsOwnedByAdministratorsOrSystem(security))
            return false;

        const FileSystemRights read = FileSystemRights.ReadAndExecute | FileSystemRights.Synchronize;
        foreach (FileSystemAccessRule rule in security.GetAccessRules(true, true, typeof(SecurityIdentifier)))
        {
            if (rule.AccessControlType == AccessControlType.Allow &&
                !IsAdministratorsOrSystem(rule.IdentityReference) &&
                (rule.FileSystemRights & ~read) != 0)
                return false;
        }
        return true;
    }

    // True when Administrators or SYSTEM own the folder and no other account may rename, empty or re-permission it.
    internal static bool OnlyAdministratorsCanReplace(DirectorySecurity security) =>
        IsOwnedByAdministratorsOrSystem(security) && !LetsOthersRemoveEntries(security);

    // True when another account may delete or rename entries in the folder, or change the folder itself.
    internal static bool LetsOthersRemoveEntries(DirectorySecurity security)
    {
        const FileSystemRights remove = FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles |
            FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership;
        const int genericAll = 0x10000000;
        foreach (FileSystemAccessRule rule in security.GetAccessRules(true, true, typeof(SecurityIdentifier)))
        {
            // Inherit-only entries apply to new children, not to the folder itself.
            if (rule.AccessControlType != AccessControlType.Allow ||
                (rule.PropagationFlags & PropagationFlags.InheritOnly) != 0 ||
                IsAdministratorsOrSystem(rule.IdentityReference))
                continue;
            if ((rule.FileSystemRights & remove) != 0 || ((int)rule.FileSystemRights & genericAll) != 0)
                return true;
        }
        return false;
    }

    private static string GetUserLogsDirectory()
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var candidates = string.IsNullOrWhiteSpace(localAppData)
            ? [Path.Combine(Path.GetTempPath(), ProductName, "logs")]
            : new[]
            {
                Path.Combine(localAppData, ProductName, "logs"),
                Path.Combine(Path.GetTempPath(), ProductName, "logs")
            };

        foreach (var candidate in candidates)
        {
            try
            {
                Directory.CreateDirectory(candidate);
                return candidate;
            }
            catch
            {
                // Try the next writable logging location.
            }
        }

        throw new InvalidOperationException("Could not create a writable log directory.");
    }

    // The elevated app and its scripts write here, so no other account may plant a file or a link in it.
    internal static string GetProtectedLogsDirectory(string commonAppData)
    {
        var productDirectory = GetProductDirectory(commonAppData);
        using var identity = WindowsIdentity.GetCurrent();
        // Debloat's persistent removal resets this ACL while the app's log file is open, and an open file keeps the
        // folder from being renamed, so a folder holding only what Administrators or SYSTEM wrote is locked again in
        // place. The signed-in user may read it, so that Explorer, which runs without elevation, can open it. A locked
        // folder is searched for links too, because the check of a locked product folder leaves them to this one.
        return GetAdminOnlyDirectory(Path.Combine(productDirectory, LogsFolder),
            path => (HasSecurity(path, IsAdminOnly) && HoldsNoLinks(new DirectoryInfo(path), skip: [])) || IsAdminTree(path),
            identity.User, setAsideAs: NextToProduct(commonAppData, LogsFolder));
    }

    // Restore Default writes the registry paths and values recorded here as administrator, so the folder and every
    // entry in it must come from Administrators or SYSTEM. The ACL need not be protected yet: Debloat's persistent
    // removal resets every ACL below the product folder, and the folder is locked again in place.
    internal static string GetProtectedStateDirectory(string commonAppData)
    {
        var productDirectory = GetProductDirectory(commonAppData);
        return GetAdminOnlyDirectory(Path.Combine(productDirectory, StateFolder), IsAdminTree, reader: null,
            setAsideAs: NextToProduct(commonAppData, StateFolder));
    }

    // The extracted scripts run as administrator, so no other account may change, rename or replace them. The user's
    // temp folder will not do: the user may rename any folder in it and put another in its place, whatever ACL that
    // folder has. It lies next to the product folder, because Debloat resets every ACL below that one.
    internal static string CreateScriptsDirectory(string commonAppData)
    {
        if (string.IsNullOrWhiteSpace(commonAppData))
            throw new InvalidOperationException("Could not resolve the system ProgramData directory.");
        using var identity = WindowsIdentity.GetCurrent();
        var path = Path.Combine(commonAppData, ScriptsFolderPrefix + Guid.NewGuid().ToString("N"));
        CreateAdminOnlySecurity(identity.User).CreateDirectory(path);
        // Creation succeeds without a word when something was there already, so check what is there now.
        if (!IsAdminOnlyDirectory(path))
            throw new InvalidOperationException(
                $"Refusing to use {path}: an account other than Administrators or SYSTEM may change it.");
        return path;
    }

    internal static string[] GetScriptsDirectories(string commonAppData) =>
        Directory.GetDirectories(commonAppData, ScriptsFolderPrefix + "*");

    internal static bool IsAdminOnlyDirectory(string path) => HasSecurity(path, IsAdminOnly);

    // Scripts run on their own create this folder with the ProgramData ACL, which lets users add entries but not
    // remove them. Debloat runs a SYSTEM task from it and resets every ACL below it, so such a folder is locked in
    // place only if nothing in it is a link and everything outside logs and state, which are checked next, comes
    // from Administrators or SYSTEM.
    private static string GetProductDirectory(string commonAppData)
    {
        if (string.IsNullOrWhiteSpace(commonAppData))
            throw new InvalidOperationException("Could not resolve the system ProgramData directory.");
        var productDirectory = Path.Combine(commonAppData, ProductName);
        // A locked folder takes no entries from other accounts, so only links are looked for in it, outside logs and
        // state: earlier versions locked it in place without looking, and Debloat's recursive icacls and Remove-Item
        // run on what it holds.
        var locked = HasSecurity(productDirectory, IsAdminOnly);
        return GetAdminOnlyDirectory(productDirectory,
            path => HasSecurity(path, OnlyAdministratorsCanReplace) && (locked
                ? HoldsNoLinks(new DirectoryInfo(path), skip: [LogsFolder, StateFolder])
                : HoldsOnlyAdminEntries(new DirectoryInfo(path), checkedLater: [LogsFolder, StateFolder])),
            reader: null, setAsideAs: productDirectory);
    }

    // logs and state are set aside next to the product folder, not in it: Debloat's recursive icacls and Remove-Item
    // run on everything in the product folder, a link that was only renamed included.
    private static string NextToProduct(string commonAppData, string folder) =>
        Path.Combine(commonAppData, ProductName + "." + folder);

    // Nothing in the folder, at any depth, is a link; the entries named in skip are left to their own checks.
    private static bool HoldsNoLinks(DirectoryInfo directory, string[] skip)
    {
        try
        {
            foreach (var entry in directory.EnumerateFileSystemInfos("*", AllEntries))
            {
                if (skip.Contains(entry.Name, StringComparer.OrdinalIgnoreCase))
                    continue;
                if ((entry.Attributes & FileAttributes.ReparsePoint) != 0 ||
                    (entry is DirectoryInfo subdirectory && !HoldsNoLinks(subdirectory, [])))
                    return false;
            }
            return true;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
        catch (DirectoryNotFoundException)
        {
            // Removed meanwhile, so nothing in it is left to follow.
            return true;
        }
    }

    // Whatever is at path and fails keep, such as a link, a file or a folder another account owns, is moved to
    // setAsideAs plus a suffix rather than refused, so that another account cannot keep the app from starting by
    // creating it first.
    private static string GetAdminOnlyDirectory(string path, Func<string, bool> keep, SecurityIdentifier? reader,
        string setAsideAs)
    {
        var kept = keep(path);
        if (kept && !HasSecurity(path, IsAdminOnly))
        {
            // No other account can rename or replace a folder that passed keep, so the new ACL lands on that folder.
            RestrictDirectory(path, reader);
            // Other accounts may have added entries until now, so keep must also hold for what is there after the lock.
            kept = keep(path);
        }

        if (!kept)
        {
            if (Path.Exists(path))
                SetAsidePath = MoveAside(path, setAsideAs);
            CreateAdminOnlySecurity(reader).CreateDirectory(path);
        }

        // Creation succeeds without a word when something appeared in the meantime, so check what is there now.
        if (!HasSecurity(path, IsAdminOnly))
            throw new InvalidOperationException(
                $"Refusing to use {path}: an account other than Administrators or SYSTEM replaced it or may change it.");
        return path;
    }

    private static string MoveAside(string path, string setAsideAs)
    {
        // The random part keeps another account from blocking the move by creating the new name first.
        var setAside = setAsideAs + "." + DateTime.Now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture) +
            "-" + Guid.NewGuid().ToString("N");
        // Directory.Move renames a file or a link itself and leaves the target of a link alone.
        Directory.Move(path, setAside);
        // Before logging is configured this goes nowhere, so the app also reports SetAsidePath once it is.
        Log.Warning("Moved {Path}, which another account could change, to {SetAside}", path, setAside);
        return setAside;
    }

    // The folder and everything in it come from Administrators or SYSTEM, other accounts may at most read them, and
    // nothing in it is a link.
    private static bool IsAdminTree(string path) =>
        HasSecurity(path, OthersMayOnlyRead) && HoldsOnlyAdminEntries(new DirectoryInfo(path));

    // Entries put in the folder while its ACL still let other accounts add them keep their owner and ACL when it is
    // locked. In the subfolders named in checkedLater, which get their own checks, only links are looked for.
    private static bool HoldsOnlyAdminEntries(DirectoryInfo directory, bool checkEntries = true, string[]? checkedLater = null)
    {
        try
        {
            foreach (var entry in directory.EnumerateFileSystemInfos("*", AllEntries))
            {
                if ((entry.Attributes & FileAttributes.ReparsePoint) != 0)
                    return false;
                var checkedOnItsOwn = entry is DirectoryInfo &&
                    checkedLater?.Contains(entry.Name, StringComparer.OrdinalIgnoreCase) == true;
                var checkEntry = checkEntries && !checkedOnItsOwn;
                if ((checkEntry && !IsAdminEntry(entry)) ||
                    (entry is DirectoryInfo subdirectory && !HoldsOnlyAdminEntries(subdirectory, checkEntry)))
                    return false;
            }
            return true;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
        catch (DirectoryNotFoundException)
        {
            // Removed meanwhile, so nothing in it is left to read.
            return true;
        }
    }

    // An entry that vanished meanwhile, such as a state file being replaced by a script, is no longer there to be read.
    private static bool IsAdminEntry(FileSystemInfo entry)
    {
        try
        {
            return OthersMayOnlyRead(entry is DirectoryInfo directory
                ? directory.GetAccessControl()
                : ((FileInfo)entry).GetAccessControl());
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            return true;
        }
    }

    // A folder, not a file or a link, so nothing is read or changed through a link.
    private static bool IsRealDirectory(string path)
    {
        var directory = new DirectoryInfo(path);
        return directory.Exists && (directory.Attributes & FileAttributes.ReparsePoint) == 0;
    }

    // Reading the ACL follows a link that replaced the folder after the first check, so the check runs again afterwards.
    private static bool HasSecurity(string path, Func<DirectorySecurity, bool> test)
    {
        if (!IsRealDirectory(path))
            return false;
        try
        {
            return test(new DirectoryInfo(path).GetAccessControl()) && IsRealDirectory(path);
        }
        catch (UnauthorizedAccessException)
        {
            // This app never sets an ACL that keeps Administrators from reading it.
            return false;
        }
    }

    private static bool IsOwnedByAdministratorsOrSystem(FileSystemSecurity security) =>
        security.GetOwner(typeof(SecurityIdentifier)) is { } owner && IsAdministratorsOrSystem(owner);

    private static bool IsAdministratorsOrSystem(IdentityReference identity) =>
        identity is SecurityIdentifier sid &&
        (sid.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid) || sid.IsWellKnown(WellKnownSidType.LocalSystemSid));

    private static DirectorySecurity CreateAdminOnlySecurity(SecurityIdentifier? reader)
    {
        var administrators = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        var localSystem = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        var inheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;

        var security = new DirectorySecurity();
        security.SetOwner(administrators);
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(
            administrators, FileSystemRights.FullControl, inheritance,
            PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            localSystem, FileSystemRights.FullControl, inheritance,
            PropagationFlags.None, AccessControlType.Allow));
        if (reader != null && !IsAdministratorsOrSystem(reader))
            security.AddAccessRule(new FileSystemAccessRule(
                reader, FileSystemRights.ReadAndExecute, inheritance,
                PropagationFlags.None, AccessControlType.Allow));
        return security;
    }

    private static void RestrictDirectory(string path, SecurityIdentifier? reader) =>
        new DirectoryInfo(path).SetAccessControl(CreateAdminOnlySecurity(reader));
}
