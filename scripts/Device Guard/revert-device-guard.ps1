# Device Guard Revert Script

#Requires -RunAsAdministrator

[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$false)]
    [ValidateSet('Revert','Repair','RevertAndRepair')]
    [string]$Mode = 'RevertAndRepair',

    [Parameter(Mandatory=$false)]
    [string]$Action = ''
)

# Dot-source common functions
$scriptsRoot = Split-Path $PSScriptRoot -Parent
$commonFunctionsPath = Join-Path $scriptsRoot "CommonFunctions.ps1"
if (Test-Path $commonFunctionsPath) {
    . $commonFunctionsPath
} else {
    Write-Output "[-] CommonFunctions.ps1 not found; refusing to continue"
    exit 1
}

# Admin check (kept explicit for nicer message)
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]"Administrator")) {
    Write-PTWLog "Administrator privileges required" "ERROR"
    exit 1
}

function Restore-LsaProtection {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert LSA protection")) { return }
    if (Test-PTWState -Name 'device-guard-lsa-protection.json') {
        Restore-PTWRegistrySnapshot -StateName 'device-guard-lsa-protection.json'
        Write-PTWLog "Restored the LSA protection values saved before Apply (reboot to take effect)" "SUCCESS"
        return
    }
    # No snapshot: the tweak was applied by an older version, so the previous values are unknown.
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name 'RunAsPPL'
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name 'RunAsPPLBoot'
    Write-PTWLog "No values were saved before Apply, so RunAsPPL/RunAsPPLBoot were removed. This turns LSA protection OFF after a reboot; if it was on before, turn it back on in Windows Security > Device security > Core isolation." "WARNING"
}

# Shared VBS switches: while the other DeviceGuard tweak is still applied by this app they stay as
# they are; otherwise the values saved before the first HVCI/Credential Guard Apply are restored.
function Restore-VbsMasterIfUnused {
    param([Parameter(Mandatory)][ValidateSet('hvci', 'credential-guard')][string]$RevertedFeature)

    $otherState = if ($RevertedFeature -eq 'hvci') { 'device-guard-credential-guard.json' } else { 'device-guard-hvci.json' }
    if (Test-PTWState -Name $otherState) {
        $otherName = if ($RevertedFeature -eq 'hvci') { 'Credential Guard' } else { 'Memory Integrity' }
        Write-PTWLog "Kept the VBS master switches: still needed by $otherName" "INFO"
        return
    }
    if (Test-PTWState -Name 'device-guard-vbs.json') {
        Restore-PTWRegistrySnapshot -StateName 'device-guard-vbs.json'
        Write-PTWLog "Restored the VBS master switches saved before Apply" "INFO"
        return
    }
    Clear-VbsMasterIfUnused
}

# Fallback without a snapshot: clear shared VBS switches only when neither HVCI nor Credential Guard remains enabled.
function Clear-VbsMasterIfUnused {
    $dg = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard'
    $hvci = $null; $cg = $null
    try {
        $hvci = (Get-ItemProperty -Path "$dg\Scenarios\HypervisorEnforcedCodeIntegrity" -Name 'Enabled' -ErrorAction Stop).Enabled
    } catch {
        Write-Verbose "Could not read HVCI state: $($_.Exception.Message)"
    }
    try {
        $cg = (Get-ItemProperty -Path "$dg\Scenarios\CredentialGuard" -Name 'Enabled' -ErrorAction Stop).Enabled
    } catch {
        Write-Verbose "Could not read Credential Guard state: $($_.Exception.Message)"
    }
    if (($hvci -ne 1) -and ($cg -ne 1)) {
        Remove-RegValueSafe -Path $dg -Name 'EnableVirtualizationBasedSecurity'
        Remove-RegValueSafe -Path $dg -Name 'RequirePlatformSecurityFeatures'
        Write-PTWLog "Cleared VBS master switches (no DeviceGuard scenario remains enabled)" "INFO"
    } else {
        Write-PTWLog "Kept the VBS master switches: still needed by an enabled DeviceGuard scenario" "INFO"
    }
}

function Restore-HvciEnable {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert Memory Integrity (HVCI)")) { return }
    if (Test-PTWState -Name 'device-guard-hvci.json') {
        Restore-PTWRegistrySnapshot -StateName 'device-guard-hvci.json'
        Restore-VbsMasterIfUnused -RevertedFeature 'hvci'
        Write-PTWLog "Restored the Memory Integrity / HVCI values saved before Apply (reboot to take effect)" "SUCCESS"
        return
    }
    # No snapshot: deleting the values turns Memory Integrity off; it is not a return to a default-on state.
    $hvciKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'
    Remove-RegValueSafe -Path $hvciKey -Name 'Enabled'
    Remove-RegValueSafe -Path $hvciKey -Name 'WasEnabledBy'
    Clear-VbsMasterIfUnused
    Write-PTWLog "No values were saved before Apply, so the HVCI values were removed. This turns Memory Integrity OFF after a reboot; if it was on before, turn it back on in Windows Security > Device security > Core isolation." "WARNING"
}

function Restore-CredentialGuardEnable {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert Credential Guard")) { return }
    if (Test-PTWState -Name 'device-guard-credential-guard.json') {
        Restore-PTWRegistrySnapshot -StateName 'device-guard-credential-guard.json'
        Restore-VbsMasterIfUnused -RevertedFeature 'credential-guard'
        Write-PTWLog "Restored the Credential Guard values saved before Apply (reboot to take effect)" "SUCCESS"
        return
    }
    # No snapshot: remove the values so Windows decides again. Writing 0 would switch Credential Guard off
    # even where Windows enables it by default.
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\CredentialGuard' -Name 'Enabled'
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name 'LsaCfgFlags'
    Clear-VbsMasterIfUnused
    Write-PTWLog "No values were saved before Apply, so the Credential Guard values were removed and Windows decides again (reboot to take effect)." "WARNING"
}

