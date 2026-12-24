using System.Diagnostics;
using System.Text;
using FluentAssertions;
using Microsoft.Win32;
using PleaseTweakWindows.Services;
using Xunit;

namespace PleaseTweakWindows.Tests;

// Runs the real CommonFunctions.ps1 in Windows PowerShell against a throwaway HKCU key and a temporary
// state folder, one process per Apply or Restore like the app does.
public sealed class RegistryJournalTests : IDisposable
{
    private readonly string _root = Path.Combine(Path.GetTempPath(), $"ptw-journal-{Guid.NewGuid():N}");
    private readonly string _keyName = $@"Software\PleaseTweakWindows-Tests\{Guid.NewGuid():N}";
    private int _runs;

    public RegistryJournalTests()
    {
        Directory.CreateDirectory(Path.Combine(_root, "scripts", ".runtime"));
        Directory.CreateDirectory(Path.Combine(_root, "state"));
        var asm = typeof(ScriptExecutor).Assembly;
        var name = asm.GetManifestResourceNames().Single(n => n.EndsWith("Scripts.CommonFunctions.ps1", StringComparison.Ordinal));
        using var reader = new StreamReader(asm.GetManifestResourceStream(name)!);
        File.WriteAllText(Path.Combine(_root, "scripts", "CommonFunctions.ps1"), reader.ReadToEnd(), new UTF8Encoding(true));
        using var key = Registry.CurrentUser.CreateSubKey(_keyName);
    }

