using System.Globalization;
using System.Security.AccessControl;
using System.Security.Principal;

namespace PleaseTweakWindows.Services;

internal static class AppPaths
{
    private static readonly object ProtectedDirectoryLock = new();
    private static readonly Lazy<bool> IsElevated = new(() => new AdminChecker().IsRunningAsAdministrator());

    // Shared identifier for storage paths, logs, dialogs, and the HTTP user agent.
    public const string ProductName = "PleaseTweakWindows";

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
            var productDirectory = GetProductDirectory(
                Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData));
            // The elevated scripts read rollback state back from here, so a folder another account owns is not reused.
            return GetAdminOnlyDirectory(Path.Combine(productDirectory, "state"), OnlyAdministratorsCanReplace, reader: null);
        }
    }

    // True when only Administrators and SYSTEM own and may change the folder; other accounts may at most read it.
    internal static bool IsAdminOnly(DirectorySecurity security)
    {
        if (!security.AreAccessRulesProtected || !IsOwnedByAdministratorsOrSystem(security))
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
        // A logs folder this code did not create, such as one from a Debloat run, may hold entries another account
        // planted, so it is set aside instead of locked in place. The signed-in user may read the new one, so that
        // Explorer, which runs without elevation, can open it.
        return GetAdminOnlyDirectory(Path.Combine(productDirectory, "logs"), IsAdminOnly, identity.User);
    }

    // Scripts run on their own create this folder with the ProgramData ACL, which lets users add entries but not remove them.
    private static string GetProductDirectory(string commonAppData)
    {
        if (string.IsNullOrWhiteSpace(commonAppData))
            throw new InvalidOperationException("Could not resolve the system ProgramData directory.");
        return GetAdminOnlyDirectory(Path.Combine(commonAppData, ProductName), OnlyAdministratorsCanReplace, reader: null);
    }

    // Whatever is at path and fails keep, such as a link, a file or a folder another account owns, is renamed aside
    // rather than refused, so that another account cannot keep the app from starting by creating it first.
    private static string GetAdminOnlyDirectory(string path, Func<DirectorySecurity, bool> keep, SecurityIdentifier? reader)
    {
        if (!HasSecurity(path, keep))
        {
            if (Path.Exists(path))
                SetAsidePath = MoveAside(path);
            CreateAdminOnlySecurity(reader).CreateDirectory(path);
        }
        else if (!HasSecurity(path, IsAdminOnly))
        {
            // No other account can rename or replace a folder that passed keep, so the new ACL lands on that folder.
            RestrictDirectory(path);
        }

        // Creation succeeds without a word when something appeared in the meantime, so check what is there now.
        if (!HasSecurity(path, IsAdminOnly))
            throw new InvalidOperationException(
                $"Refusing to use {path}: an account other than Administrators or SYSTEM replaced it or may change it.");
        return path;
    }

    private static string MoveAside(string path)
    {
        // The random part keeps another account from blocking the rename by creating the new name first.
        var setAside = path + "." + DateTime.Now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture) +
            "-" + Guid.NewGuid().ToString("N");
        // Directory.Move renames a file or a link itself and leaves the target of a link alone.
        Directory.Move(path, setAside);
        return setAside;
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

    private static bool IsOwnedByAdministratorsOrSystem(DirectorySecurity security) =>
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

    private static void RestrictDirectory(string path) =>
        new DirectoryInfo(path).SetAccessControl(CreateAdminOnlySecurity(reader: null));
}