function Restore-VulnDriverBlocklist {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert vulnerable driver blocklist")) { return }
    # Remove (back to "not configured") rather than forcing 0 — on Win11 22H2+ the blocklist is ON by default.
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config' -Name 'VulnerableDriverBlocklistEnable'
    Write-PTWLog "Reverted vulnerable driver blocklist to Windows default (reboot to take effect)" "SUCCESS"
}

function Restore-WDigestDisable {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert WDigest credential caching")) { return }
    # Remove the WDigest override to retain the default of disabled plaintext caching.
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest' -Name 'UseLogonCredential'
    Write-PTWLog "Reverted WDigest credential caching to Windows default (value removed)" "SUCCESS"
}

function Restore-HvciMandatory {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Remove HVCI UEFI lock configuration")) { return }
    # Removing the value cancels a not-yet-committed lock; a firmware-committed lock needs Microsoft's UEFI removal procedure.
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' -Name 'Locked'
    Write-PTWLog "Removed the HVCI UEFI lock configuration value. If the lock was already committed to firmware on a prior boot, clear it with Microsoft's documented UEFI lock removal procedure." "WARNING"
}

function Restore-SecureLaunch {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert System Guard Secure Launch")) { return }
    # Removed rather than set to 0, so a PC where Windows turns Secure Launch on by default keeps that default.
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\SystemGuard' -Name 'Enabled'
    Remove-RegValueSafe -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard' -Name 'ConfigureSystemGuardLaunch'
    Write-PTWLog "Reverted System Guard Secure Launch (values removed or put back; reboot to take effect)" "SUCCESS"
}

function Restore-KernelDmaProtection {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param()
    if (-not $PSCmdlet.ShouldProcess("System", "Revert Kernel DMA Protection policy")) { return }
    # Remove the policy so hardware controls Kernel DMA Protection.
    Remove-RegValueSafe -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Kernel DMA Protection' -Name 'DeviceEnumerationPolicy'
    Write-PTWLog "Reverted Kernel DMA Protection enumeration policy to Windows default (value removed)" "SUCCESS"
}

$actionMap = @{
    'security-lsa-protection-enable'        = @{ Revert = { Restore-LsaProtection } ; Repair = { } }
    'security-hvci-enable'                  = @{ Revert = { Restore-HvciEnable } ; Repair = { } }
    'security-credential-guard-enable'      = @{ Revert = { Restore-CredentialGuardEnable } ; Repair = { } }
    'security-vuln-driver-blocklist'        = @{ Revert = { Restore-VulnDriverBlocklist } ; Repair = { } }
    'security-wdigest-disable'              = @{ Revert = { Restore-WDigestDisable } ; Repair = { } }
    'security-hvci-mandatory'               = @{ Revert = { Restore-HvciMandatory } ; Repair = { } }
    'security-secure-launch'                = @{ Revert = { Restore-SecureLaunch } ; Repair = { } }
    'security-kernel-dma-protection'        = @{ Revert = { Restore-KernelDmaProtection } ; Repair = { } }
}

function Invoke-Mode {
    param([scriptblock]$RevertBlock, [scriptblock]$RepairBlock)

    $m = $Mode.ToLowerInvariant()
    if ($m -eq 'revert' -or $m -eq 'revertandrepair') {
        if ($RevertBlock) { & $RevertBlock }
    }
    if ($m -eq 'repair' -or $m -eq 'revertandrepair') {
        if ($RepairBlock) { & $RepairBlock }
    }
}

Write-PTWLog "Restore Default puts back the values saved before Apply for LSA protection, Memory Integrity and Credential Guard; other actions apply Windows defaults and do not reconstruct prior custom or organization-managed values." "INFO"

if ([string]::IsNullOrWhiteSpace($Action)) {
    Write-PTWLog "No -Action provided; running Mode=$Mode for all security revert actions." "INFO"

    # Run in a sensible order (policy/registry first, then repair)
    Invoke-Mode -RevertBlock { Restore-LsaProtection } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-HvciEnable } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-CredentialGuardEnable } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-VulnDriverBlocklist } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-WDigestDisable } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-HvciMandatory } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-SecureLaunch } -RepairBlock { }
    Invoke-Mode -RevertBlock { Restore-KernelDmaProtection } -RepairBlock { }

    Write-PTWLog "Done. A restart may be required for some changes to fully take effect." "SUCCESS"
    Exit-PTW
}

# Strip the -revert suffix before action-map lookup.
$k = $Action.ToLowerInvariant().Trim() -replace '-revert$', ''
if (-not $actionMap.ContainsKey($k)) {
    Write-PTWLog "Unknown action: $Action" "ERROR"
    Write-Output "Known actions: $($actionMap.Keys | Sort-Object | ForEach-Object { $_ } | Out-String)"
    exit 1
}

Write-PTWLog "Running Mode=$Mode for Action=$k" "INFO"
Invoke-Mode -RevertBlock $actionMap[$k].Revert -RepairBlock $actionMap[$k].Repair
Write-PTWLog "Done." "SUCCESS"
Exit-PTW
