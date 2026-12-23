#Requires -Version 5.1
<#
Runs each Apply / Restore Default pair on a real Windows machine and compares the machine with a
snapshot taken before. Meant for a throwaway virtual machine (the GitHub-hosted windows-latest runner):
it changes real settings and must never be run on a computer that is used for anything else.

The scripts are started the way the app starts them (Windows PowerShell 5.1, the same arguments and
environment, including PTW_ACTION_KIND). For every pair, from Windows defaults:
  1. Apply, then check that something changed.
  2. Apply again, then Restore Default, then compare with the snapshot.
Then, where the registry is involved, from a value the user had set differently:
  3. set the values the tweak touches to a third value, Apply, Restore, compare with that state.
  4. upgrade: the tweak was applied by the released version (no record), Apply with the new code,
     Restore: nothing may stay at the tweaked value.
A setting the machine does not support is reported as SKIPPED, never as passed.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string[]]$Group = @(),
    [string[]]$Only = @(),
    # "2/3": the second of three shares of the selected pairs, so a long list can run in parallel jobs.
    [string]$Part = '',
    [switch]$List,
    # Only the pairs of tweaks from different categories that write the same value.
    [switch]$Cross,
    [int]$ScriptTimeoutSeconds = 240
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Off
$script:Config = @{ RepoRoot = $RepoRoot; TimeoutSeconds = $ScriptTimeoutSeconds }

# --- What is left out, and why -------------------------------------------------------------------
$Excluded = @{
    'bloatware-remove'                = 'removes the runner image''s Store apps (no way back offline)'
    'bloatware-persist-on'            = 'needs the removal inventory of bloatware-remove'
    'store-install'                   = 'installs from the Store (internet, no Restore)'
    'capabilities-remove-legacy'      = 'removes Windows capabilities: slow and the source is not on the image'
    'features-virtualization-enable'  = 'enables Hyper-V and WSL: needs a reboot and a long DISM run'
    'reserved-storage-disable'        = 'DISM servicing operation, fails while the image is updating'
    'cpp-install'                     = 'downloads and installs software'
    'ddu-install'                     = 'downloads and runs a driver uninstaller'
    'nvidia-settings-on'              = 'downloads a tool; no GPU'
    'nvidia-driver-install'           = 'downloads a driver'
    'amd-driver-install'              = 'downloads a driver'
    'directx-install'                 = 'downloads and installs software'
    'ooshutup-apply'                  = 'downloads a third-party tool'
    'cleanup-run'                     = 'deletes files on the machine, has no Restore'
    'recycle-bin-empty'               = 'has no Restore'
    'autoruns-open'                   = 'downloads and starts a GUI tool'
    'shortcuts-add'                   = 'has no Restore'
    'startmenu-clean'                 = 'has no Restore'
    'compliance-stig-v2r9-apply'      = 'hundreds of settings including logon rights: could lock the runner out'
    'compliance-cis-l1-apply'         = 'hundreds of settings including logon rights: could lock the runner out'
    'country-ip-block'                = 'downloads address lists and creates thousands of firewall rules that can cut the runner off'
    'smart-optimize'                  = 'restarts the network adapter, which cuts the runner off'
    'smart-optimize-aggressive'       = 'restarts the network adapter, which cuts the runner off'
    'security-block-lolbins'          = 'firewall rules that block system binaries the runner may use'
    'security-hvci-mandatory'         = 'has no Restore (documented)'
}

# Restore-only buttons and the applies they undo.
$ExtraPairs = @(
    @{ Apply = 'dns-cloudflare'; Revert = 'dns-reset'; Script = 'Privacy Security\privacy.ps1' }
    @{ Apply = 'dns-google'; Revert = 'dns-reset'; Script = 'Privacy Security\privacy.ps1' }
    @{ Apply = 'dns-quad9'; Revert = 'dns-reset'; Script = 'Privacy Security\privacy.ps1' }
    @{ Apply = 'services-disable'; Revert = 'services-restore'; Script = 'Debloat\debloat.ps1' }
    @{ Apply = 'wu-security-only'; Revert = 'wu-default'; Script = 'Windows Update\windows-update.ps1' }
    @{ Apply = 'wu-pause-updates'; Revert = 'wu-default'; Script = 'Windows Update\windows-update.ps1' }
    @{ Apply = 'wu-disable'; Revert = 'wu-default'; Script = 'Windows Update\windows-update.ps1' }
    @{ Apply = 'wu-secure'; Revert = 'wu-default'; Script = 'Windows Update\windows-update.ps1' }
)

# Actions that touch optional features or other slow-to-read settings.
$SlowDomainPattern = 'smb|ps2|virtualization'

# Registry values written outside the registry values the generic variants can inject.
$UserScenarios = @{
    'security-defender-pua-enable' = @{
        Setup   = { Set-MpPreference -PUAProtection 2 -ErrorAction Stop }
        Cleanup = { Set-MpPreference -PUAProtection $script:Baseline.PUAProtection -ErrorAction SilentlyContinue }
        Note    = 'PUA protection set to audit mode by the user'
    }
    'security-dep-enable'          = @{
        Setup   = { Set-ProcessMitigation -System -Disable DEP -ErrorAction Stop }
        Cleanup = { Set-ProcessMitigation -System -Remove -Disable DEP -ErrorAction SilentlyContinue }
        Note    = 'DEP switched off system-wide by the user'
    }
    'dns-cloudflare'               = @{
        Setup   = { Set-StaticDnsServer }
        Cleanup = { Reset-DnsToDhcp }
        Note    = 'static DNS servers set by the user'
    }
    'dns-quad9'                    = @{
        Setup   = { Set-StaticDnsServer -Servers '2620:fe::fe', '2620:fe::9' }
        Cleanup = { Reset-DnsToDhcp }
        Note    = 'static IPv6 DNS servers set by the user, IPv4 automatic'
    }
}

# --- Helpers ---------------------------------------------------------------------------------------
# Settings that Windows changes by itself while the test runs (search index revision, clipboard history).
$script:IgnorePattern = 'InstalledPackagedAppsRevision|\\Software\\Microsoft\\Clipboard(\\[^|]*)?\|(?!CloudClipboardAutomaticUpload|EnableClipboardHistory)|\\CloudStore\\|\\Explorer\\(StartPage|Taskband)|UserAssist|\\RecentDocs|\\Windows Defender\\(Signature|Scan|Real-Time)|GlobalAssocChangedCounter|PostAppInstallTasksCompleted|Tcpip\\Parameters\\Interfaces\\\{[^}]+\}\|(Dhcp[A-Za-z]*|Lease[A-Za-z]*|T1|T2)$|WidgetsStateLastRun|Session Manager\\?\|SetupExecute|TrustedInstaller\|Start|Services\\(KslD|WdAiNisDrv)\|Start|AppIso\\FirewallRules|\\Linkage\|(Bind|Export|Route)|mp\|defender\.(AttackSurfaceReductionRequireAdminToUnblock|PromptEvidenceCollection)|Printing\\PrintJobCleanupTask|W32Time\\Config\|LastKnownGoodTime|Control\\Lsa\|IsPplAutoEnabled|SharedAccess\\Epoch|FirewallPolicy\\RestrictedServices\\Configurable\\System|Services\\(NetTcpPortSharing|NetTcpActivator)(\\|\|)|Services\\W32Time\\SecureTimeLimits\|SecureTime(Estimated|High|Low)$|Services\\DsmSvc\\State\|(LastActiveTime|SessionNumber)$'
# Noise that only counts as noise where no tweak under test writes the value: the key pattern is ignored
# unless the action id under test matches Needed.
$script:ScopedNoise = @(
    @{ Key = '^HKLM\\SYSTEM\\CurrentControlSet\\Services\\BITS\|Start$'; Needed = '^(wu-|services-)' }
    @{ Key = '^HKLM\\SYSTEM\\CurrentControlSet\\Control\\Lsa\|RunAsPPL$'; Needed = 'lsa|device-guard|credential|hvci|secure-launch' }
    @{ Key = 'FirewallPolicy\\[A-Za-z]*Profile\\Logging\|'; Needed = 'firewall-logging' }
    @{ Key = 'Services\\LanmanWorkstation\|DependOnService$'; Needed = 'improve-network|smb-modern' }
    @{ Key = 'SmartActionPlatform'; Needed = 'registry-apply' }
)
$script:CaseIds = ''
function Test-ScopedNoise {
    param([string]$Key)
    foreach ($rule in $script:ScopedNoise) {
        if ($Key -match $rule.Key -and $script:CaseIds -notmatch $rule.Needed) { return $true }
    }
    return $false
}
$script:Touched = @{}
$script:MpBlind = 0
$script:RetriedCases = 0
$script:RetryLimit = 3
$script:Results = New-Object System.Collections.Generic.List[object]
function Add-Result {
    param([string]$Case, [string]$Variant, [ValidateSet('PASS', 'FAIL', 'SKIP', 'RETRIED')][string]$Status, [string]$Detail = '')
    $script:Results.Add([pscustomobject]@{ Case = $Case; Variant = $Variant; Status = $Status; Detail = $Detail })
    $color = switch ($Status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } default { 'Yellow' } }
    Write-Host ("[{0}] {1} / {2} {3}" -f $Status, $Case, $Variant, $Detail) -ForegroundColor $color
}

