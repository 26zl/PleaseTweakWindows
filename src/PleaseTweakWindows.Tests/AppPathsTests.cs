using System.Security.AccessControl;
using System.Security.Principal;
using FluentAssertions;
using PleaseTweakWindows.Services;
using Xunit;

namespace PleaseTweakWindows.Tests;

public class AppPathsTests
{
    private const InheritanceFlags FoldersAndFiles = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
    private const string SetAsideSuffix = @"\.\d{8}-\d{6}-[0-9a-f]{32}$";
    private static readonly SecurityIdentifier Administrators = new(WellKnownSidType.BuiltinAdministratorsSid, null);
    private static readonly SecurityIdentifier LocalSystem = new(WellKnownSidType.LocalSystemSid, null);
    private static readonly SecurityIdentifier Users = new(WellKnownSidType.BuiltinUsersSid, null);
    private static readonly SecurityIdentifier CreatorOwner = new(WellKnownSidType.CreatorOwnerSid, null);
    private static readonly SecurityIdentifier SomeUser = new("S-1-5-21-1111111111-2222222222-3333333333-1001");

    [Fact]
    public void IsAdminOnly_AcceptsAdministratorsAndSystemWithAReadOnlyUser()
    {
        var security = Acl(Administrators, isProtected: true,
            (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (SomeUser, FileSystemRights.ReadAndExecute, FoldersAndFiles, PropagationFlags.None));

        AppPaths.IsAdminOnly(security).Should().BeTrue();
    }

    [Fact]
    public void IsAdminOnly_RejectsAnotherOwnerAnInheritedAclAndWriteAccessForOthers()
    {
        var administrators = (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None);

        AppPaths.IsAdminOnly(Acl(SomeUser, isProtected: true, administrators)).Should().BeFalse();
        AppPaths.IsAdminOnly(Acl(Administrators, isProtected: false, administrators)).Should().BeFalse();
        AppPaths.IsAdminOnly(Acl(Administrators, isProtected: true, administrators,
            (Users, FileSystemRights.CreateFiles, InheritanceFlags.ContainerInherit, PropagationFlags.None))).Should().BeFalse();
        AppPaths.IsAdminOnly(Acl(Administrators, isProtected: true, administrators,
            (SomeUser, FileSystemRights.Modify, FoldersAndFiles, PropagationFlags.None))).Should().BeFalse();
    }

    [Fact]
    public void LetsOthersRemoveEntries_AcceptsWhatAFolderInheritsFromProgramData()
    {
        AppPaths.LetsOthersRemoveEntries(ProgramDataAcl(Administrators)).Should().BeFalse();
    }

    [Theory]
    [InlineData(FileSystemRights.Delete)]
    [InlineData(FileSystemRights.DeleteSubdirectoriesAndFiles)]
    [InlineData(FileSystemRights.ChangePermissions)]
    [InlineData(FileSystemRights.TakeOwnership)]
    [InlineData(FileSystemRights.Modify)]
    public void LetsOthersRemoveEntries_FlagsRightsThatRemoveOrReplaceEntries(FileSystemRights rights)
    {
        var security = Acl(Administrators, isProtected: true,
            (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (Users, rights, FoldersAndFiles, PropagationFlags.None));

        AppPaths.LetsOthersRemoveEntries(security).Should().BeTrue();
    }

    [Fact]
    public void OnlyAdministratorsCanReplace_KeepsAnAdministratorsFolderWithTheProgramDataAclButNotAUsersFolder()
    {
        // Locked in place: Users may add entries but cannot rename or empty the folder.
        AppPaths.OnlyAdministratorsCanReplace(ProgramDataAcl(Administrators)).Should().BeTrue();
        AppPaths.IsAdminOnly(ProgramDataAcl(Administrators)).Should().BeFalse();

        // Renamed aside: the standard user who created the folder first owns it.
        AppPaths.OnlyAdministratorsCanReplace(ProgramDataAcl(SomeUser)).Should().BeFalse();

        var removable = ProgramDataAcl(Administrators);
        removable.AddAccessRule(new FileSystemAccessRule(Users, FileSystemRights.Delete, AccessControlType.Allow));
        AppPaths.OnlyAdministratorsCanReplace(removable).Should().BeFalse();
    }

    [Fact]
    public void ProtectedLogsDirectory_IsCreatedForAdministratorsAndSystemAndReused()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);

            logs.Should().Be(Path.Combine(root, AppPaths.ProductName, "logs"));
            IsAdminOnly(logs).Should().BeTrue();
            IsAdminOnly(Path.Combine(root, AppPaths.ProductName)).Should().BeTrue();
            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);
            Directory.GetDirectories(Path.Combine(root, AppPaths.ProductName)).Should().Equal(logs);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_SetsAsideALogsFolderItDidNotCreate()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);
            Directory.Delete(logs);
            // Created the way the Debloat script does it: the ACL is inherited, not protected.
            Directory.CreateDirectory(logs);
            File.WriteAllText(Path.Combine(logs, "bloatware-removed-20260101-000000.json"), "[]");

            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);

            IsAdminOnly(logs).Should().BeTrue();
            Directory.EnumerateFileSystemEntries(logs).Should().BeEmpty();
            AppPaths.SetAsidePath.Should().MatchRegex(@"\\logs" + SetAsideSuffix);
            File.Exists(Path.Combine(AppPaths.SetAsidePath!, "bloatware-removed-20260101-000000.json"))
                .Should().BeTrue();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_RenamesLinksAndFilesAsideWithoutFollowingThem()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var product = Path.Combine(root, AppPaths.ProductName);
            var logs = Path.Combine(product, "logs");
            var elsewhere = Directory.CreateDirectory(Path.Combine(root, "elsewhere")).FullName;
            var elsewhereAcl = Sddl(elsewhere);

            CreateLinkOrSkip(product, elsewhere);
            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);
            IsAdminOnly(product).Should().BeTrue();
            AppPaths.SetAsidePath.Should().MatchRegex(@"\\" + AppPaths.ProductName + SetAsideSuffix);
            new DirectoryInfo(AppPaths.SetAsidePath!).LinkTarget.Should().Be(elsewhere);

            Directory.Delete(logs);
            CreateLinkOrSkip(logs, elsewhere);
            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);
            IsAdminOnly(logs).Should().BeTrue();
            new DirectoryInfo(AppPaths.SetAsidePath!).LinkTarget.Should().Be(elsewhere);

            Directory.Delete(logs);
            File.WriteAllText(logs, "");
            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);
            IsAdminOnly(logs).Should().BeTrue();
            File.Exists(AppPaths.SetAsidePath).Should().BeTrue();

            Directory.EnumerateFileSystemEntries(elsewhere).Should().BeEmpty();
            Sddl(elsewhere).Should().Be(elsewhereAcl);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_RenamesAsideAProductFolderOthersMayEmpty()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);
            var product = new DirectoryInfo(Path.Combine(root, AppPaths.ProductName));
            File.WriteAllText(Path.Combine(product.FullName, "kept.txt"), "");
            var security = product.GetAccessControl();
            security.AddAccessRule(new FileSystemAccessRule(
                Users, FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles, AccessControlType.Allow));
            product.SetAccessControl(security);

            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);

            IsAdminOnly(product.FullName).Should().BeTrue();
            File.Exists(Path.Combine(product.FullName, "kept.txt")).Should().BeFalse();
            AppPaths.SetAsidePath.Should().MatchRegex(@"\\" + AppPaths.ProductName + SetAsideSuffix);
            File.Exists(Path.Combine(AppPaths.SetAsidePath!, "kept.txt")).Should().BeTrue();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_LocksAProductFolderUsersMayOnlyAddEntriesToInPlace()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var product = Path.Combine(root, AppPaths.ProductName);
            Acl(Administrators, isProtected: true,
                    (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
                    (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
                    (Users, FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories,
                        InheritanceFlags.ContainerInherit, PropagationFlags.None))
                .CreateDirectory(product);
            File.WriteAllText(Path.Combine(product, "kept.txt"), "");

            AppPaths.GetProtectedLogsDirectory(root);

            IsAdminOnly(product).Should().BeTrue();
            File.Exists(Path.Combine(product, "kept.txt")).Should().BeTrue();
            Directory.GetDirectories(root).Should().Equal(product);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    private static void SkipUnlessElevated() =>
        Assert.SkipUnless(new AdminChecker().IsRunningAsAdministrator(),
            "Creating a folder owned by Administrators needs an elevated test run, as in CI.");

    private static void CreateLinkOrSkip(string path, string target)
    {
        try
        {
            Directory.CreateSymbolicLink(path, target);
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException)
        {
            Assert.Skip("This account cannot create symbolic links: " + ex.Message);
        }
    }

    private static string CreateRoot() =>
        Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), $"ptw-programdata-{Guid.NewGuid():N}")).FullName;

    private static bool IsAdminOnly(string path) => AppPaths.IsAdminOnly(new DirectoryInfo(path).GetAccessControl());

    private static string Sddl(string path) =>
        new DirectoryInfo(path).GetAccessControl().GetSecurityDescriptorSddlForm(
            AccessControlSections.Owner | AccessControlSections.Access);

    // What a folder created under %ProgramData% inherits: Users may add entries, and CREATOR OWNER applies only to what they add.
    private static DirectorySecurity ProgramDataAcl(SecurityIdentifier owner) =>
        Acl(owner, isProtected: false,
            (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (CreatorOwner, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.InheritOnly),
            (Users, FileSystemRights.ReadAndExecute, FoldersAndFiles, PropagationFlags.None),
            (Users, FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories |
                FileSystemRights.WriteExtendedAttributes | FileSystemRights.WriteAttributes,
                InheritanceFlags.ContainerInherit, PropagationFlags.None));

    private static DirectorySecurity Acl(SecurityIdentifier owner, bool isProtected,
        params (SecurityIdentifier Sid, FileSystemRights Rights, InheritanceFlags Inheritance, PropagationFlags Propagation)[] rules)
    {
        var security = new DirectorySecurity();
        security.SetOwner(owner);
        security.SetAccessRuleProtection(isProtected, preserveInheritance: false);
        foreach (var (sid, rights, inheritance, propagation) in rules)
            security.AddAccessRule(new FileSystemAccessRule(sid, rights, inheritance, propagation, AccessControlType.Allow));
        return security;
    }
}