    public void Dispose()
    {
        try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\PleaseTweakWindows-Tests", throwOnMissingSubKey: false); }
        catch (Exception) { }
        try { Directory.Delete(_root, recursive: true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private string KeyPs => $@"HKCU:\{_keyName}";

    private string Run(string? kind, string body)
    {
        var scriptPath = Path.Combine(_root, $"run-{++_runs}.ps1");
        File.WriteAllText(scriptPath,
            $"$ErrorActionPreference = 'Stop'\n. '{Path.Combine(_root, "scripts", "CommonFunctions.ps1")}'\n$K = '{KeyPs}'\n{body}\n" +
            "exit $script:PTWErrorCount\n",
            new UTF8Encoding(true));

        var psi = new ProcessStartInfo
        {
            FileName = ScriptExecutor.GetPowerShellPath(),
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (var arg in new[] { "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", scriptPath })
            psi.ArgumentList.Add(arg);
        psi.Environment["PTW_EMBEDDED"] = "1";
        psi.Environment["PTW_SCRIPTS_DIR"] = Path.Combine(_root, "scripts");
        psi.Environment["PTW_RUNTIME_DIR"] = Path.Combine(_root, "scripts", ".runtime");
        psi.Environment["PTW_STATE_DIR"] = Path.Combine(_root, "state");
        psi.Environment.Remove("PTW_LOG_DIR");
        psi.Environment.Remove("PTW_ACTION_KIND");
        if (kind != null)
            psi.Environment["PTW_ACTION_KIND"] = kind;

        using var process = Process.Start(psi)!;
        var stdout = process.StandardOutput.ReadToEndAsync();
        var stderr = process.StandardError.ReadToEndAsync();
        process.WaitForExit(120_000).Should().BeTrue("the PowerShell run must finish");
        var output = stdout.Result + stderr.Result;
        process.ExitCode.Should().Be(0, output);
        return output;
    }

    private object? Read(string name, string subKey = "")
    {
        using var key = Registry.CurrentUser.OpenSubKey(subKey.Length == 0 ? _keyName : $@"{_keyName}\{subKey}");
        return key?.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
    }

    private RegistryValueKind Kind(string name)
    {
        using var key = Registry.CurrentUser.OpenSubKey(_keyName)!;
        return key.GetValueKind(name);
    }

    private void Seed(string name, object value, RegistryValueKind kind, string subKey = "")
    {
        using var key = Registry.CurrentUser.CreateSubKey(subKey.Length == 0 ? _keyName : $@"{_keyName}\{subKey}");
        key.SetValue(name, value, kind);
    }

    [Fact]
    public void Restore_PutsBackTheValueThatExistedBeforeApply()
    {
        Seed("A", 7, RegistryValueKind.DWord);

        Run("apply", "Set-RegDword -Path $K -Name 'A' -Value 1");
        Read("A").Should().Be(1);
        Run("revert", "Remove-RegValueSafe -Path $K -Name 'A'");

        Read("A").Should().Be(7);
        Kind("A").Should().Be(RegistryValueKind.DWord);
    }

    [Fact]
    public void Restore_RemovesAValueAndKeyThatDidNotExistBeforeApply()
    {
        Run("apply", "Set-RegDword -Path \"$K\\Created\" -Name 'B' -Value 1");
        Read("B", "Created").Should().Be(1);

        Run("revert", "Remove-RegValueSafe -Path \"$K\\Created\" -Name 'B'");

        using var created = Registry.CurrentUser.OpenSubKey($@"{_keyName}\Created");
        created.Should().BeNull("Apply created the key and it was left empty");
    }

    [Fact]
    public void ApplyingTwice_KeepsTheOriginalValue()
    {
        Seed("A", 7, RegistryValueKind.DWord);

        Run("apply", "Set-RegDword -Path $K -Name 'A' -Value 1");
        Run("apply", "Set-RegDword -Path $K -Name 'A' -Value 2");
        Read("A").Should().Be(2);
        Run("revert", "Remove-RegValueSafe -Path $K -Name 'A'");

        Read("A").Should().Be(7, "the second Apply saw the first Apply's value and must not replace the record");
    }

    [Fact]
    public void Restore_UsesTheRecordInsteadOfTheDocumentedDefault()
    {
        Seed("A", 7, RegistryValueKind.DWord);

        Run("apply", "Set-RegDword -Path $K -Name 'A' -Value 1");
        Run("revert", "Set-RegDword -Path $K -Name 'A' -Value 99");

        Read("A").Should().Be(7);
    }

    [Fact]
    public void Restore_WithoutARecord_BehavesAsBefore()
    {
        Seed("A", 5, RegistryValueKind.DWord);
        Seed("C", 5, RegistryValueKind.DWord);

        Run("revert", "Remove-RegValueSafe -Path $K -Name 'A'\nSet-RegDword -Path $K -Name 'C' -Value 99");

        Read("A").Should().BeNull();
        Read("C").Should().Be(99);
    }

    [Fact]
    public void Restore_BringsBackTheOriginalRegistryTypeAndData()
    {
        Seed("S", "kept", RegistryValueKind.ExpandString);
        Seed("M", new[] { "a", "b" }, RegistryValueKind.MultiString);
        Seed("Bin", new byte[] { 1, 2, 3 }, RegistryValueKind.Binary);

        Run("apply", string.Join('\n',
            "Set-RegValueSafe -Path $K -Name 'S' -Type DWord -Value 3",
            "Set-RegValueSafe -Path $K -Name 'M' -Type MultiString -Value @('z')",
            "Set-RegValueSafe -Path $K -Name 'Bin' -Type String -Value 'text'"));
        Run("revert", string.Join('\n',
            "Remove-RegValueSafe -Path $K -Name 'S'",
            "Remove-RegValueSafe -Path $K -Name 'M'",
            "Remove-RegValueSafe -Path $K -Name 'Bin'"));

        Read("S").Should().Be("kept");
        Kind("S").Should().Be(RegistryValueKind.ExpandString);
        ((string[])Read("M")!).Should().Equal("a", "b");
        ((byte[])Read("Bin")!).Should().Equal(1, 2, 3);
        Kind("Bin").Should().Be(RegistryValueKind.Binary);
    }

    [Fact]
    public void RemovingAKey_PutsBackTheValuesItHeldBeforeApply()
    {
        Seed("C", 4, RegistryValueKind.DWord, "Sub");

        Run("apply", "Set-RegDword -Path \"$K\\Sub\" -Name 'C' -Value 5");
        Run("revert", "Remove-RegKeySafe -Path \"$K\\Sub\"");

        Read("C", "Sub").Should().Be(4);
    }

    [Fact]
    public void WithoutAnActionKind_NothingIsRecorded()
    {
        Run(null, "Set-RegDword -Path $K -Name 'A' -Value 1");

        Read("A").Should().Be(1);
        File.Exists(Path.Combine(_root, "state", "registry-journal.json")).Should().BeFalse();
    }

    [Fact]
    public void SavedItems_KeepTheirFirstValueAndAreReadOnlyOnRestore()
    {
        Run("apply", string.Join('\n',
            "Save-PTWPreviousState -StateName 'items.json' -Key 'f' -Data @{ State = 'Enabled' }",
            "Save-PTWPreviousState -StateName 'items.json' -Key 'f' -Data @{ State = 'Disabled' }"));

        var onApply = Run("apply", "Write-Output \"APPLY-COUNT=$(@(Get-PTWPreviousState -StateName 'items.json').Count)\"");
        var onRestore = Run("revert", string.Join('\n',
            "$i = @(Get-PTWPreviousState -StateName 'items.json')",
            "Write-Output \"STATE=$($i[0].State) COUNT=$($i.Count)\"",
            "Remove-PTWStateItem -StateName 'items.json' -Keys @('f')",
            "Write-Output \"LEFT=$(@(Get-PTWPreviousState -StateName 'items.json').Count)\""));

        onApply.Should().Contain("APPLY-COUNT=0", "records are only read while restoring");
        onRestore.Should().Contain("STATE=Enabled COUNT=1").And.Contain("LEFT=0");
    }

    [Fact]
    public void ValueAlreadyEqualToTheTweak_IsNotRecorded_SoRestoreUsesTheDocumentedDefault()
    {
        // Applied by an older version without a journal: the tweaked value is already there.
        Seed("A", 1, RegistryValueKind.DWord);

        Run("apply", "Set-RegDword -Path $K -Name 'A' -Value 1");
        Run("revert", "Set-RegDword -Path $K -Name 'A' -Value 99");

        Read("A").Should().Be(99, "the tweaked value must not be stored as the previous one");
    }

    [Fact]
    public void ValueAbsentOnRemoval_IsNotRecorded()
    {
        Run("apply", "Remove-RegValueSafe -Path $K -Name 'Gone'");

        File.Exists(Path.Combine(_root, "state", "registry-journal.json")).Should().BeFalse();
    }

    [Fact]
    public void WhenOnlySomeValuesOfATweakAreEqual_OnlyTheOthersAreRestored()
    {
        Seed("Same", 1, RegistryValueKind.DWord);
        Seed("Different", 7, RegistryValueKind.DWord);
        Seed("Text", "x", RegistryValueKind.String);

        Run("apply", string.Join('\n',
            "Set-RegDword -Path $K -Name 'Same' -Value 1",
            "Set-RegDword -Path $K -Name 'Different' -Value 1",
            "Set-RegSz -Path $K -Name 'Text' -Value 'x'",
            "Set-RegDword -Path $K -Name 'New' -Value 1"));
        Run("revert", string.Join('\n',
            "Set-RegDword -Path $K -Name 'Same' -Value 99",
            "Set-RegDword -Path $K -Name 'Different' -Value 99",
            "Set-RegSz -Path $K -Name 'Text' -Value 'default'",
            "Remove-RegValueSafe -Path $K -Name 'New'"));

        Read("Same").Should().Be(99);
        Read("Different").Should().Be(7);
        Read("Text").Should().Be("default");
        Read("New").Should().BeNull();
    }

    [Fact]
    public void SameDataButADifferentType_IsStillRecorded()
    {
        Seed("A", "1", RegistryValueKind.String);

        Run("apply", "Set-RegDword -Path $K -Name 'A' -Value 1");
        Run("revert", "Set-RegDword -Path $K -Name 'A' -Value 99");

        Read("A").Should().Be("1");
        Kind("A").Should().Be(RegistryValueKind.String);
    }
}