# Runs a case; when it fails, cleans up and runs it once more. The app's own defects fail twice. One-off noise
# (clock update, hot-plugged adapter, busy Defender) does not, and is reported as RETRIED with the first
# failures kept in the log. The time budget is $MaxMinutes (minutes into the job).
function Invoke-WithRetry {
    param([string]$Label, [scriptblock]$Run, [double]$MaxMinutes = 19, $Clock = $null)
    $first = $script:Results.Count
    & $Run
    $firstFails = @($script:Results | Select-Object -Skip $first | Where-Object Status -EQ 'FAIL')
    if ($firstFails.Count -eq 0) { return }
    if ($Clock -and $Clock.Elapsed.TotalMinutes -gt $MaxMinutes) { Write-Host "NOTE: $Label failed; no time left to run it again."; return }
    Write-Host "NOTE: $Label failed; running it once more from a clean state. First run:"
    $firstFails | ForEach-Object { Write-Host "      $($_.Variant): $($_.Detail)" }
    $script:Results.RemoveRange($first, $script:Results.Count - $first)
    Reset-State
    & $Run
    $again = @($script:Results | Select-Object -Skip $first)
    if (-not ($again | Where-Object Status -EQ 'FAIL')) {
        $script:RetriedCases++
        foreach ($r in $again) { if ($r.Status -eq 'PASS') { $r.Status = 'RETRIED'; $r.Detail = "passed on the second try ($($r.Detail))" } }
        Write-Host "[RETRIED] $Label passed on the second try; the first run failed: $((@($firstFails | ForEach-Object { $_.Variant }) -join ', '))" -ForegroundColor Yellow
    }
}

$stage = Join-Path $env:ProgramData 'PleaseTweakWindows-roundtrip'
$scriptsDir = Join-Path $stage 'scripts'
$stateDir = Join-Path $stage 'state'
$logDir = Join-Path $stage 'logs'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

