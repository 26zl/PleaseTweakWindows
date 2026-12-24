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
    public void OthersMayOnlyRead_AcceptsADebloatResetFolderButNotAFileAnotherAccountOwnsOrMayChange()
    {
        var debloatReset = DebloatResetAcl();
        AppPaths.OthersMayOnlyRead(debloatReset).Should().BeTrue();
        AppPaths.IsAdminOnly(debloatReset).Should().BeFalse();

        AppPaths.OthersMayOnlyRead(FileAcl(Administrators, (Users, FileSystemRights.ReadAndExecute))).Should().BeTrue();
        AppPaths.OthersMayOnlyRead(FileAcl(SomeUser)).Should().BeFalse();
        AppPaths.OthersMayOnlyRead(FileAcl(Administrators, (SomeUser, FileSystemRights.Write))).Should().BeFalse();
        AppPaths.OthersMayOnlyRead(FileAcl(Administrators, (Users, FileSystemRights.ChangePermissions))).Should().BeFalse();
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
    public void ProtectedLogsDirectory_SetsAsideALogsFolderOthersMayAddEntriesTo()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);
            Directory.Delete(logs);
            // Users may add entries, as they may to the logs folder of a Debloat run before the product folder is locked.
            // The ACL is set in full, because a DACL given at creation takes nothing from the parent.
            ProgramDataAcl(Administrators).CreateDirectory(logs);
            File.WriteAllText(Path.Combine(logs, "bloatware-removed-20260101-000000.json"), "[]");

            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);

            IsAdminOnly(logs).Should().BeTrue();
            Directory.EnumerateFileSystemEntries(logs).Should().BeEmpty();
            AppPaths.SetAsidePath.Should().MatchRegex(@"\\" + AppPaths.ProductName + @"\.logs" + SetAsideSuffix);
            File.Exists(Path.Combine(AppPaths.SetAsidePath!, "bloatware-removed-20260101-000000.json"))
                .Should().BeTrue();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_LocksALogsFolderDebloatResetInPlaceWhileALogIsOpen()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var logs = AppPaths.GetProtectedLogsDirectory(root);
            var log = new FileInfo(Path.Combine(logs, "ptw-20260101.log"));
            File.WriteAllText(log.FullName, "");
            SetOwner(log, Administrators);
            new DirectoryInfo(logs).SetAccessControl(DebloatResetAcl());

            // Opened the way the app's file sink keeps today's log open.
            using (new FileStream(log.FullName, FileMode.Append, FileAccess.Write, FileShare.Read))
            {
                AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);
            }

            IsAdminOnly(logs).Should().BeTrue();
            File.Exists(log.FullName).Should().BeTrue();
            Directory.GetDirectories(Path.Combine(root, AppPaths.ProductName)).Should().Equal(logs);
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
            // Debloat's recursive icacls would still reach a link set aside inside the product folder.
            Directory.EnumerateFileSystemEntries(product).Should().Equal(logs);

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
            UnlockedProductAcl().CreateDirectory(product);
            var kept = new FileInfo(Path.Combine(product, "kept.txt"));
            File.WriteAllText(kept.FullName, "");
            SetOwner(kept, Administrators);
            // What system-security.ps1 leaves: an admin-only folder of transcripts.
            var transcripts = Acl(Administrators, isProtected: true,
                    (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
                    (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None))
                .CreateDirectory(Path.Combine(product, "PSTranscripts")).FullName;
            var transcript = new FileInfo(Path.Combine(transcripts, "PowerShell_transcript.txt"));
            File.WriteAllText(transcript.FullName, "");
            SetOwner(transcript, Administrators);
            var transcriptsAcl = Sddl(transcripts);
            // What the Debloat script leaves when run on its own: a logs folder that inherits the right to add entries.
            var logs = Directory.CreateDirectory(Path.Combine(product, "logs"));
            SetOwner(logs, Administrators);
            var removedApps = new FileInfo(Path.Combine(logs.FullName, "bloatware-removed-20260101-000000.json"));
            File.WriteAllText(removedApps.FullName, "[]");
            SetOwner(removedApps, Administrators);

            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs.FullName);

            IsAdminOnly(product).Should().BeTrue();
            IsAdminOnly(logs.FullName).Should().BeTrue();
            File.Exists(kept.FullName).Should().BeTrue();
            File.Exists(transcript.FullName).Should().BeTrue();
            File.Exists(removedApps.FullName).Should().BeTrue();
            Sddl(transcripts).Should().Be(transcriptsAcl);
            Directory.GetDirectories(root).Should().Equal(product);
            Directory.GetDirectories(product).Should().BeEquivalentTo(logs.FullName, transcripts);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_SetsAsideAProductFolderHoldingWhatAnotherAccountAdded()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var product = Path.Combine(root, AppPaths.ProductName);
            var elsewhere = Directory.CreateDirectory(Path.Combine(root, "elsewhere")).FullName;
            var elsewhereAcl = Sddl(elsewhere);

            // Debloat's SYSTEM task runs what is in Scripts; here another account created that folder.
            UnlockedProductAcl().CreateDirectory(product);
            SetOwner(Directory.CreateDirectory(Path.Combine(product, "Scripts")), AnotherAccount());
            ExpectProductSetAside(root, "Scripts");

            // A link, also one inside logs, which otherwise gets its own checks.
            foreach (var link in new[] { "Scripts", Path.Combine("logs", "registry-backups") })
            {
                Directory.Delete(product, recursive: true);
                UnlockedProductAcl().CreateDirectory(product);
                Directory.CreateDirectory(Path.Combine(product, "logs"));
                CreateLinkOrSkip(Path.Combine(product, link), elsewhere);
                ExpectProductSetAside(root, link);
            }

            Directory.EnumerateFileSystemEntries(elsewhere).Should().BeEmpty();
            Sddl(elsewhere).Should().Be(elsewhereAcl);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_SetsAsideALockedProductFolderHoldingALink()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var elsewhere = Directory.CreateDirectory(Path.Combine(root, "elsewhere")).FullName;
            var elsewhereAcl = Sddl(elsewhere);
            // Earlier versions locked the product folder in place and kept a junction a standard user had put in it.
            AppPaths.GetProtectedLogsDirectory(root);
            CreateLinkOrSkip(Path.Combine(root, AppPaths.ProductName, "Scripts"), elsewhere);
            IsAdminOnly(Path.Combine(root, AppPaths.ProductName)).Should().BeTrue();

            ExpectProductSetAside(root, "Scripts");

            Directory.EnumerateFileSystemEntries(elsewhere).Should().BeEmpty();
            Sddl(elsewhere).Should().Be(elsewhereAcl);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedLogsDirectory_SetsAsideALockedLogsFolderHoldingALink()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var elsewhere = Directory.CreateDirectory(Path.Combine(root, "elsewhere")).FullName;
            var elsewhereAcl = Sddl(elsewhere);
            var logs = AppPaths.GetProtectedLogsDirectory(root);
            CreateLinkOrSkip(Path.Combine(logs, "registry-backups"), elsewhere);
            IsAdminOnly(logs).Should().BeTrue();

            AppPaths.GetProtectedLogsDirectory(root).Should().Be(logs);

            IsAdminOnly(logs).Should().BeTrue();
            Directory.EnumerateFileSystemEntries(logs).Should().BeEmpty();
            AppPaths.SetAsidePath.Should().MatchRegex(@"\\" + AppPaths.ProductName + @"\.logs" + SetAsideSuffix);
            new DirectoryInfo(Path.Combine(AppPaths.SetAsidePath!, "registry-backups")).LinkTarget.Should().Be(elsewhere);
            Directory.GetDirectories(root).Should().BeEquivalentTo(
                Path.Combine(root, AppPaths.ProductName), elsewhere, AppPaths.SetAsidePath);
            Directory.EnumerateFileSystemEntries(elsewhere).Should().BeEmpty();
            Sddl(elsewhere).Should().Be(elsewhereAcl);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedStateDirectory_SetsAsideAStateFolderHoldingAnEntryAnotherAccountMayChange()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var state = AppPaths.GetProtectedStateDirectory(root);
            state.Should().Be(Path.Combine(root, AppPaths.ProductName, "state"));
            IsAdminOnly(state).Should().BeTrue();

            // A record Restore Default would apply as administrator, still writable by Users.
            var record = new FileInfo(Path.Combine(state, "device-guard-lsa-protection.json"));
            File.WriteAllText(record.FullName, "{}");
            var security = record.GetAccessControl();
            security.AddAccessRule(new FileSystemAccessRule(Users, FileSystemRights.Write, AccessControlType.Allow));
            record.SetAccessControl(security);

            AppPaths.GetProtectedStateDirectory(root).Should().Be(state);

            IsAdminOnly(state).Should().BeTrue();
            Directory.EnumerateFileSystemEntries(state).Should().BeEmpty();
            AppPaths.SetAsidePath.Should().MatchRegex(@"\\" + AppPaths.ProductName + @"\.state" + SetAsideSuffix);
            File.Exists(Path.Combine(AppPaths.SetAsidePath!, record.Name)).Should().BeTrue();

            var elsewhere = Directory.CreateDirectory(Path.Combine(root, "elsewhere")).FullName;
            var elsewhereAcl = Sddl(elsewhere);
            CreateLinkOrSkip(Path.Combine(state, "nic-backups"), elsewhere);

            AppPaths.GetProtectedStateDirectory(root).Should().Be(state);

            Directory.EnumerateFileSystemEntries(state).Should().BeEmpty();
            new DirectoryInfo(Path.Combine(AppPaths.SetAsidePath!, "nic-backups")).LinkTarget.Should().Be(elsewhere);
            Directory.EnumerateFileSystemEntries(Path.Combine(root, AppPaths.ProductName)).Should().Equal(state);
            Sddl(elsewhere).Should().Be(elsewhereAcl);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ProtectedStateDirectory_KeepsAndLocksAStateFolderDebloatReset()
    {
        SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var state = AppPaths.GetProtectedStateDirectory(root);
            var record = new FileInfo(Path.Combine(state, "device-guard-lsa-protection.json"));
            File.WriteAllText(record.FullName, "{}");
            SetOwner(record, Administrators);
            new DirectoryInfo(state).SetAccessControl(DebloatResetAcl());

            AppPaths.GetProtectedStateDirectory(root).Should().Be(state);

            IsAdminOnly(state).Should().BeTrue();
            File.Exists(record.FullName).Should().BeTrue();
            Directory.GetDirectories(Path.Combine(root, AppPaths.ProductName)).Should().Equal(state);
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    internal static void SkipUnlessElevated() =>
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

    // An elevated test may make its own account the owner of an entry, but not Users.
    private static SecurityIdentifier AnotherAccount()
    {
        using var identity = WindowsIdentity.GetCurrent();
        Assert.SkipWhen(identity.User!.IsWellKnown(WellKnownSidType.LocalSystemSid),
            "The test account is SYSTEM, which counts as an administrator.");
        return identity.User;
    }

    // The default owner of what an elevated process creates depends on a security policy, so tests set it.
    private static void SetOwner(FileSystemInfo entry, SecurityIdentifier owner)
    {
        if (entry is DirectoryInfo directory)
        {
            var security = directory.GetAccessControl();
            security.SetOwner(owner);
            directory.SetAccessControl(security);
        }
        else
        {
            var file = (FileInfo)entry;
            var security = file.GetAccessControl();
            security.SetOwner(owner);
            file.SetAccessControl(security);
        }
    }

    // The product folder was renamed aside with entry in it, and the new admin-only one holds only the logs folder.
    private static void ExpectProductSetAside(string root, string entry)
    {
        var product = Path.Combine(root, AppPaths.ProductName);
        AppPaths.GetProtectedLogsDirectory(root).Should().Be(Path.Combine(product, "logs"));
        IsAdminOnly(product).Should().BeTrue();
        Directory.EnumerateFileSystemEntries(product).Should().Equal(Path.Combine(product, "logs"));
        AppPaths.SetAsidePath.Should().MatchRegex(@"\\" + AppPaths.ProductName + SetAsideSuffix);
        Path.Exists(Path.Combine(AppPaths.SetAsidePath!, entry)).Should().BeTrue();
    }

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

    // What a script run on its own leaves on the product folder: Users may add entries but not remove them. Protected,
    // so that the ACL of the test folder adds nothing.
    private static DirectorySecurity UnlockedProductAcl() =>
        Acl(Administrators, isProtected: true,
            (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (Users, FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories,
                InheritanceFlags.ContainerInherit, PropagationFlags.None));

    // What Debloat's icacls /setowner, /reset and /grant:r /T leave: owned by Administrators, not protected, and Users may read.
    private static DirectorySecurity DebloatResetAcl() =>
        Acl(Administrators, isProtected: false,
            (Administrators, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (LocalSystem, FileSystemRights.FullControl, FoldersAndFiles, PropagationFlags.None),
            (Users, FileSystemRights.ReadAndExecute, FoldersAndFiles, PropagationFlags.None));

    private static FileSecurity FileAcl(SecurityIdentifier owner,
        params (SecurityIdentifier Sid, FileSystemRights Rights)[] rules)
    {
        var security = new FileSecurity();
        security.SetOwner(owner);
        security.AddAccessRule(new FileSystemAccessRule(Administrators, FileSystemRights.FullControl, AccessControlType.Allow));
        foreach (var (sid, rights) in rules)
            security.AddAccessRule(new FileSystemAccessRule(sid, rights, AccessControlType.Allow));
        return security;
    }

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
