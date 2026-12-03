using System.Security.AccessControl;
using System.Security.Principal;
using FluentAssertions;
using PleaseTweakWindows.Services;
using Xunit;

namespace PleaseTweakWindows.Tests;

public class AppPathsTests
{
    private const InheritanceFlags FoldersAndFiles = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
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
        // Users may add entries, and CREATOR OWNER applies only to what they add.
        var security = Acl(Administrators, isProtected: false,
            (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (CreatorOwner, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.InheritOnly),
            (Users, FileSystemRights.ReadAndExecute, FoldersAndFiles, PropagationFlags.None),
            (Users, FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories |
                FileSystemRights.WriteExtendedAttributes | FileSystemRights.WriteAttributes,
                InheritanceFlags.ContainerInherit, PropagationFlags.None));

        AppPaths.LetsOthersRemoveEntries(security).Should().BeFalse();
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
    public void ProtectedLogsDirectory_IsCreatedForAdministratorsAndSystemAndReused()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);

            logs.Should().Be(Path.Combine(root, AppPaths.ProductName, "logs"));
            AppPaths.IsAdminOnly(new DirectoryInfo(logs).GetAccessControl()).Should().BeTrue();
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

            AppPaths.IsAdminOnly(new DirectoryInfo(logs).GetAccessControl()).Should().BeTrue();
            Directory.EnumerateFileSystemEntries(logs).Should().BeEmpty();
            AppPaths.SetAsideLogsDirectory.Should().NotBeNull();
            File.Exists(Path.Combine(AppPaths.SetAsideLogsDirectory!, "bloatware-removed-20260101-000000.json"))
                .Should().BeTrue();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_RefusesALinkAndAProductFolderOthersMayEmpty()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);
            Directory.Delete(logs);
            var elsewhere = Directory.CreateDirectory(Path.Combine(root, "elsewhere")).FullName;
            try
            {
                Directory.CreateSymbolicLink(logs, elsewhere);
            }
            catch (Exception ex) when (ex is UnauthorizedAccessException or IOException)
            {
                Assert.Skip("This account cannot create symbolic links: " + ex.Message);
            }

            var throughLink = () => AppPaths.GetProtectedLogsDirectory(root);
            throughLink.Should().Throw<InvalidOperationException>().WithMessage("*reparse point*");
            Directory.EnumerateFileSystemEntries(elsewhere).Should().BeEmpty();

            Directory.Delete(logs);
            var product = new DirectoryInfo(Path.Combine(root, AppPaths.ProductName));
            var security = product.GetAccessControl();
            security.AddAccessRule(new FileSystemAccessRule(
                Users, FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles, AccessControlType.Allow));
            product.SetAccessControl(security);

            var inOpenProduct = () => AppPaths.GetProtectedLogsDirectory(root);
            inOpenProduct.Should().Throw<InvalidOperationException>().WithMessage("*may delete entries*");
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    private static void SkipUnlessElevated() =>
        Assert.SkipUnless(new AdminChecker().IsRunningAsAdministrator(),
            "Creating a folder owned by Administrators needs an elevated test run, as in CI.");

    private static string CreateRoot() =>
        Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), $"ptw-programdata-{Guid.NewGuid():N}")).FullName;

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
