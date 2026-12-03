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

    // Where a logs folder that other accounts could change was moved, so the app can report it once logging runs.
    internal static string? SetAsideLogsDirectory { get; private set; }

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
            var commonAppData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            if (string.IsNullOrWhiteSpace(commonAppData))
                throw new InvalidOperationException("Could not resolve the system ProgramData directory.");

            // Lock down the product directory (owner + admin/SYSTEM-only ACL) before creating state inside it.
            var productDirectory = Path.Combine(commonAppData, ProductName);
            EnsureRealDirectory(productDirectory);
            RestrictDirectory(productDirectory);

            var stateDirectory = Path.Combine(productDirectory, "state");
            EnsureRealDirectory(stateDirectory);
            RestrictDirectory(stateDirectory);

            // Re-verify no reparse point appeared during the create/restrict window; fail closed.
            EnsureRealDirectory(productDirectory);
            EnsureRealDirectory(stateDirectory);
            return stateDirectory;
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
        if (string.IsNullOrWhiteSpace(commonAppData))
            throw new InvalidOperationException("Could not resolve the system ProgramData directory.");

        var productDirectory = Path.Combine(commonAppData, ProductName);
        if (!IsRealDirectory(productDirectory))
            CreateAdminOnlySecurity(reader: null).CreateDirectory(productDirectory);
        // Scripts run on their own may have created it with the ProgramData ACL, which lets users add entries but not remove them.
        if (!HasSecurity(productDirectory, s => IsOwnedByAdministratorsOrSystem(s) && !LetsOthersRemoveEntries(s)))
            throw new InvalidOperationException(
                $"Refusing to keep logs in {productDirectory}: an account other than Administrators or SYSTEM owns it or may delete entries in it.");

        var logsDirectory = Path.Combine(productDirectory, "logs");
        if (IsRealDirectory(logsDirectory) && !HasSecurity(logsDirectory, IsAdminOnly))
        {
            // A folder this code did not create, such as one from a Debloat run, keeps its files but is no longer written to.
            var setAside = Path.Combine(productDirectory,
                "logs." + DateTime.Now.ToString("yyyyMMdd-HHmmss-fff", CultureInfo.InvariantCulture));
            Directory.Move(logsDirectory, setAside);
            SetAsideLogsDirectory = setAside;
        }

        if (!IsRealDirectory(logsDirectory))
        {
            using var identity = WindowsIdentity.GetCurrent();
            // Read access for the signed-in user lets Explorer, which runs without elevation, open the folder.
            CreateAdminOnlySecurity(identity.User).CreateDirectory(logsDirectory);
        }

        // Creation succeeds without a word when the folder appeared in the meantime, so check what is there now.
        if (!HasSecurity(logsDirectory, IsAdminOnly))
            throw new InvalidOperationException(
                $"Refusing to use {logsDirectory}: an account other than Administrators or SYSTEM created it or may change it.");
        return logsDirectory;
    }

    // False when nothing is there; a reparse point is refused, so nothing is read or written through a link.
    private static bool IsRealDirectory(string path)
    {
        var directory = new DirectoryInfo(path);
        if (!directory.Exists)
            return false;
        if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new InvalidOperationException($"Refusing to use a reparse point for logs: {path}");
        return true;
    }

    // Reading the ACL follows a link that replaced the folder after the first check, so the check runs again afterwards.
    private static bool HasSecurity(string path, Func<DirectorySecurity, bool> test) =>
        IsRealDirectory(path) && test(new DirectoryInfo(path).GetAccessControl()) && IsRealDirectory(path);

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

    private static void EnsureRealDirectory(string path)
    {
        Directory.CreateDirectory(path);
        var directory = new DirectoryInfo(path);
        if ((directory.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new InvalidOperationException($"Refusing to use a reparse point for protected state: {path}");
    }

    private static void RestrictDirectory(string path) =>
        new DirectoryInfo(path).SetAccessControl(CreateAdminOnlySecurity(reader: null));
}