# --- Case list from the app's own catalog ----------------------------------------------------------
function Get-Case {
    $cases = New-Object System.Collections.Generic.List[object]
    $catalog = Join-Path $script:Config.RepoRoot 'src\PleaseTweakWindows\Services\Categories'
    foreach ($file in Get-ChildItem -LiteralPath $catalog -Filter '*Category.cs') {
        $text = [IO.File]::ReadAllText($file.FullName)
        $scripts = @([regex]::Matches($text, '\$"([^"]+\.ps1)"') | ForEach-Object { $_.Groups[1].Value.Replace('{S}', '\') })
        if ($scripts.Count -eq 0) { continue }
        $applyScript = $scripts[0]
        $revertScript = if ($scripts.Count -gt 1) { $scripts[1] } else { $scripts[0] }
        $rx = 'new SubTweak\(\s*"(?:[^"\\]|\\.)*",\s*SubTweakType\.Toggle,\s*"([^"]+)",\s*"([^"]+)"'
        foreach ($m in [regex]::Matches($text, $rx)) {
            $cases.Add([pscustomobject]@{
                    Apply = $m.Groups[1].Value; Revert = $m.Groups[2].Value; Pair = $m.Groups[1].Value
                    ApplyScript = $applyScript; RevertScript = $revertScript
                    Group = (Split-Path $applyScript -Parent)
                })
        }
    }
    foreach ($e in $ExtraPairs) {
        $cases.Add([pscustomobject]@{
                Apply = $e.Apply; Revert = $e.Revert; ApplyScript = $e.Script; RevertScript = $e.Script; Pair = ''
                Group = (Split-Path $e.Script -Parent)
            })
    }
    return $cases
}

# --- Starting a script the way the app does --------------------------------------------------------
function Invoke-Ptw {
    param([string]$Script, [string]$Action, [string]$Kind, [string]$Pair = '')

    $path = Join-Path $scriptsDir $Script
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $psExe
    $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Action "{1}"' -f $path, $Action
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $scriptsDir
    $runtime = Join-Path $scriptsDir '.runtime'
    $win = $env:SystemRoot
    $sys = Join-Path $win 'System32'
    $vars = $psi.EnvironmentVariables
    $vars['PTW_EMBEDDED'] = '1'
    if ($Kind) { $vars['PTW_ACTION_KIND'] = $Kind } else { [void]$vars.Remove('PTW_ACTION_KIND') }
    # The Apply id of the toggle, as ScriptExecutor.GetActionPair gives it; none for one-way buttons.
    if ($Pair) { $vars['PTW_ACTION_PAIR'] = $Pair } else { [void]$vars.Remove('PTW_ACTION_PAIR') }
    $vars['PTW_LOG_DIR'] = $logDir
    $vars['PTW_SCRIPTS_DIR'] = $scriptsDir
    $vars['PTW_STATE_DIR'] = $stateDir
    $vars['PTW_RUNTIME_DIR'] = $runtime
    $vars['TEMP'] = $runtime
    $vars['TMP'] = $runtime
    $vars['SystemRoot'] = $win
    $vars['windir'] = $win
    $vars['ComSpec'] = Join-Path $sys 'cmd.exe'
    $vars['PATH'] = (@($sys, $win, (Join-Path $sys 'Wbem'), (Join-Path $sys 'WindowsPowerShell\v1.0')) -join ';')

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $timedOut = $false
    if (-not $p.WaitForExit($script:Config.TimeoutSeconds * 1000)) {
        $timedOut = $true
        & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
        [void]$p.WaitForExit(10000)
    }
    $out = ($outTask.Result + $errTask.Result)
    $code = if ($timedOut) { -1 } else { $p.ExitCode }
    $p.Dispose()
    return [pscustomobject]@{ Exit = $code; Output = $out; Seconds = [int]$sw.Elapsed.TotalSeconds; TimedOut = $timedOut }
}

function Reset-State {
    if (Test-Path -LiteralPath $stateDir) { Get-ChildItem -LiteralPath $stateDir -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
}

function Initialize-Stage {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Path $scriptsDir, $stateDir, $logDir, (Join-Path $scriptsDir '.runtime') -Force | Out-Null
    Copy-Item -Path (Join-Path $script:Config.RepoRoot 'scripts\*') -Destination $scriptsDir -Recurse -Force
    & icacls.exe $stateDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
}

# --- Snapshots -------------------------------------------------------------------------------------
$script:Hives = @{ HKLM = [Microsoft.Win32.Registry]::LocalMachine; HKCU = [Microsoft.Win32.Registry]::CurrentUser }

function Format-RegValue {
    param($Key, [string]$Name)
    $kind = $Key.GetValueKind($Name)
    $raw = $Key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    switch ($kind) {
        'Binary' { $data = [BitConverter]::ToString([byte[]]$raw) }
        'MultiString' {
            # Service dependencies have no order and no case.
            $items = @($raw)
            if ($Name -eq 'DependOnService') { $items = @($items | ForEach-Object { ([string]$_).ToLowerInvariant() } | Sort-Object) }
            $data = ($items -join '|')
        }
        'DWord' { $data = [string]([uint32]([int64]$raw -band 0xFFFFFFFFL)) }
        default { $data = [string]$raw }
    }
    return "${kind}:$data"
}

function Add-RegKey {
    param([hashtable]$Snap, [string]$Hive, [string]$Sub, [int]$Depth, [string[]]$OnlyValues, [ref]$Budget)
    $key = $null
    try { $key = $script:Hives[$Hive].OpenSubKey($Sub) } catch { return }
    if (-not $key) { return }
    try {
        $Snap["$Hive\$Sub|<key>"] = 'present'
        foreach ($name in $key.GetValueNames()) {
            if ($OnlyValues -and ($OnlyValues -notcontains $name)) { continue }
            try {
                $text = Format-RegValue -Key $key -Name $name
                # An empty NameServer is the same as none (Windows leaves it behind after "reset to DHCP").
                if ($name -eq 'NameServer' -and $text -eq 'String:') { continue }
                $Snap["$Hive\$Sub|$name"] = $text
            } catch { Write-Verbose "skip $Sub $name" }
        }
        if ($Depth -gt 0 -and -not $OnlyValues) {
            foreach ($child in $key.GetSubKeyNames()) {
                $Budget.Value--
                if ($Budget.Value -le 0) { return }
                Add-RegKey -Snap $Snap -Hive $Hive -Sub "$Sub\$child" -Depth ($Depth - 1) -OnlyValues $null -Budget $Budget
            }
        }
    } finally { $key.Close() }
}

function Get-RegistryRoot {
    $roots = @{}
    $fixed = @(
        @('HKLM', 'SOFTWARE\Policies', 8), @('HKCU', 'Software\Policies', 8), @('HKLM', 'SOFTWARE\WOW6432Node\Policies', 8),
        @('HKLM', 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies', 8), @('HKCU', 'Software\Microsoft\Windows\CurrentVersion\Policies', 8),
        @('HKLM', 'SYSTEM\CurrentControlSet\Control\Lsa', 4), @('HKLM', 'SYSTEM\CurrentControlSet\Control\DeviceGuard', 6),
        @('HKLM', 'SYSTEM\CurrentControlSet\Control\CI', 4), @('HKLM', 'SYSTEM\CurrentControlSet\Control\SecurityProviders', 4),
        @('HKLM', 'SYSTEM\CurrentControlSet\Control\Session Manager\kernel', 1), @('HKLM', 'SYSTEM\CurrentControlSet\Control\Session Manager', 0),
        @('HKLM', 'SYSTEM\CurrentControlSet\Control\Power', 1), @('HKLM', 'SYSTEM\CurrentControlSet\Control\FileSystem', 0),
        @('HKLM', 'SYSTEM\CurrentControlSet\Control\Terminal Server', 1),
        @('HKLM', 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options', 2),
        @('HKLM', 'SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy', 3),
        @('HKLM', 'SYSTEM\CurrentControlSet\Control\Class', 3), @('HKLM', 'SYSTEM\CurrentControlSet\Enum\PCI', 6)
    )
    foreach ($f in $fixed) { $roots["$($f[0])|$($f[1])"] = [pscustomobject]@{ Hive = $f[0]; Sub = $f[1]; Depth = $f[2] } }

    $scriptFiles = Get-ChildItem -LiteralPath (Join-Path $script:Config.RepoRoot 'scripts') -Recurse -File -Include *.ps1
    foreach ($file in $scriptFiles) {
        $text = [IO.File]::ReadAllText($file.FullName)
        foreach ($m in [regex]::Matches($text, '(HKLM|HKCU):\\([^''"\r\n`,;)]+)')) {
            $hive = $m.Groups[1].Value
            $sub = $m.Groups[2].Value
            $dollar = $sub.IndexOf('$')
            $depth = 0
            if ($dollar -ge 0) { $sub = $sub.Substring(0, $dollar); $depth = 3 }
            $sub = $sub.TrimEnd('\')
            if (-not $sub) { continue }
            $segments = $sub.Split('\').Count
            if ($segments -le 3 -and $depth -gt 0) { $depth = 0 }
            $k = "$hive|$sub"
            if (-not $roots.ContainsKey($k)) { $roots[$k] = [pscustomobject]@{ Hive = $hive; Sub = $sub; Depth = $depth } }
        }
    }
    foreach ($reg in Get-ChildItem -LiteralPath (Join-Path $script:Config.RepoRoot 'scripts') -Recurse -File -Include *.reg) {
        $lines = $null
        try { $lines = [IO.File]::ReadAllLines($reg.FullName, [Text.Encoding]::Unicode) } catch { continue }
        if ($lines.Count -gt 0 -and $lines[0] -notmatch 'Windows Registry Editor') { $lines = [IO.File]::ReadAllLines($reg.FullName) }
        foreach ($line in $lines) {
            if ($line -match '^\[-?HKEY_(LOCAL_MACHINE|CURRENT_USER)\\(.+)\]$') {
                $hive = if ($Matches[1] -eq 'LOCAL_MACHINE') { 'HKLM' } else { 'HKCU' }
                $sub = $Matches[2]
                $k = "$hive|$sub"
                if (-not $roots.ContainsKey($k)) { $roots[$k] = [pscustomobject]@{ Hive = $hive; Sub = $sub; Depth = 1 } }
            }
        }
    }
    return @($roots.Values)
}

function Get-RegistrySnapshot {
    param([hashtable]$Snap)
    $budget = [ref]200000
    foreach ($r in $script:RegRoots) { Add-RegKey -Snap $Snap -Hive $r.Hive -Sub $r.Sub -Depth $r.Depth -OnlyValues $null -Budget $budget }
    $services = $script:Hives['HKLM'].OpenSubKey('SYSTEM\CurrentControlSet\Services')
    foreach ($svc in $services.GetSubKeyNames()) {
        Add-RegKey -Snap $Snap -Hive 'HKLM' -Sub "SYSTEM\CurrentControlSet\Services\$svc" -Depth 0 -OnlyValues @('Start', 'DelayedAutostart', 'DependOnService') -Budget $budget
    }
    $services.Close()
    foreach ($tcp in 'Tcpip', 'Tcpip6') {
        $ifaces = $script:Hives['HKLM'].OpenSubKey("SYSTEM\CurrentControlSet\Services\$tcp\Parameters\Interfaces")
        if (-not $ifaces) { continue }
        foreach ($i in $ifaces.GetSubKeyNames()) {
            Add-RegKey -Snap $Snap -Hive 'HKLM' -Sub "SYSTEM\CurrentControlSet\Services\$tcp\Parameters\Interfaces\$i" -Depth 0 -OnlyValues @('NameServer', 'EnableDHCP') -Budget $budget
        }
        $ifaces.Close()
    }
}

# Get-MpPreference in this long-running process returned values that a fresh process (like the scripts) did
# not see, so the preferences are read in a new process.
function Get-MpPreferenceFresh {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('mp-{0}.xml' -f [Guid]::NewGuid().ToString('N'))
    try {
        foreach ($try in 1..3) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            # Export only after a successful read: a failed read must not leave an empty file that looks like data.
            & $psExe -NoProfile -ExecutionPolicy Bypass -Command "`$p = Get-MpPreference -ErrorAction Stop; if (`$null -eq `$p) { exit 3 }; `$p | Export-Clixml -LiteralPath '$tmp'" 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmp)) {
                $obj = Import-Clixml -LiteralPath $tmp
                if ($null -ne $obj -and @($obj.PSObject.Properties).Count -gt 0) { return $obj }
            }
            Start-Sleep -Seconds 2
        }
        throw 'Get-MpPreference could not be read'
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

function Get-Flat {
    param($Object, [string]$Prefix, [hashtable]$Out, [int]$Depth = 0)
    if ($null -eq $Object -or $Depth -gt 3) { return }
    foreach ($p in $Object.PSObject.Properties) {
        if ($p.Name -match 'Cim|PSComputerName|Time|Date|Version|Signature|Last|Computer|Id$') { continue }
        $v = $p.Value
        if ($null -eq $v) { continue }
        if ($v -is [string] -or $v -is [ValueType] -or $v -is [Enum]) { $Out["$Prefix.$($p.Name)"] = [string]$v }
        elseif ($v -is [array] -and ($v.Count -eq 0 -or $v[0] -is [string] -or $v[0] -is [ValueType])) { $Out["$Prefix.$($p.Name)"] = (@($v) -join ',') }
        elseif ($v -isnot [array]) { Get-Flat -Object $v -Prefix "$Prefix.$($p.Name)" -Out $Out -Depth ($Depth + 1) }
    }
}

function Get-FullSnapshot {
    param([switch]$Slow)
    $snap = @{}
    Get-RegistrySnapshot -Snap $snap

    try {
        $mp = Get-MpPreferenceFresh
        $flat = @{}
        Get-Flat -Object $mp -Prefix 'defender' -Out $flat
        foreach ($k in $flat.Keys) { $snap["mp|$k"] = $flat[$k] }
    } catch { $snap['mp|unavailable'] = 'x' }

    try {
        $pm = Get-ProcessMitigation -System -ErrorAction Stop
        $flat = @{}
        Get-Flat -Object $pm -Prefix 'system' -Out $flat
        foreach ($k in $flat.Keys) { $snap["mitigation|$k"] = $flat[$k] }
    } catch { $snap['mitigation|unavailable'] = 'x' }

    try {
        $csv = & auditpol.exe /get /category:* /r 2>$null | ConvertFrom-Csv
        foreach ($r in $csv) { if ($r.'Subcategory GUID') { $snap["audit|$($r.'Subcategory GUID')"] = [string]$r.'Inclusion Setting' } }
    } catch { $snap['audit|unavailable'] = 'x' }

    $inf = Join-Path ([IO.Path]::GetTempPath()) ("snap-{0}.inf" -f [Guid]::NewGuid().ToString('N'))
    try {
        & secedit.exe /export /cfg $inf /areas SECURITYPOLICY 2>&1 | Out-Null
        if (Test-Path -LiteralPath $inf) {
            $section = ''
            foreach ($line in [IO.File]::ReadAllLines($inf)) {
                if ($line -match '^\[(.+)\]$') { $section = $Matches[1]; continue }
                if ($line -match '^\s*([^=]+?)\s*=\s*(.*)$' -and $Matches[1] -notmatch 'Revision|signature') { $snap["secedit|$section|$($Matches[1])"] = $Matches[2] }
            }
        }
    } finally { Remove-Item -LiteralPath $inf -Force -ErrorAction SilentlyContinue }

    try {
        foreach ($a in Get-DnsClientServerAddress -ErrorAction Stop) { $snap["dns|$($a.InterfaceAlias)|$($a.AddressFamily)"] = (@($a.ServerAddresses) -join ',') }
    } catch { $snap['dns|unavailable'] = 'x' }

    $power = & powercfg.exe /q SCHEME_CURRENT 2>$null
    $sub = ''
    $setting = ''
    foreach ($line in $power) {
        if ($line -match 'Subgroup GUID:\s*(\S+)') { $sub = $Matches[1] }
        elseif ($line -match 'Power Setting GUID:\s*(\S+)') { $setting = $Matches[1] }
        elseif ($line -match 'Current (AC|DC) Power Setting Index:\s*(\S+)') { $snap["power|$sub|$setting|$($Matches[1])"] = $Matches[2] }
    }
    $snap['power|scheme'] = [string](& powercfg.exe /getactivescheme 2>$null)
    $snap['power|hibernate-available'] = [string](& powercfg.exe /a 2>$null | Select-String -SimpleMatch 'Hibernate' | Select-Object -First 1)

    try {
        foreach ($t in Get-ScheduledTask -ErrorAction Stop) { $snap["task|$($t.TaskPath)$($t.TaskName)"] = if ($t.State -eq 'Disabled') { 'Disabled' } else { 'Enabled' } }
    } catch { $snap['task|unavailable'] = 'x' }

    try {
        foreach ($b in Get-NetAdapterBinding -ErrorAction Stop) { $snap["binding|$($b.Name)|$($b.ComponentID)"] = [string]$b.Enabled }
        foreach ($c in Get-NetConnectionProfile -ErrorAction Stop) { $snap["netcategory|$($c.InterfaceAlias)"] = [string]$c.NetworkCategory }
    } catch { $snap['binding|unavailable'] = 'x' }

    try {
        $s = Get-SmbServerConfiguration -ErrorAction Stop
        foreach ($n in 'RequireSecuritySignature', 'EnableSecuritySignature', 'EncryptData', 'RejectUnencryptedAccess', 'EnableSMB1Protocol') { $snap["smbserver|$n"] = [string]$s.$n }
        $c = Get-SmbClientConfiguration -ErrorAction Stop
        foreach ($n in 'RequireSecuritySignature', 'EnableSecuritySignature', 'EnableInsecureGuestLogons') { $snap["smbclient|$n"] = [string]$c.$n }
    } catch { $snap['smb|unavailable'] = 'x' }

    $bcd = & bcdedit.exe /enum '{current}' 2>$null
    foreach ($line in $bcd) { if ($line -match '^(\w+)\s{2,}(.+)$') { $snap["bcd|$($Matches[1])"] = $Matches[2].Trim() } }

    if ($Slow) {
        try {
            foreach ($f in Get-WindowsOptionalFeature -Online -ErrorAction Stop) { $snap["feature|$($f.FeatureName)"] = [string]$f.State }
        } catch { $snap['feature|unavailable'] = 'x' }
    }
    # A pause is compared by whether it exists, not by the time it was written.
    foreach ($k in @($snap.Keys | Where-Object { $_ -match '\|Pause(Feature|Quality)?Updates(Start|End|Expiry)Time$' })) { $snap[$k] = 'String:<date>' }
    return $snap
}

function Get-Noise {
    param([hashtable]$A, [hashtable]$B)
    $noise = @{}
    foreach ($k in (@($A.Keys) + @($B.Keys))) { if ($A[$k] -ne $B[$k]) { $noise[$k] = $true } }
    return $noise
}

function Compare-Snapshot {
    param([hashtable]$Before, [hashtable]$After, [string]$Prefix = '', [hashtable]$Allow)
    $diff = New-Object System.Collections.Generic.List[string]
    $keys = @($Before.Keys) + @($After.Keys) | Sort-Object -Unique
    # A domain that could not be read in one of the two snapshots is not compared.
    $blind = @($keys | Where-Object { $_.EndsWith('|unavailable') } | ForEach-Object { $_.Split('|')[0] + '|' } | Sort-Object -Unique)
    if ($blind -contains 'mp|') { $script:MpBlind++ }
    foreach ($k in $keys) {
        if ($script:Noise.ContainsKey($k) -or $k -match $script:IgnorePattern -or (Test-ScopedNoise $k)) { continue }
        if ($Allow -and $Allow.ContainsKey($k)) { continue }
        $skipDomain = $false
        foreach ($b in $blind) { if ($k.StartsWith($b)) { $skipDomain = $true } }
        if ($skipDomain) { continue }
        if ($k.EndsWith('|<key>')) { continue }
        if ($Prefix -and -not $k.StartsWith($Prefix)) { continue }
        $b = $Before[$k]
        $a = $After[$k]
        if ($null -eq $b -and $null -ne $a) { $diff.Add("+ $k = $a") }
        elseif ($null -ne $b -and $null -eq $a) { $diff.Add("- $k (was $b)") }
        elseif ($b -ne $a) { $diff.Add("~ $k : $b -> $a") }
    }
    return , $diff
}

# Registry keys left behind empty after Restore: harmless, shown for information only.
function Get-LeftKey {
    param([hashtable]$Before, [hashtable]$After)
    return @($After.Keys | Where-Object { $_.EndsWith('|<key>') -and -not $Before.ContainsKey($_) -and $_ -notmatch $script:IgnorePattern } | Sort-Object)
}

function Show-Diff {
    param($Diff, [string]$Title)
    Write-Host "    $Title ($($Diff.Count) differences)"
    foreach ($d in ($Diff | Select-Object -First 40)) { Write-Host "      $d" }
    if ($Diff.Count -gt 40) { Write-Host "      ... $($Diff.Count - 40) more" }
}

# --- Putting registry state back (the harness's own cleanup, independent of the scripts) ------------
function ConvertTo-RegData {
    param([string]$Text)
    $kind, $data = $Text.Split(':', 2)
    switch ($kind) {
        'DWord' { return @($kind, [int]([uint32]$data -band 0xFFFFFFFFL -as [uint32] | ForEach-Object { [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]$_), 0) })) }
        'QWord' { return @($kind, [int64]$data) }
        'MultiString' { return @($kind, [string[]]($data -split '\|')) }
        'Binary' { return @($kind, [byte[]]@($data -split '-' | Where-Object { $_ } | ForEach-Object { [Convert]::ToByte($_, 16) })) }
        default { return @($kind, $data) }
    }
}

function Set-RawRegistry {
    param([string]$SnapKey, [string]$Text)
    $pathPart, $name = $SnapKey.Split('|', 2)
    $hive, $sub = $pathPart.Split('\', 2)
    $root = $script:Hives[$hive]
    try {
        $key = $root.OpenSubKey($sub, $true)
        if (-not $key) { $key = $root.CreateSubKey($sub) }
        try {
            $kind, $data = ConvertTo-RegData -Text $Text
            $key.SetValue($name, $data, [Microsoft.Win32.RegistryValueKind]$kind)
        } finally { $key.Close() }
    } catch { Write-Verbose "cannot reset $sub $name : $($_.Exception.Message)" }
}

function Remove-RawRegistry {
    param([string]$SnapKey)
    $pathPart, $name = $SnapKey.Split('|', 2)
    $hive, $sub = $pathPart.Split('\', 2)
    $root = $script:Hives[$hive]
    if ($name -eq '<key>') {
        try { $root.DeleteSubKeyTree($sub, $false) } catch { Write-Verbose "key $sub" }
        return
    }
    try {
        $key = $root.OpenSubKey($sub, $true)
        if ($key) { try { $key.DeleteValue($name, $false) } finally { $key.Close() } }
    } catch { Write-Verbose "cannot remove $sub $name" }
}

# Brings the registry values in $Target back after a failed case, so one failure does not hide the next.
# Defender preferences are not in the registry snapshot; put the ones a test changed back.
function Restore-DefenderPref {
    param([hashtable]$Target)
    $fixed = 0
    try { $cur = Get-MpPreferenceFresh } catch { return 0 }
    foreach ($k in @($Target.Keys | Where-Object { $_ -match '^mp\|defender\.[A-Za-z0-9]+$' })) {
        $name = $k.Substring('mp|defender.'.Length)
        $want = [string]$Target[$k]
        if ([string]$cur.$name -eq $want) { continue }
        try {
            $value = if ($want -in 'True', 'False') { [bool]::Parse($want) } elseif ($want -match '^-?\d+$') { [int]$want } else { $want }
            $one = @{ $name = $value }
            Set-MpPreference @one -ErrorAction Stop
            $fixed++
        } catch { Write-Host "    cleanup: Defender preference $name could not be set back to $want ($($_.Exception.Message))" }
    }
    return $fixed
}

function Restore-RegistryFromSnapshot {
    param([hashtable]$Target)
    $now = @{}
    Get-RegistrySnapshot -Snap $now
    $fixed = 0
    $fixed += Restore-DefenderPref -Target $Target
    $plan = [regex]::Match([string]$Target['power|scheme'], '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}').Value
    if ($plan -and $now['power|scheme'] -notmatch $plan) { & powercfg.exe /setactive $plan 2>&1 | Out-Null; $fixed++ }
    foreach ($k in @($now.Keys)) {
        if ($script:Noise.ContainsKey($k) -or $k -notmatch '^HK(LM|CU)\\') { continue }
        if (-not $Target.ContainsKey($k) -and -not $k.EndsWith('|<key>')) { Remove-RawRegistry -SnapKey $k; $fixed++ }
    }
    foreach ($k in @($Target.Keys)) {
        if ($script:Noise.ContainsKey($k) -or $k -notmatch '^HK(LM|CU)\\' -or $k.EndsWith('|<key>')) { continue }
        if ($now[$k] -ne $Target[$k]) { Set-RawRegistry -SnapKey $k -Text $Target[$k]; $fixed++ }
    }
    foreach ($k in @($now.Keys | Where-Object { $_.EndsWith('|<key>') })) {
        if (-not $Target.ContainsKey($k) -and -not $script:Noise.ContainsKey($k)) { Remove-RawRegistry -SnapKey $k }
    }
    return $fixed
}

# --- Starting points set by the user ---------------------------------------------------------------
# Without -Servers the current servers become static, so name resolution keeps working.
function Set-StaticDnsServer {
    param([string[]]$Servers)
    $a = Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses.Count -gt 0 -and $_.InterfaceAlias -notmatch 'Loopback' } | Select-Object -First 1
    if (-not $a) { throw 'no adapter with DNS servers' }
    $script:DnsAlias = $a.InterfaceAlias
    if (-not $Servers) { $Servers = @($a.ServerAddresses) }
    Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses $Servers
}

function Reset-DnsToDhcp {
    if ($script:DnsAlias) { Set-DnsClientServerAddress -InterfaceAlias $script:DnsAlias -ResetServerAddresses -ErrorAction SilentlyContinue }
}

# Values Apply changed, as the user's own different setting: a third value for numbers and text.
function Set-UserRegistryValue {
    param([hashtable]$Base, [hashtable]$Tweaked)
    $injected = New-Object System.Collections.Generic.List[string]
    foreach ($k in $Tweaked.Keys) {
        if ($k.EndsWith('|<key>') -or $script:Noise.ContainsKey($k)) { continue }
        # The app's own marker values are not settings a user has.
        if ($k -match '\\Software\\PleaseTweakWindows\|') { continue }
        if ($Base[$k] -eq $Tweaked[$k]) { continue }
        $isService = $k -match '^HKLM\\SYSTEM\\CurrentControlSet\\Services\\[^\\]+\|Start$'
        $allowed = $k -match '^HKCU\\' -or $k -match '^HKLM\\SOFTWARE\\' -and $k -notmatch '^HKLM\\SOFTWARE\\Microsoft\\Windows NT\\'
        if (-not ($allowed -or $isService)) { continue }
        $tweakedText = $Tweaked[$k]
        $kind = if ($tweakedText) { $tweakedText.Split(':', 2)[0] } else { $Base[$k].Split(':', 2)[0] }
        $user = $null
        if ($kind -eq 'DWord') {
            $values = @($Base[$k], $Tweaked[$k]) | Where-Object { $_ } | ForEach-Object { [int64]($_.Split(':', 2)[1]) }
            $candidates = if ($isService) { @(3, 2, 4) } else { @(7, 8, 9, 10) }
            $pick = $candidates | Where-Object { $values -notcontains $_ } | Select-Object -First 1
            if ($null -ne $pick) { $user = "DWord:$pick" }
        } elseif ($kind -eq 'String') {
            $user = 'String:ptw-user-value'
        }
        if (-not $user) { continue }
        $baseKind = if ($Base[$k]) { $Base[$k].Split(':', 2)[0] } else { $kind }
        if ($baseKind -ne $kind) { continue }
        Set-RawRegistry -SnapKey $k -Text $user
        $injected.Add($k)
    }
    return $injected
}

# Output that says the machine cannot do what the tweak asks: the pair is skipped, not failed.
$script:UnsupportedPattern = 'firmware does not support hibernation|Memory Integrity is not confirmed running|not supported on this (edition|platform|build)'
function Test-Unsupported {
    param($Result)
    return [bool]($Result.Output -match $script:UnsupportedPattern)
}

# Registry values that differ between two snapshots.
function Get-ChangedKey {
    param([hashtable]$Before, [hashtable]$After)
    return @(@($Before.Keys) + @($After.Keys) | Sort-Object -Unique | Where-Object {
            $_ -match '^HK(LM|CU)\\' -and -not $_.EndsWith('|<key>') -and -not $script:Noise.ContainsKey($_) -and
            $_ -notmatch $script:IgnorePattern -and -not (Test-ScopedNoise $_) -and $Before[$_] -ne $After[$_]
        })
}

# --- The tests -------------------------------------------------------------------------------------
function Test-Case {
    param($Case)

    $name = "$($Case.Apply) <-> $($Case.Revert)"
    $script:CaseIds = $Case.Apply
    $applyKind = 'apply'
    $slow = [bool]($Case.Apply -match $SlowDomainPattern -or $Case.Revert -match $SlowDomainPattern)
    Write-Host "::group::$name"
    try {
        Reset-State
        $s0 = Get-FullSnapshot -Slow:$slow
        $script:Baseline = Get-MpPreference -ErrorAction SilentlyContinue

        # What the released version's Restore gives from the tweaked state (no record): the documented default.
        $o1 = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind '' -Pair $Case.Pair
        [void](Invoke-Ptw -Script $Case.RevertScript -Action $Case.Revert -Kind '' -Pair $Case.Pair)
        $rOld = Get-FullSnapshot -Slow:$slow
        Restore-AfterFailure -Baseline $s0

        $r1 = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind $applyKind -Pair $Case.Pair
        $s1 = Get-FullSnapshot -Slow:$slow
        Write-Host ('    saved state after Apply: ' + ((Get-ChildItem -LiteralPath $stateDir -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ', '))
        $mpState = Join-Path $stateDir 'defender-preferences.json'
        if (Test-Path -LiteralPath $mpState) {
            try { Write-Host ('    Defender record: ' + ((@((Get-Content -LiteralPath $mpState -Raw | ConvertFrom-Json).Items) | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '; ')) } catch { Write-Host '    Defender record unreadable' }
        }
        if ($r1.Exit -ne 0) {
            if (Test-Unsupported $r1) {
                Add-Result $name 'apply' 'SKIP' 'the machine does not support this setting'
            } else {
                Add-Result $name 'apply' 'FAIL' "exit code $($r1.Exit)$(if ($r1.TimedOut) { ' (timed out)' })"
                Write-Host ($r1.Output -split "`r?`n" | Select-Object -Last 25 | Out-String)
            }
            Restore-AfterFailure -Baseline $s0
            return
        }
        $changed = Compare-Snapshot -Before $s0 -After $s1
        if ($changed.Count -eq 0) {
            Add-Result $name 'round trip' 'SKIP' 'Apply changed nothing this snapshot can see (setting unsupported on this image, or outside the snapshot)'
            Restore-AfterFailure -Baseline $s0
            return
        }
        Write-Host "    Apply changed $($changed.Count) settings"
        $script:Touched[$Case.Apply] = @{ Case = $Case; After = $s1; Keys = @(Get-ChangedKey -Before $s0 -After $s1) }

        $r2 = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind $applyKind -Pair $Case.Pair
        $s1b = Get-FullSnapshot -Slow:$slow
        $again = Compare-Snapshot -Before $s1 -After $s1b
        if ($r2.Exit -ne 0) {
            Add-Result $name 'apply twice' 'FAIL' "second Apply exit code $($r2.Exit)"
            Write-Host ($r2.Output -split "`r?`n" | Select-Object -Last 15 | Out-String)
        } elseif ($again.Count -gt 0) {
            Add-Result $name 'apply twice' 'FAIL' 'second Apply changed the state again'
            Show-Diff $again 'second Apply'
        } else {
            Add-Result $name 'apply twice' 'PASS'
        }

        $r3 = Invoke-Ptw -Script $Case.RevertScript -Action $Case.Revert -Kind 'revert' -Pair $Case.Pair
        $s2 = Get-FullSnapshot -Slow:$slow
        # A value that Apply found already equal to the tweak cannot be told from one an older version wrote:
        # Restore then gives the documented default, as the released version did.
        $allow = @{}
        foreach ($k in (@($s0.Keys) + @($s2.Keys) | Sort-Object -Unique)) {
            if ($s0[$k] -eq $s1[$k] -and $s2[$k] -ne $s0[$k] -and $s2[$k] -eq $rOld[$k]) { $allow[$k] = $true }
        }
        # Restore of DoH removes the encrypted-DNS templates and leaves the DNS servers on purpose (it says so).
        if ($Case.Apply -eq 'doh-enable') { foreach ($k in (@($s0.Keys) + @($s2.Keys))) { if ($k -match '^dns\||\|NameServer$') { $allow[$k] = $true } } }
        # "0" (not configured) of the threat default actions cannot be set with Set-MpPreference, by anyone.
        foreach ($k in @($s0.Keys)) { if ($k -match '^mp\|defender\.(Low|Moderate|High|Severe)ThreatDefaultAction$' -and $s0[$k] -eq '0') { $allow[$k] = $true } }
        # wu-default never brings back a stop or pause, even when it was there before Apply (rule of the app).
        if ($Case.Revert -eq 'wu-default') { foreach ($k in @($s0.Keys)) { if ($k -match 'WindowsUpdate\\AU\|(AUOptions|NoAutoUpdate)$' -and -not $s2.ContainsKey($k)) { $allow[$k] = $true } } }
        $left = Compare-Snapshot -Before $s0 -After $s2 -Allow $allow
        $leftItems = @($left | ForEach-Object { $_ })
        $allowed = @(Compare-Snapshot -Before $s0 -After $s2 | ForEach-Object { $_ } | Where-Object { $_ -notin $leftItems })
        if ($allowed.Count -gt 0) {
            Write-Host "    NOTE: $($allowed.Count) values were already equal to the tweak before Apply; Restore wrote the documented default:"
            $allowed | Select-Object -First 8 | ForEach-Object { Write-Host "      $_" }
        }
        if ($r3.Exit -ne 0 -and (Test-Unsupported $r3)) {
            Add-Result $name 'restore' 'SKIP' 'the machine does not support restoring this setting'
        } elseif ($r3.Exit -ne 0) {
            Add-Result $name 'restore' 'FAIL' "Restore exit code $($r3.Exit)"
            Write-Host ($r3.Output -split "`r?`n" | Select-Object -Last 15 | Out-String)
            Show-Diff $left 'after Restore, compared with before Apply'
        } elseif ($left.Count -gt 0) {
            Add-Result $name 'restore' 'FAIL' "$($left.Count) settings differ from before Apply"
            Show-Diff $left 'after Restore, compared with before Apply'
            Write-Host ($r3.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 14 | Out-String)
        } else {
            Add-Result $name 'restore' 'PASS'
        }
        $keys = Get-LeftKey -Before $s0 -After $s2
        if ($keys.Count -gt 0) { Write-Host "    NOTE: $($keys.Count) empty registry keys remain after Restore:"; $keys | Select-Object -First 10 | ForEach-Object { Write-Host "      $_" } }
        if ($left.Count -gt 0) { Restore-AfterFailure -Baseline $s0 }

        # User had set it differently.
        Reset-State
        $scenario = $UserScenarios[$Case.Apply]
        $skipUser = $false
        $injected = @()
        $userNote = ''
        try {
            if ($scenario) {
                & $scenario.Setup
                $userNote = $scenario.Note
            }
            $injected = @(Set-UserRegistryValue -Base $s0 -Tweaked $s1)
            if ($injected.Count -gt 0) { $userNote = ($userNote + " + $($injected.Count) registry values set to a third value").Trim(' +') }
        } catch {
            Add-Result $name 'user value' 'SKIP' "could not set up the starting point: $($_.Exception.Message)"
            $scenario = $null
            $injected = @()
        }
        if ($scenario -or $injected.Count -gt 0) {
            $u0 = Get-FullSnapshot -Slow:$slow
            if ((Compare-Snapshot -Before $s0 -After $u0).Count -eq 0) {
                Add-Result $name 'user value' 'SKIP' 'the starting point could not be set on this image (no change visible)'
                if ($scenario) { try { & $scenario.Cleanup } catch { Write-Verbose 'cleanup' } }
                Restore-AfterFailure -Baseline $s0
                $skipUser = $true
            }
            if (-not $skipUser) {
            $ra = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind $applyKind -Pair $Case.Pair
            $rr = Invoke-Ptw -Script $Case.RevertScript -Action $Case.Revert -Kind 'revert' -Pair $Case.Pair
            $u2 = Get-FullSnapshot -Slow:$slow
            # A value the user already had equal to the tweak is not recorded; Restore gives the documented default.
            $uallow = @{}
            foreach ($k in (@($u0.Keys) + @($u2.Keys) | Sort-Object -Unique)) {
                if ($u0[$k] -eq $s1[$k] -and $u2[$k] -ne $u0[$k] -and $s2[$k] -eq $u2[$k]) { $uallow[$k] = $true }
            }
            $uleft = Compare-Snapshot -Before $u0 -After $u2 -Allow $uallow
            if ($ra.Exit -ne 0 -or $rr.Exit -ne 0) {
                Add-Result $name 'user value' 'FAIL' "exit codes apply=$($ra.Exit) restore=$($rr.Exit)"
                Write-Host ((($ra.Output + $rr.Output) -split "`r?`n") | Select-Object -Last 15 | Out-String)
            } elseif ($Case.Apply -like 'wu-*') {
                # Default removes every stop or pause (even one the user set); the rest must be back as the user had it.
                $others = @($uleft | ForEach-Object { $_ } | Where-Object { $_ -notmatch 'NoAutoUpdate|AUOptions|\|Pause|Services\\[^\\]+\|Start' })
                $bad = @(Get-WuViolation)
                if ($others.Count -gt 0 -or $bad.Count -gt 0) {
                    Add-Result $name 'user value' 'FAIL' "$($others.Count + $bad.Count) settings wrong after Default ($userNote)"
                    $others + $bad | ForEach-Object { Write-Host "      $_" }
                } else {
                    Add-Result $name 'user value' 'PASS' 'Default removed every stop and pause and returned the rest to the user'
                }
            } elseif ($uleft.Count -gt 0) {
                Add-Result $name 'user value' 'FAIL' "$($uleft.Count) settings differ from the user's own values ($userNote)"
                Show-Diff $uleft "after Restore, compared with the user's starting point"
                Write-Host ($rr.Output -split "`r?`n" | Select-Object -Last 12 | Out-String)
                Show-Journal
            } else {
                Add-Result $name 'user value' 'PASS' $userNote
            }
            if ($scenario) { try { & $scenario.Cleanup } catch { Write-Host "    cleanup: $($_.Exception.Message)" } }
            Restore-AfterFailure -Baseline $s0
            }
        } else {
            Add-Result $name 'user value' 'SKIP' 'no registry value of this tweak can be set to another value safely, and no special starting point'
        }

        # Upgrade: tweaked by the released version, which wrote no record. Restore Default must then do what
        # the released version did (the documented default), not write back the tweaked value as "previous".
        Reset-State
        $o3 = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind '' -Pair $Case.Pair
        $n1 = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind $applyKind -Pair $Case.Pair
        $n2 = Invoke-Ptw -Script $Case.RevertScript -Action $Case.Revert -Kind 'revert' -Pair $Case.Pair
        $rNew = Get-FullSnapshot -Slow:$slow
        $diffUp = Compare-Snapshot -Before $rOld -After $rNew
        if (($n2.Exit -ne 0 -and (Test-Unsupported $n2)) -or ($n1.Exit -ne 0 -and (Test-Unsupported $n1))) {
            Add-Result $name 'upgrade' 'SKIP' 'the machine does not support this setting'
        } elseif ($o1.Exit -ne 0 -or $o3.Exit -ne 0 -or $n1.Exit -ne 0 -or $n2.Exit -ne 0) {
            Add-Result $name 'upgrade' 'FAIL' "exit codes old-apply=$($o1.Exit) old-apply-2=$($o3.Exit) apply=$($n1.Exit) restore=$($n2.Exit)"
            foreach ($bad in @($o1, $o3, $n1, $n2) | Where-Object { $_.Exit -ne 0 }) {
                Write-Host ($bad.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 14 | Out-String)
            }
        } elseif ($diffUp.Count -gt 0) {
            Add-Result $name 'upgrade' 'FAIL' "$($diffUp.Count) settings differ from what the released version's Restore gave"
            Show-Diff $diffUp 'Restore after an upgrade, compared with the released behaviour'
        } else {
            Add-Result $name 'upgrade' 'PASS'
        }
        Restore-AfterFailure -Baseline $s0
    } catch {
        Add-Result $name 'harness' 'FAIL' $_.Exception.Message
        Write-Host $_.ScriptStackTrace
    } finally {
        Write-Host '::endgroup::'
    }
}

# The saved values (registry names and numbers) show why a Restore left a value.
function Show-Journal {
    $file = Join-Path $stateDir 'registry-journal.json'
    if (-not (Test-Path -LiteralPath $file)) { Write-Host '    journal: none'; return }
    try {
        $entries = @((Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).Entries)
        Write-Host "    journal: $($entries.Count) entries (first 25)"
        $entries | Select-Object -First 25 | ForEach-Object { Write-Host ('      {0} existed={1} value={2} users={3}' -f $_.Key, $_.Existed, $_.Value, (@($_.Users) -join ',')) }
    } catch { Write-Host "    journal unreadable: $($_.Exception.Message)" }
}

# Puts the machine back to the snapshot between tests, so a failure does not spill into the next test.
function Restore-AfterFailure {
    param([hashtable]$Baseline)
    Reset-State
    try { [void](Restore-RegistryFromSnapshot -Target $Baseline) } catch { Write-Host "    cleanup failed: $($_.Exception.Message)" }
}

# "Default" for Windows Update must never bring back anything that stops or pauses updates, whoever set it.
function Get-WuViolation {
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($root in 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', 'HKLM:\SOFTWARE\WOW6432Node\Policies\Microsoft\Windows\WindowsUpdate') {
        $p = Get-ItemProperty -LiteralPath $root -ErrorAction SilentlyContinue
        if ($p) {
            foreach ($n in $p.PSObject.Properties.Name | Where-Object { $_ -like 'Pause*' }) { $found.Add("$root|$n exists") }
            if ($null -ne $p.DeferFeatureUpdatesPeriodInDays -and [int]$p.DeferFeatureUpdatesPeriodInDays -eq 365) { $found.Add("$root|DeferFeatureUpdatesPeriodInDays = 365 (the app's own mode)") }
            if ($null -ne $p.BranchReadinessLevel -and [int]$p.BranchReadinessLevel -eq 16) { $found.Add("$root|BranchReadinessLevel = 16 (the app's own mode)") }
        }
        $au = Get-ItemProperty -LiteralPath "$root\AU" -ErrorAction SilentlyContinue
        if ($au) {
            foreach ($n in 'NoAutoUpdate', 'AUOptions') { if ($null -ne $au.$n) { $found.Add("$root\AU|$n exists") } }
        }
    }
    foreach ($svc in 'wuauserv', 'UsoSvc', 'BITS', 'dosvc', 'WaaSMedicSvc') {
        $start = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$svc" -ErrorAction SilentlyContinue).Start
        if ($start -eq 4) { $found.Add("service $svc has start type 4 (Disabled)") }
    }
    return $found
}

# Upgrade: a mode written by the released version (no record), another mode with the new code, then Default.
function Test-WuDefault {
    param([string]$OldMode, [string]$NewMode)
    $name = "wu-default after $OldMode (released version) and $NewMode"
    $script:CaseIds = 'wu-'
    $wu = 'Windows Update\windows-update.ps1'
    $s0 = $null
    Write-Host "::group::$name"
    try {
        Reset-State
        $s0 = Get-FullSnapshot
        $o = Invoke-Ptw -Script $wu -Action $OldMode -Kind ''
        $n = Invoke-Ptw -Script $wu -Action $NewMode -Kind 'apply'
        $d = Invoke-Ptw -Script $wu -Action 'wu-default' -Kind 'revert'
        $bad = @(Get-WuViolation)
        if ($o.Exit -ne 0 -or $n.Exit -ne 0 -or $d.Exit -ne 0) {
            Add-Result $name 'wu default' 'FAIL' "exit codes $($o.Exit) $($n.Exit) $($d.Exit)"
            Write-Host ((($o.Output + $n.Output + $d.Output) -split "`r?`n") | Select-Object -Last 12 | Out-String)
        } elseif ($bad.Count -gt 0) {
            Add-Result $name 'wu default' 'FAIL' "$($bad.Count) settings still stop or pause updates; the script said: $((($d.Output -split "`r?`n") | Where-Object { $_ -match 'SUCCESS' } | Select-Object -First 1))"
            $bad | ForEach-Object { Write-Host "      $_" }
            Show-Journal
        } else {
            Add-Result $name 'wu default' 'PASS'
        }
    } catch {
        Add-Result $name 'wu default' 'FAIL' $_.Exception.Message
    } finally {
        if ($s0) { Restore-AfterFailure -Baseline $s0 }
        Write-Host '::endgroup::'
    }
}

# Tweaks from different categories that write the same value: Optimize Registry against the Customize toggles
# and the network security tweak that turns Remote Assistance off.
$CrossFirst = 'registry-apply'
$CrossOthers = @('theme-dark', 'taskbar-align-left', 'file-ext-show', 'taskview-hide', 'explorer-this-pc', 'scaling-fix', 'context-menu-classic', 'security-improve-network')
function Get-Touch {
    param($Case)
    $script:CaseIds = $Case.Apply
    Reset-State
    $before = Get-FullSnapshot
    try {
        $r = Invoke-Ptw -Script $Case.ApplyScript -Action $Case.Apply -Kind 'apply' -Pair $Case.Pair
        $after = Get-FullSnapshot
        if ($r.Exit -ne 0) {
            Add-Result "$($Case.Apply)" 'cross apply' 'FAIL' "exit code $($r.Exit)"
            Write-Host ($r.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 14 | Out-String)
            return
        }
        $script:Touched[$Case.Apply] = @{ Case = $Case; After = $after; Keys = @(Get-ChangedKey -Before $before -After $after) }
    } finally {
        Restore-AfterFailure -Baseline $before
    }
}

# --- Main ------------------------------------------------------------------------------------------
$cases = @(Get-Case)
$selected = New-Object System.Collections.Generic.List[object]
foreach ($c in $cases) {
    if ($Cross) { continue }
    if ($Group.Count -gt 0 -and $Group -notcontains $c.Group) { continue }
    if ($Only.Count -gt 0 -and $Only -notcontains $c.Apply) { continue }
    $selected.Add($c)
}
if ($Part -match '^(\d+)/(\d+)$') {
    $n = [int]$Matches[1]
    $m = [int]$Matches[2]
    $shared = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $selected.Count; $i++) { if (($i % $m) -eq ($n - 1)) { $shared.Add($selected[$i]) } }
    $selected = $shared
}
Write-Host "Round trip: $($selected.Count) of $($cases.Count) action pairs selected."
if ($List) { $selected | ForEach-Object { '{0}  {1} <-> {2}' -f $_.Group, $_.Apply, $_.Revert }; return }

$os = Get-CimInstance Win32_OperatingSystem
Write-Host "OS: $($os.Caption) $($os.Version); PowerShell $($PSVersionTable.PSVersion)"
Initialize-Stage
$script:RegRoots = Get-RegistryRoot
Write-Host "Snapshot roots: $($script:RegRoots.Count) registry roots"

$sw = [Diagnostics.Stopwatch]::StartNew()
$b1 = Get-FullSnapshot
Start-Sleep -Seconds 3
$b2 = Get-FullSnapshot
$script:Noise = Get-Noise -A $b1 -B $b2
Write-Host ("Baseline snapshot: {0} entries, {1} noisy entries ignored, {2}s for two snapshots" -f $b1.Count, $script:Noise.Count, [int]$sw.Elapsed.TotalSeconds)
foreach ($d in @('mp|unavailable', 'mitigation|unavailable', 'audit|unavailable', 'dns|unavailable', 'task|unavailable', 'binding|unavailable', 'smb|unavailable')) {
    if ($b1.ContainsKey($d)) { Write-Host "NOTE: $($d.Split('|')[0]) cannot be read on this machine, so it is not compared" }
}

if ($Cross) {
    foreach ($id in @($CrossFirst) + $CrossOthers) {
        $c = @($cases | Where-Object Apply -EQ $id) | Select-Object -First 1
        if (-not $c) { Add-Result $id 'cross apply' 'FAIL' 'no such action in the catalog'; continue }
        Get-Touch -Case $c
    }
}

foreach ($c in $selected) {
    $reason = $null
    if ($Excluded.ContainsKey($c.Apply)) { $reason = $Excluded[$c.Apply] }
    elseif ($Excluded.ContainsKey($c.Revert)) { $reason = $Excluded[$c.Revert] }
    if ($reason) { Add-Result "$($c.Apply) <-> $($c.Revert)" 'all' 'SKIP' "left out: $reason"; continue }
    if ($sw.Elapsed.TotalMinutes -gt 16) { Add-Result "$($c.Apply) <-> $($c.Revert)" 'all' 'SKIP' 'left out: time budget used up'; continue }
    Invoke-WithRetry -Label "$($c.Apply)" -Clock $sw -Run { Test-Case -Case $c }
}

if ($Group -contains 'Windows Update' -and -not $Cross) {
    foreach ($old in 'wu-disable', 'wu-pause-updates', 'wu-security-only') {
        foreach ($new in 'wu-secure', 'wu-security-only', 'wu-pause-updates') {
            if ($old -ne $new -or $old -ne 'wu-disable') { Invoke-WithRetry -Label "wu-default after $old and $new" -Clock $sw -Run { Test-WuDefault -OldMode $old -NewMode $new } }
        }
    }
}

# Two tweaks that write the same registry value. Restore of a Customize toggle always takes effect; Restore
# of any other tweak leaves a value another applied tweak needs, and says so. The value from before the first
# Apply comes back after the last Restore. Mode 'single': only the first is applied, then the second (never
# applied) is restored.
function Test-SharedValue {
    param($X, $Y, [string[]]$Shared, [hashtable]$After, [string]$Order, [string]$Mode = 'both')

    $first, $second = if ($Order -eq 'XY') { $X, $Y } else { $Y, $X }
    $script:CaseIds = "$($X.Apply) $($Y.Apply)"
    $name = if ($Mode -eq 'both') { "$($X.Apply) + $($Y.Apply), restoring $($first.Apply) first" } else { "$($first.Apply) applied, $($second.Apply) restored without being applied" }
    Write-Host "::group::shared values $name"
    $s0 = $null
    try {
        Reset-State
        $s0 = Get-FullSnapshot
        $only = @{}
        foreach ($k in $Shared) { $only[$k] = $After[$X.Apply][$k] }
        $injected = @(Set-UserRegistryValue -Base $s0 -Tweaked $only)
        $start = Get-FullSnapshot
        $a = Invoke-Ptw -Script $first.ApplyScript -Action $first.Apply -Kind 'apply' -Pair $first.Pair
        $b = if ($Mode -eq 'both') { Invoke-Ptw -Script $second.ApplyScript -Action $second.Apply -Kind 'apply' -Pair $second.Pair } else { $a }
        $applied = Get-FullSnapshot
        $restoring = if ($Mode -eq 'both') { $first } else { $second }
        $r1 = Invoke-Ptw -Script $restoring.RevertScript -Action $restoring.Revert -Kind 'revert' -Pair $restoring.Pair
        $afterFirst = Get-FullSnapshot
        $last = if ($Mode -eq 'both') { $second } else { $first }
        $r2 = Invoke-Ptw -Script $last.RevertScript -Action $last.Revert -Kind 'revert' -Pair $last.Pair
        $final = Get-FullSnapshot
        $from = if ($injected.Count -gt 0) { "from $($injected.Count) values set by the user" } else { 'from Windows defaults' }
        if ($a.Exit -ne 0 -or $b.Exit -ne 0 -or $r1.Exit -ne 0 -or $r2.Exit -ne 0) {
            Add-Result $name 'shared values' 'FAIL' "exit codes $($a.Exit) $($b.Exit) $($r1.Exit) $($r2.Exit)"
            foreach ($r in @($a, $b, $r1, $r2)) { if ($r.Exit -ne 0) { Write-Host ($r.Output -split "`r?`n" | Select-Object -Last 12 | Out-String) } }
        } else {
            $literal = $restoring.Group -eq 'Customize'
            if (-not $restoring.Pair) {
                # A restore-only button undoes every mode at once, so nothing is kept for another one.
                $problem = @()
                $what = ''
            } elseif ($literal) {
                $problem = @($Shared | Where-Object { $afterFirst[$_] -eq $After[$restoring.Apply][$_] -and $afterFirst[$_] -ne $start[$_] } | ForEach-Object { "$_ : still $($afterFirst[$_]) after Restore of $($restoring.Apply)" })
                $what = "Restore of $($restoring.Apply) left $($problem.Count) values at the tweaked value ($from)"
            } elseif ($Mode -eq 'single') {
                # Never applied: the documented default is written and the record stays for the applied tweak.
                $problem = @()
                $what = ''
            } else {
                $problem = @($Shared | Where-Object { $afterFirst[$_] -ne $applied[$_] } | ForEach-Object { "$_ : $($applied[$_]) -> $($afterFirst[$_])" })
                $what = "Restore of $($restoring.Apply) changed $($problem.Count) values that another applied tweak still uses ($from)"
                if ($problem.Count -eq 0 -and $r1.Output -notmatch 'still needed by|Kept ') {
                    $problem = @('the script kept the values but did not say so')
                    $what = "Restore of $($restoring.Apply) kept shared values without telling the user why ($from)"
                }
            }
            $stuck = @($Shared | Where-Object { $final[$_] -ne $start[$_] } | ForEach-Object { "$_ : $($start[$_]) -> $($final[$_])" })
            if ($problem.Count -gt 0) {
                Add-Result $name 'shared values' 'FAIL' $what
                $problem | Select-Object -First 10 | ForEach-Object { Write-Host "      $_" }
            } elseif ($stuck.Count -gt 0) {
                Add-Result $name 'shared values' 'FAIL' "after the last Restore $($stuck.Count) values differ from the start ($from)"
                $stuck | Select-Object -First 10 | ForEach-Object { Write-Host "      $_" }
            } else {
                Add-Result $name 'shared values' 'PASS' "$($Shared.Count) shared values, $from"
            }
        }
    } catch {
        Add-Result $name 'shared values' 'FAIL' $_.Exception.Message
    } finally {
        if ($s0) { Restore-AfterFailure -Baseline $s0 }
        Write-Host '::endgroup::'
    }
}

$names = @($script:Touched.Keys | Sort-Object)
$overlaps = New-Object System.Collections.Generic.List[object]
for ($i = 0; $i -lt $names.Count; $i++) {
    for ($j = $i + 1; $j -lt $names.Count; $j++) {
        $x = $script:Touched[$names[$i]]
        $y = $script:Touched[$names[$j]]
        if ($Cross -and $x['Case'].Apply -ne $CrossFirst -and $y['Case'].Apply -ne $CrossFirst) { continue }
        # The Windows Update modes share values by design; Test-WuDefault checks them.
        if ($x['Case'].Apply -like 'wu-*' -and $y['Case'].Apply -like 'wu-*') { continue }
        # Alternatives that are never applied together (DNS providers) share a value by design.
        if ($x['Case'].Apply -match '^(dns-|doh-)' -and $y['Case'].Apply -match '^(dns-|doh-)') { continue }
        $common = @($x['Keys'] | Where-Object { $y['Keys'] -contains $_ })
        if ($common.Count -gt 0) { $overlaps.Add(@{ X = $x; Y = $y; Common = $common }) }
    }
}
Write-Host "Values written by two different tweaks: $($overlaps.Count) overlapping pairs in this part"
foreach ($o in $overlaps) {
    Write-Host ("  {0} + {1}: {2}" -f $o.X['Case'].Apply, $o.Y['Case'].Apply, (($o.Common | Select-Object -First 6) -join '; '))
}
if ($Cross) {
    if ($overlaps.Count -eq 0) { Add-Result 'cross-category pairs' 'shared values' 'FAIL' 'no pair of tweaks wrote the same value, so nothing was tested' }
    foreach ($id in $CrossOthers) {
        if (-not ($overlaps | Where-Object { $_.X['Case'].Apply -eq $id -or $_.Y['Case'].Apply -eq $id })) {
            Add-Result "$CrossFirst + $id" 'shared values' 'SKIP' 'no shared value found on this machine'
        }
    }
}
$toTest = @($overlaps)
if ($Cross -and $Part -match '^(\d+)/(\d+)$') {
    $pn = [int]$Matches[1]; $pm = [int]$Matches[2]
    $toTest = @(for ($i = 0; $i -lt $overlaps.Count; $i++) { if (($i % $pm) -eq ($pn - 1)) { $overlaps[$i] } })
}
foreach ($o in $toTest) {
    $after = @{ $o.X['Case'].Apply = $o.X['After']; $o.Y['Case'].Apply = $o.Y['After'] }
    foreach ($test in @(@('XY', 'both'), @('YX', 'both'), @('XY', 'single'), @('YX', 'single'))) {
        if ($sw.Elapsed.TotalMinutes -gt 19) {
            Add-Result "$($o.X['Case'].Apply) + $($o.Y['Case'].Apply)" 'shared values' 'SKIP' 'left out: time budget used up'
            break
        }
        Invoke-WithRetry -Label "$($o.X['Case'].Apply) + $($o.Y['Case'].Apply) $($test -join ' ')" -Clock $sw -Run { Test-SharedValue -X $o.X['Case'] -Y $o.Y['Case'] -Shared $o.Common -After $after -Order $test[0] -Mode $test[1] }
    }
}

$pass = @($script:Results | Where-Object Status -EQ 'PASS').Count
$fail = @($script:Results | Where-Object Status -EQ 'FAIL').Count
$skip = @($script:Results | Where-Object Status -EQ 'SKIP').Count
Write-Host ''
$retried = @($script:Results | Where-Object Status -EQ 'RETRIED').Count
if ($script:MpBlind -gt 0) { Add-Result 'defender preferences' 'comparison' 'SKIP' "Get-MpPreference could not be read in $($script:MpBlind) comparisons, so they were not compared" }
if ($script:RetriedCases -gt $script:RetryLimit) {
    Add-Result 'job' 'retries' 'FAIL' "$($script:RetriedCases) cases needed a second try (limit $($script:RetryLimit)); that is not one-off noise"
    $fail = @($script:Results | Where-Object Status -EQ 'FAIL').Count
}
$skip = @($script:Results | Where-Object Status -EQ 'SKIP').Count
Write-Host "Round trip result: $pass passed, $retried passed on the second try, $fail failed, $skip skipped, $([int]$sw.Elapsed.TotalMinutes) minutes"

if ($env:GITHUB_STEP_SUMMARY) {
    $lines = @("### Apply and Restore round trip ($($Group -join ', '))", '', "$pass passed, $fail failed, $skip skipped", '', '| Action pair | Check | Result | Detail |', '|---|---|---|---|')
    foreach ($r in $script:Results) { $lines += ('| {0} | {1} | {2} | {3} |' -f $r.Case, $r.Variant, $r.Status, ($r.Detail -replace '\|', '/')) }
    $lines | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding UTF8
}
if ($fail -gt 0) { exit 1 }
exit 0
