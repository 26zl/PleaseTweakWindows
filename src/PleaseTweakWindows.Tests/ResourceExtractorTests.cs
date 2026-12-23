using FluentAssertions;
using Microsoft.Extensions.Logging.Abstractions;
using PleaseTweakWindows.Services;
using Xunit;

namespace PleaseTweakWindows.Tests;

public class ResourceExtractorTests
{
    [Theory]
    // Convert index paths to their embedded-resource suffixes.
    [InlineData("CommonFunctions.ps1", "Scripts.CommonFunctions.ps1")]
    [InlineData("Privacy Security/privacy.ps1", "Scripts.Privacy_Security.privacy.ps1")]
    [InlineData("Performance/regs/Registry-Optimize.reg", "Scripts.Performance.regs.Registry-Optimize.reg")]
    [InlineData("Gaming optimizations/reg/nvidia_profile.xml", "Scripts.Gaming_optimizations.reg.nvidia_profile.xml")]
    [InlineData("Device Guard\\revert-device-guard.ps1", "Scripts.Device_Guard.revert-device-guard.ps1")]
    public void ComputeResourceSuffix_MapsIndexPathToManifestSuffix(string relativePath, string expected)
    {
        ResourceExtractor.ComputeResourceSuffix(relativePath).Should().Be(expected);
    }

    // Reject manifest entries that escape the extraction directory.
    [Fact]
    public void IsWithinDirectory_AllowsNestedPaths()
    {
        var root = Path.Combine(Path.GetTempPath(), "ptw-extract");
        ResourceExtractor.IsWithinDirectory(root, Path.Combine(root, "CommonFunctions.ps1")).Should().BeTrue();
        ResourceExtractor.IsWithinDirectory(root, Path.Combine(root, "Privacy Security", "privacy.ps1")).Should().BeTrue();
    }

    [Fact]
    public void IsWithinDirectory_RejectsParentEscape()
    {
        var root = Path.Combine(Path.GetTempPath(), "ptw-extract");
        var escape = Path.Combine(root, "..", "evil.ps1");
        ResourceExtractor.IsWithinDirectory(root, escape).Should().BeFalse();
    }

    [Fact]
    public void IsWithinDirectory_RejectsSiblingPrefixEscape()
    {
        // Reject sibling directories that merely share the base path's string prefix.
        var root = Path.Combine(Path.GetTempPath(), "ptw-extract");
        var sibling = Path.Combine(Path.GetTempPath(), "ptw-extract-evil", "x.ps1");
        ResourceExtractor.IsWithinDirectory(root, sibling).Should().BeFalse();
    }

    [Fact]
    public void PrepareScriptsPath_ExtractsToAFolderOnlyAdministratorsCanChange()
    {
        AppPathsTests.SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var extractor = new ResourceExtractor(NullLoggerFactory.Instance, root);

            var scripts = extractor.PrepareScriptsPath();

            Path.GetDirectoryName(scripts).Should().Be(root);
            AppPaths.IsAdminOnlyDirectory(scripts).Should().BeTrue();
            File.Exists(Path.Combine(scripts, "CommonFunctions.ps1")).Should().BeTrue();
            Directory.Exists(Path.Combine(scripts, ".runtime")).Should().BeTrue();
            extractor.PrepareScriptsPath().Should().Be(scripts);

            extractor.Cleanup();
            Directory.EnumerateFileSystemEntries(root).Should().BeEmpty();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void PrepareScriptsPath_RemovesOnlyLeftoversThatNoInstanceUsesAndNoOtherAccountCouldChange()
    {
        AppPathsTests.SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var leftover = CreateLeftover(root);
            // Made without the admin-only ACL, as another account would.
            var foreign = Directory.CreateDirectory(Path.Combine(root, "PleaseTweakWindows.scripts-foreign")).FullName;
            File.WriteAllText(Path.Combine(foreign, ResourceExtractor.InUseMarker), "");
            var first = new ResourceExtractor(NullLoggerFactory.Instance, root);
            var second = new ResourceExtractor(NullLoggerFactory.Instance, root);

            var firstScripts = first.PrepareScriptsPath();
            var secondScripts = second.PrepareScriptsPath();

            Directory.Exists(leftover).Should().BeFalse();
            Directory.Exists(foreign).Should().BeTrue();
            File.Exists(Path.Combine(firstScripts, "CommonFunctions.ps1")).Should().BeTrue();

            first.Cleanup();
            Directory.Exists(firstScripts).Should().BeFalse();
            Directory.Exists(secondScripts).Should().BeTrue();
            second.Cleanup();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void PrepareScriptsPath_TriesALeftoverAgainWhenAFileInItWasStillInUse()
    {
        AppPathsTests.SkipUnlessElevated();
        var root = CreateRoot();
        try
        {
            var leftover = CreateLeftover(root);
            using (File.OpenRead(Path.Combine(leftover, ".runtime", "tool.exe")))
            {
                var during = new ResourceExtractor(NullLoggerFactory.Instance, root);
                during.PrepareScriptsPath();
                during.Cleanup();
                Directory.Exists(leftover).Should().BeTrue();
            }

            var after = new ResourceExtractor(NullLoggerFactory.Instance, root);
            after.PrepareScriptsPath();
            after.Cleanup();

            Directory.Exists(leftover).Should().BeFalse();
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    private static string CreateRoot() =>
        Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), $"ptw-extract-{Guid.NewGuid():N}")).FullName;

    // What a crash leaves behind: the folder with its marker, which no process holds open any more.
    private static string CreateLeftover(string root)
    {
        var leftover = AppPaths.CreateScriptsDirectory(root);
        File.WriteAllText(Path.Combine(leftover, ResourceExtractor.InUseMarker), "");
        Directory.CreateDirectory(Path.Combine(leftover, ".runtime"));
        File.WriteAllText(Path.Combine(leftover, ".runtime", "tool.exe"), "");
        return leftover;
    }
}
