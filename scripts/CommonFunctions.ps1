# Common Functions

# Use UTF-8 console output when a console host is available.
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
} catch {
    Write-Verbose "Could not set UTF-8 console output: $($_.Exception.Message)"
}

#region Pinned download URLs
# Pin third-party downloads to checksums in file-checksums.json.
$script:PTWDownloadUrls = @{
    SevenZip                 = 'https://www.7-zip.org/a/7z2501-x64.exe'
    NvidiaProfileInspector   = 'https://github.com/Orbmu2k/nvidiaProfileInspector/releases/download/2.4.0.31/nvidiaProfileInspector.zip'
    DisplayDriverUninstaller = 'https://www.wagnardsoft.com/DDU/download/DDU%20v18.1.4.0.exe'
}
#endregion

#region Runtime paths
$script:PTWRuntimeDir = if ($env:PTW_EMBEDDED -eq '1') {
    if (-not $env:PTW_SCRIPTS_DIR -or -not $env:PTW_RUNTIME_DIR) {
        throw 'PTW runtime paths were not provided by the application.'
    }

    $scriptsFull = [IO.Path]::GetFullPath($env:PTW_SCRIPTS_DIR).TrimEnd('\', '/')
    $runtimeFull = [IO.Path]::GetFullPath($env:PTW_RUNTIME_DIR)
    $scriptsPrefix = $scriptsFull + [IO.Path]::DirectorySeparatorChar
    if (-not $runtimeFull.StartsWith($scriptsPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'PTW runtime directory is outside the protected scripts directory.'
    }
    $runtimeFull
} else {
    Join-Path $env:TEMP ("PleaseTweakWindows-runtime-" + [Guid]::NewGuid().ToString('N'))
}

function Get-PTWRuntimePath {
    param([Parameter(Mandatory)][string]$Name)

    $runtimeFull = [IO.Path]::GetFullPath($script:PTWRuntimeDir).TrimEnd('\', '/')
    $path = [IO.Path]::GetFullPath((Join-Path $runtimeFull $Name))
    $runtimePrefix = $runtimeFull + [IO.Path]::DirectorySeparatorChar
    if (-not $path.StartsWith($runtimePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Runtime path escapes the protected directory: $Name"
    }
    if (-not (Test-Path -LiteralPath $runtimeFull)) {
        New-Item -ItemType Directory -Path $runtimeFull -Force -ErrorAction Stop | Out-Null
    }
    return $path
}

$script:PTWStateDir = if ($env:PTW_EMBEDDED -eq '1') {
    if (-not $env:PTW_STATE_DIR) {
        throw 'PTW protected state directory was not provided by the application.'
    }
    $stateFull = [IO.Path]::GetFullPath($env:PTW_STATE_DIR).TrimEnd('\', '/')
    $stateItem = Get-Item -LiteralPath $stateFull -Force -ErrorAction Stop
    if ($stateItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'PTW protected state directory is a reparse point.'
    }
    $stateFull
} else {
    $programData = [Environment]::GetFolderPath('CommonApplicationData')
    if ([string]::IsNullOrWhiteSpace($programData)) {
        throw 'Could not resolve ProgramData for protected PTW state.'
    }

    $productDir = Join-Path $programData 'PleaseTweakWindows'
    $existingProduct = Get-Item -LiteralPath $productDir -Force -ErrorAction SilentlyContinue
    if ($existingProduct -and ($existingProduct.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Protected PTW state parent is a reparse point: $productDir"
    }
    New-Item -ItemType Directory -Path $productDir -Force -ErrorAction Stop | Out-Null

    $stateDir = Join-Path $productDir 'state'
    $existingState = Get-Item -LiteralPath $stateDir -Force -ErrorAction SilentlyContinue
    if ($existingState -and ($existingState.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Protected PTW state path is a reparse point: $stateDir"
    }
    New-Item -ItemType Directory -Path $stateDir -Force -ErrorAction Stop | Out-Null
    & icacls.exe "$stateDir" /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Could not secure PTW state directory (icacls exit $LASTEXITCODE): $stateDir"
    }
    [IO.Path]::GetFullPath($stateDir).TrimEnd('\', '/')
}

function Get-PTWStatePath {
    param([Parameter(Mandatory)][string]$Name)

    $stateFull = [IO.Path]::GetFullPath($script:PTWStateDir).TrimEnd('\', '/')
    $path = [IO.Path]::GetFullPath((Join-Path $stateFull $Name))
    $statePrefix = $stateFull + [IO.Path]::DirectorySeparatorChar
    if (-not $path.StartsWith($statePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "State path escapes the protected directory: $Name"
    }
    return $path
}
#endregion

#region Wait-ForUser (PTW_EMBEDDED aware)
function Wait-ForUser {
    param([string]$Prompt = 'Press any key to continue...')
    
    if ($env:PTW_EMBEDDED -eq '1') {
        return
    }
    
    if ($Host -and $Host.UI -and $Host.UI.RawUI) {
        try {
            Write-Output $Prompt
            $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
            return
        } catch {
            Write-Verbose "Console ReadKey not available; falling back to Read-Host."
        }
    }
    Read-Host $Prompt | Out-Null
}
#endregion

#region Logging
function Write-PTWLog {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $prefix = switch ($Level) { "INFO" { "[*]" } "SUCCESS" { "[+]" } "WARNING" { "[!]" } "ERROR" { "[-]" } default { "[*]" } }
    Write-Output "$timestamp $prefix $Message"
}

function Write-PTWSuccess { param([string]$Text) Write-Output "[+] $Text" }
function Write-PTWWarning { param([string]$Text) Write-Output "[!] $Text" }
function Write-PTWError { param([string]$Text) Write-Output "[-] $Text" }
#endregion

#region Detailed File Logging (file-only, not visible in GUI)
# Write detailed daily logs when running in embedded mode.
$script:PTWDetailLogFile = $null

function Write-PTWDetail {
    param([string]$Message, [string]$Level = "INFO")
    if (-not $script:PTWDetailLogFile) { return }
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
    "$ts [$Level] $Message" | Add-Content -LiteralPath $script:PTWDetailLogFile -Encoding UTF8 -ErrorAction SilentlyContinue
}

if ($env:PTW_EMBEDDED -eq '1' -and $env:PTW_LOG_DIR) {
    $dateStamp = Get-Date -Format "yyyy-MM-dd"
    $script:PTWDetailLogFile = Join-Path $env:PTW_LOG_DIR "PleaseTweakWindows-detail-$dateStamp.log"

    try {
        $cutoff = (Get-Date).AddDays(-14)
        Get-ChildItem -LiteralPath $env:PTW_LOG_DIR -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^PleaseTweakWindows-(detail|transcript)-.*\.log$' -and $_.LastWriteTime -lt $cutoff } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        # Prune convenience snapshots without touching protected rollback state.
        # Defence in depth: skip a redirected backup folder and delete only Backup-RegistryPath file names.
        $backupCutoff = (Get-Date).AddDays(-30)
        $registryBackupPath = Join-Path $env:PTW_LOG_DIR 'registry-backups'
        $registryBackupDir = Get-Item -LiteralPath $registryBackupPath -Force -ErrorAction SilentlyContinue
        if ($registryBackupDir -and -not ($registryBackupDir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Get-ChildItem -LiteralPath $registryBackupPath -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^[A-Za-z0-9_-]+_\d{8}-\d{6}\.reg$' -and $_.LastWriteTime -lt $backupCutoff } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Verbose "Log retention cleanup failed: $($_.Exception.Message)"
    }

    # Enable full PowerShell transcripts only when PTW_TRANSCRIPT=1.
    if ($env:PTW_TRANSCRIPT -eq '1') {
        $script:PTWTranscriptFile = Join-Path $env:PTW_LOG_DIR "PleaseTweakWindows-transcript-$dateStamp.log"
        try {
            Start-Transcript -Path $script:PTWTranscriptFile -Append -Force | Out-Null
        } catch {
            Write-Verbose "PowerShell transcript could not start: $($_.Exception.Message)"
        }
    }

    # Log session header — the calling script name is derived from the call stack
    $callerScript = try { (Get-PSCallStack | Where-Object { $_.ScriptName -and $_.ScriptName -ne $MyInvocation.MyCommand.Path } | Select-Object -First 1).ScriptName } catch { $null }
    if (-not $callerScript) { $callerScript = $MyInvocation.ScriptName }
    $callerName = if ($callerScript) { [System.IO.Path]::GetFileName($callerScript) } else { "unknown" }
    Write-PTWDetail "================================================================"
    Write-PTWDetail "Script: $callerName | PID: $PID"
    Write-PTWDetail "================================================================"
}
#endregion

#region Network Helpers
function Get-ActiveAdapter {
    Get-NetAdapter | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -notlike '*Virtual*' -and $_.Name -notlike '*vEthernet*' }
}
#endregion

#region File Helpers
function Import-RegistryFile {
    param([Parameter(Mandatory=$true)][string]$RegFile, [switch]$Journal)
    Write-PTWDetail "IMPORT registry file: $RegFile"
    if (-not (Test-Path $RegFile)) {
        Write-PTWDetail "  SKIP (file not found)"
        return $false
    }

    # Verify registry payload integrity before importing it into HKLM.
    # Write-Warning keeps the message out of the return value; callers test the result as a boolean.
    if (-not (Test-PtwFileChecksum -Path $RegFile)) {
        Write-Warning "Registry file integrity check FAILED for $RegFile. Refusing to import."
        $script:PTWErrorCount++
        return $false
    }

    if ($Journal) {
        try {
            Register-PTWRegFileValue -RegFile $RegFile
        } catch {
            Write-Warning "Could not save the current values before importing ${RegFile}: $($_.Exception.Message)"
            $script:PTWErrorCount++
            return $false
        }
    }

    # Use reg.exe so registry import failures return a non-zero exit code.
    & reg.exe import "$RegFile" 2>&1 | Out-Null
    $success = ($LASTEXITCODE -eq 0)
    Write-PTWDetail "  $(if ($success) { 'OK' } else { "FAILED (exit code $LASTEXITCODE)" })"
    if (-not $success) { $script:PTWErrorCount++ }
    return $success
}
#endregion

#region Registry Helpers (Safe)
# Track failed registry mutations for dispatcher exit codes.
$script:PTWErrorCount = 0

# Dispatchers can call this in place of `exit 0` to signal failure when any helper failed.
function Exit-PTW {
    if ($script:PTWErrorCount -gt 0) { exit 1 } else { exit 0 }
}

function ConvertTo-PSDrivePath {
    param([string]$Path)
    if ($Path -match '^Registry::(.+)$') {
        $inner = $Matches[1]
        if ($inner -match '^(HKLM|HKCU|HKCR|HKU|HKCC)\\(.*)$') {
            return "$($Matches[1]):\$($Matches[2])"
        }
    }
    # Handle bare HKEY_* paths (e.g. from Get-ChildItem .Name on registry keys)
    if ($Path -match '^HKEY_LOCAL_MACHINE\\(.*)$') { return "HKLM:\$($Matches[1])" }
    if ($Path -match '^HKEY_CURRENT_USER\\(.*)$') { return "HKCU:\$($Matches[1])" }
    if ($Path -match '^HKEY_CLASSES_ROOT\\(.*)$') { return "HKCR:\$($Matches[1])" }
    return $Path
}

function Set-RegValueSafe {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('DWord','QWord','String','ExpandString','MultiString','Binary')][string]$Type,
        [Parameter(Mandatory)]$Value
    )
    $Path = ConvertTo-PSDrivePath $Path
    Write-PTWDetail "SET $Type $Path\$Name = $Value"
    try {
        if ($PSCmdlet.ShouldProcess("$Path\\$Name", "Set registry value")) {
            if (Invoke-PTWJournalRestore -Path $Path -Name $Name) { return }
            Add-PTWJournalEntry -Path $Path -Name $Name -NewKind $Type -NewValue $Value
            # Writing the value it already has changes nothing and fails on keys that only the system may write.
            if (Test-PTWRecordEqualsTarget -Record (Get-PTWRegistryValueRecord -Path $Path -Name $Name) -Kind $Type -Value $Value) {
                Write-PTWDetail "  OK (already set)"
                return
            }
            if (-not (Test-Path -LiteralPath $Path)) {
                New-Item -Path $Path -Force -ErrorAction Stop | Out-Null
                Write-PTWDetail "  Created registry key: $Path"
            }
            New-ItemProperty -Path $Path -Name $Name -PropertyType $Type -Value $Value -Force -ErrorAction Stop | Out-Null
            Write-PTWDetail "  OK"
        }
    } catch {
        Undo-PTWJournalEntry -Path $Path -Name $Name
        $script:PTWErrorCount++
        Write-PTWDetail "  FAILED: $($_.Exception.Message)" "ERROR"
        Write-Warning "Failed to set ${Path}\\${Name}: $($_.Exception.Message)"
    }
}

function Set-RegDword {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][int]$Value
    )
    Set-RegValueSafe -Path $Path -Name $Name -Type DWord -Value $Value
}

function Set-RegSz {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Value
    )
    Set-RegValueSafe -Path $Path -Name $Name -Type String -Value $Value
}

function Remove-RegValueSafe {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )
    $Path = ConvertTo-PSDrivePath $Path
    Write-PTWDetail "REMOVE value $Path\$Name"
    # A value recorded before Apply is put back instead of being removed.
    if (-not $WhatIfPreference) {
        try {
            if (Invoke-PTWJournalRestore -Path $Path -Name $Name) { return }
        } catch {
            $script:PTWErrorCount++
            Write-PTWDetail "  FAILED: $($_.Exception.Message)" "ERROR"
            Write-Warning "Failed to restore ${Path}\${Name}: $($_.Exception.Message)"
            return
        }
    }
    # Treat an already-absent registry value as a successful restore.
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-PTWDetail "  SKIP (key not found - already default)"
        return
    }
    # Get-ItemProperty answers for a missing "(Default)" too, so ask the key for its value names.
    if (-not (Get-PTWRegistryValueRecord -Path $Path -Name $Name).Existed) {
        Write-PTWDetail "  SKIP (value not found - already default)"
        return
    }
    try {
        if ($PSCmdlet.ShouldProcess("$Path\\$Name", "Remove registry value")) {
            Add-PTWJournalEntry -Path $Path -Name $Name -Removal
            if ($Name -eq '(Default)') {
                # Remove-ItemProperty cannot delete a key's unnamed value.
                $parts = [regex]::Match($Path, '^(HKLM|HKCU|HKCR):\\?(.*)$')
                $hive = @{ HKLM = [Microsoft.Win32.Registry]::LocalMachine; HKCU = [Microsoft.Win32.Registry]::CurrentUser; HKCR = [Microsoft.Win32.Registry]::ClassesRoot }[$parts.Groups[1].Value]
                if (-not $hive) { throw "Cannot delete the unnamed value of $Path." }
                $sub = $hive.OpenSubKey($parts.Groups[2].Value, $true)
                try { $sub.DeleteValue('') } finally { $sub.Dispose() }
            } else {
                Remove-ItemProperty -Path $Path -Name $Name -ErrorAction Stop
            }
            Write-PTWDetail "  OK (removed)"
        }
    } catch {
        Undo-PTWJournalEntry -Path $Path -Name $Name
        $script:PTWErrorCount++
        Write-PTWDetail "  FAILED: $($_.Exception.Message)" "ERROR"
        Write-Warning "Failed to remove ${Path}\\${Name}: $($_.Exception.Message)"
    }
}

function Remove-RegValue {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )
    Remove-RegValueSafe -Path $Path -Name $Name
}

function Remove-RegKeySafe {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param([Parameter(Mandatory)][string]$Path)
    $Path = ConvertTo-PSDrivePath $Path
    Write-PTWDetail "REMOVE key $Path"
    # Treat an already-absent registry key as a successful restore.
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-PTWDetail "  SKIP (key not found - already default)"
        return
    }
    try {
        if ($PSCmdlet.ShouldProcess($Path, "Remove registry key")) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            Write-PTWDetail "  OK (key removed)"
            Restore-PTWJournalUnderKey -Path $Path
        }
    } catch {
        $script:PTWErrorCount++
        Write-PTWDetail "  FAILED: $($_.Exception.Message)" "ERROR"
        Write-Warning "Failed to remove key ${Path}: $($_.Exception.Message)"
    }
}

function Remove-RegKey {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param([Parameter(Mandatory)][string]$Path)
    Remove-RegKeySafe -Path $Path
}

function Set-RegistryDefaultValueSafe {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        # The classic context menu override writes an empty (Default) value.
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )
    $Path = ConvertTo-PSDrivePath $Path
    Write-PTWDetail "SET default $Path\(Default) = $Value"
    try {
        if ($PSCmdlet.ShouldProcess("$Path\\(Default)", "Set registry default value")) {
            if (Invoke-PTWJournalRestore -Path $Path -Name '(Default)') { return }
            Add-PTWJournalEntry -Path $Path -Name '(Default)' -NewKind String -NewValue $Value
            if (-not (Test-Path -LiteralPath $Path)) {
                New-Item -Path $Path -Force -ErrorAction Stop | Out-Null
                Write-PTWDetail "  Created registry key: $Path"
            }
            New-ItemProperty -Path $Path -Name '(Default)' -PropertyType String -Value $Value -Force -ErrorAction Stop | Out-Null
            Write-PTWDetail "  OK"
        }
    } catch {
        $script:PTWErrorCount++
        Write-PTWDetail "  FAILED: $($_.Exception.Message)" "ERROR"
        Write-Warning "Failed to set default value for ${Path}: $($_.Exception.Message)"
    }
}
#endregion

#region Shared Security Helpers
# Shared by the split security categories.

function Test-DefenderTamperProtected {
    # Detect Tamper Protection before applying Defender preferences.
    try {
        return [bool](Get-MpComputerStatus -ErrorAction Stop).IsTamperProtected
    } catch {
        return $false
    }
}

# Changes a service's start type. Apply records the Start value first; Restore Default puts the recorded
# value back (and tells the service manager), and uses the caller's start type only without a record.
function Set-PTWServiceStartType {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('Automatic', 'Manual', 'Disabled')][string]$StartupType,
        [switch]$NeverDisabled
    )

    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    $code = switch ($StartupType) { 'Automatic' { 2 } 'Manual' { 3 } 'Disabled' { 4 } }
    if ($script:PTWActionKind -eq 'Revert') {
        if (Invoke-PTWJournalRestore -Path $key -Name 'Start') {
            $restored = (Get-ItemProperty -LiteralPath $key -Name 'Start' -ErrorAction SilentlyContinue).Start
            $mapped = switch ($restored) { 2 { 'Automatic' } 3 { 'Manual' } 4 { 'Disabled' } default { $null } }
            if (-not $mapped) { return }
            if (-not ($NeverDisabled -and $mapped -eq 'Disabled')) { $StartupType = $mapped }
        }
    } elseif ($script:PTWActionKind -eq 'Apply') {
        Add-PTWJournalEntry -Path $key -Name 'Start' -NewKind DWord -NewValue $code
    }
    Set-Service -Name $Name -StartupType $StartupType -ErrorAction Stop
}

function Disable-ClipboardService {
    foreach ($svcName in @('cbdhsvc')) {
        try {
            $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
            if ($svc) {
                if ($svc.Status -ne 'Stopped') {
                    Stop-Service -Name $svcName -Force -ErrorAction Stop
                }
                Set-PTWServiceStartType -Name $svcName -StartupType Disabled
            }
        } catch {
            $script:PTWErrorCount++
            Write-Warning "[WARN] Service disable failed for ${svcName}: $($_.Exception.Message)"
        }
    }

    # Per-user instances (cbdhsvc_xxxxx) cannot be reconfigured and are created from the cbdhsvc settings:
    # stopping the running ones is enough.
    Get-Service -Name 'cbdhsvc_*' -ErrorAction SilentlyContinue | Where-Object { $_.Status -ne 'Stopped' } | ForEach-Object {
        try { Stop-Service -Name $_.Name -Force -ErrorAction Stop } catch { Write-Warning "Could not stop $($_.Name): $($_.Exception.Message)" }
    }
}

function Disable-OptionalFeaturesSafe {
    param([string[]]$Names)
    foreach ($f in $Names) {
        try {
            $feat = Get-WindowsOptionalFeature -Online -FeatureName $f -ErrorAction Stop
            if ($feat -and $feat.State -ne 'Disabled') {
                Save-PTWPreviousState -StateName 'optional-features.json' -Key $f -Data @{ State = [string]$feat.State }
                # DISM sometimes refuses right after another servicing operation; a short wait is enough.
                foreach ($try in 1..3) {
                    try { Disable-WindowsOptionalFeature -Online -FeatureName $f -NoRestart -ErrorAction Stop | Out-Null; break }
                    catch { if ($try -eq 3) { throw }; Start-Sleep -Seconds 5 }
                }
            }
        } catch {
            Write-Warning "[WARN] Optional feature op failed for ${f}: $($_.Exception.Message)"
            $script:PTWErrorCount++
        }
    }
}

function Remove-WindowsCapabilitiesSafe {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param([string[]]$Patterns)
    foreach ($capPattern in $Patterns) {
        try {
            Get-WindowsCapability -Online -Name $capPattern -ErrorAction Stop |
                Where-Object { $_.State -ne 'NotPresent' } |
                ForEach-Object {
                    if ($PSCmdlet.ShouldProcess($_.Name, "Remove Windows capability")) {
                        Save-PTWPreviousState -StateName 'capabilities.json' -Key $_.Name -Data @{ State = 'Installed' }
                        Remove-WindowsCapability -Online -Name $_.Name -ErrorAction Stop | Out-Null
                    }
                }
        } catch {
            Write-Warning "[WARN] Capability remove failed for ${capPattern}: $($_.Exception.Message)"
            $script:PTWErrorCount++
        }
    }
}

# Get-MpPreference fails now and then while the Defender service is busy; one failed read must not lose the record.
function Get-PTWMpPreferenceRetry {
    $last = $null
    foreach ($try in 1..6) {
        try { return Get-MpPreference -ErrorAction Stop } catch { $last = $_; Start-Sleep -Seconds 2 }
    }
    throw $last
}

# Apply Defender preferences individually for compatibility with older builds.
# Apply records the value a preference had before it changed; Restore Default puts that value back and
# uses the caller's documented default only when nothing was recorded. Throws like Set-MpPreference.
function Set-PTWMpPreference {
    # -RestoreOnly: on Restore, only preferences with a record are set (for settings whose documented default is
    # whatever Apply wrote).
    param([Parameter(Mandatory)][hashtable]$Pref, [switch]$RestoreOnly)

    $names = @($Pref.Keys)
    $before = @{}
    if ($script:PTWActionKind -eq 'Apply') {
        try {
            $current = Get-PTWMpPreferenceRetry
            foreach ($n in $names) { $before[$n] = $current.$n }
        } catch {
            $before = @{}
            Write-Warning "The current Defender preferences could not be read, so Restore Default will use the Windows defaults: $($_.Exception.Message)"
        }
    }

    $resolved = $Pref
    $usedSaved = @()
    if ($script:PTWActionKind -eq 'Revert') {
        $saved = @{}
        foreach ($item in @(Get-PTWPreviousState -StateName 'defender-preferences.json')) { $saved[[string]$item.Key] = $item }
        $resolved = @{}
        foreach ($n in $names) {
            if ($saved.ContainsKey($n) -and $null -ne $saved[$n].Value) {
                $resolved[$n] = $saved[$n].Value
                $usedSaved += $n
            } elseif (-not $RestoreOnly) {
                $resolved[$n] = $Pref[$n]
            }
        }
        if ($resolved.Count -eq 0) { return }
    }

    if ($script:PTWActionKind -eq 'Revert') { foreach ($n in $resolved.Keys) { Write-Output "DEFDIAG revert $n resolved=$($resolved[$n]) saved=$($usedSaved -contains $n)" } }
    try {
        Set-MpPreference @resolved -ErrorAction Stop
        if ($script:PTWActionKind -eq 'Revert') { $chk = Get-PTWMpPreferenceRetry; foreach ($n in $resolved.Keys) { Write-Output "DEFDIAG revert-read $n now=$($chk.$n)" } }
    } catch {
        if ($usedSaved.Count -eq 0) { throw }
        Write-Warning "The saved Defender value could not be set ($($_.Exception.Message)); using the default."
        Set-MpPreference @Pref -ErrorAction Stop
    }

    if ($script:PTWActionKind -eq 'Apply' -and $before.Count -gt 0) {
        try {
            # Get-MpPreference can return the old value for a moment after Set-MpPreference, so read again before
            # deciding that a preference did not change.
            $pending = @($before.Keys | Where-Object { $null -ne $before[$_] -and $before[$_] -isnot [array] })
            foreach ($try in 1..5) {
                $after = Get-PTWMpPreferenceRetry
                $pending = @($pending | Where-Object { [string]$before[$_] -eq [string]$after.$_ })
                if ($pending.Count -eq 0) { break }
                Start-Sleep -Seconds 1
            }
            foreach ($n in $before.Keys) { Write-Output "DEFDIAG apply $n before=$($before[$n]) after=$($after.$n) pending=$($pending -contains $n)" }
            foreach ($n in $before.Keys) {
                $old = $before[$n]
                if ($null -eq $old -or $old -is [array] -or $pending -contains $n) { continue }
                Save-PTWPreviousState -StateName 'defender-preferences.json' -Key $n -Data @{ Value = $old }
            }
        } catch {
            Write-Warning "Could not record the previous Defender preferences: $($_.Exception.Message)"
        }
    }
    if ($usedSaved.Count -gt 0) { Remove-PTWStateItem -StateName 'defender-preferences.json' -Keys $usedSaved }
}

function Invoke-MpPrefSafe {
    param([Parameter(Mandatory)][hashtable]$Pref)
    try {
        Set-PTWMpPreference -Pref $Pref
    } catch {
        Write-PTWLog "Defender setting not applied (may be unsupported on this build): $($Pref.Keys -join ',') -> $($_.Exception.Message)" "WARNING"
        $script:PTWErrorCount++
    }
}

function Enable-ServiceSafe {
    param([string[]]$Names, [ValidateSet('Automatic','Manual')][string]$StartupType = 'Manual', [switch]$StartOptional)
    foreach ($name in $Names) {
        try {
            $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
            if ($svc) {
                Set-PTWServiceStartType -Name $name -StartupType $StartupType
                $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
                if ($svc.StartType -ne 'Disabled' -and $svc.Status -ne 'Running') {
                    try {
                        Start-Service -Name $name -ErrorAction Stop
                    } catch {
                        Write-PTWLog "Could not start service ${name}: $($_.Exception.Message)" "WARNING"
                        if (-not $StartOptional) { $script:PTWErrorCount++ }
                    }
                }
            }
        } catch {
            Write-PTWLog "Failed to enable service ${name}: $($_.Exception.Message)" "WARNING"
            $script:PTWErrorCount++
        }
    }
}

function Enable-OptionalFeaturesSafe {
    param([string[]]$Names)
    foreach ($f in $Names) {
        try {
            $feat = Get-WindowsOptionalFeature -Online -FeatureName $f -ErrorAction Stop
            if ($feat -and $feat.State -ne 'Enabled') {
                Save-PTWPreviousState -StateName 'optional-features.json' -Key $f -Data @{ State = [string]$feat.State }
                Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart -ErrorAction Stop | Out-Null
            }
        } catch {
            Write-PTWLog "Optional feature op failed for ${f}: $($_.Exception.Message)" "WARNING"
            $script:PTWErrorCount++
        }
    }
}

function Add-WindowsCapabilitiesSafe {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param([string[]]$Patterns)

    # Only capabilities that Apply removed are added back; a capability that was never installed is not.
    $removedByApply = @(Get-PTWPreviousState -StateName 'capabilities.json' | ForEach-Object { [string]$_.Key })
    foreach ($capPattern in $Patterns) {
        try {
            Get-WindowsCapability -Online -Name $capPattern -ErrorAction Stop |
                Where-Object { $_.State -eq 'NotPresent' -and ($removedByApply.Count -eq 0 -or $removedByApply -contains $_.Name) } |
                ForEach-Object {
                    if ($PSCmdlet.ShouldProcess($_.Name, "Add Windows capability")) {
                        Add-WindowsCapability -Online -Name $_.Name -ErrorAction Stop | Out-Null
                        Remove-PTWStateItem -StateName 'capabilities.json' -Keys @($_.Name)
                    }
                }
        } catch {
            Write-PTWLog "Capability op failed for pattern ${capPattern}: $($_.Exception.Message)" "WARNING"
            $script:PTWErrorCount++
        }
    }
}
#endregion

#region Transaction Support
function Start-PTWTransaction {
    $script:PTWTransactionEntries = @()
    Write-Verbose "PTW Transaction started"
    Write-PTWDetail "TRANSACTION started"
}

function Save-RegState {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )
    $entry = @{ Path = $Path; Name = $Name; Existed = $false; PreviousValue = $null; PreviousType = $null; KeyExisted = $false }
    try {
        $entry.KeyExisted = [bool](Test-Path -LiteralPath $Path)
        if ($entry.KeyExisted) {
            $prop = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
            if ($null -ne $prop -and $null -ne $prop.$Name) {
                $entry.Existed = $true
                $entry.PreviousValue = $prop.$Name
                $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
                if ($item) {
                    $entry.PreviousType = $item.GetValueKind($Name).ToString()
                }
            }
        }
    } catch {
        Write-Verbose "Save-RegState: Could not read ${Path}\${Name}: $($_.Exception.Message)"
    }
    $script:PTWTransactionEntries += $entry
}

function Set-RegValueSafeTx {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('DWord','QWord','String','ExpandString','MultiString','Binary')][string]$Type,
        [Parameter(Mandatory)]$Value
    )
    Save-RegState -Path $Path -Name $Name
    Set-RegValueSafe -Path $Path -Name $Name -Type $Type -Value $Value
}

function Undo-PTWTransaction {
    if (-not $script:PTWTransactionEntries) {
        Write-Verbose "No transaction entries to undo"
        return
    }
    Write-Output "[!] Rolling back registry changes..."
    $reversed = @($script:PTWTransactionEntries)
    [Array]::Reverse($reversed)
    foreach ($entry in $reversed) {
        try {
            if ($entry.Existed -and $entry.PreviousType) {
                Set-RegValueSafe -Path $entry.Path -Name $entry.Name -Type $entry.PreviousType -Value $entry.PreviousValue
                Write-Verbose "Restored: $($entry.Path)\$($entry.Name)"
            } else {
                # Remove values whose original registry type is unknown.
                Remove-RegValueSafe -Path $entry.Path -Name $entry.Name
                Write-Verbose "Removed value: $($entry.Path)\$($entry.Name)"
            }
            # Remove empty keys created by the transaction.
            if (-not $entry.KeyExisted) {
                $key = Get-Item -LiteralPath $entry.Path -ErrorAction SilentlyContinue
                if ($key -and $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) {
                    Remove-RegKeySafe -Path $entry.Path
                    Write-Verbose "Removed empty key created by transaction: $($entry.Path)"
                }
            }
        } catch {
            Write-Warning "Rollback failed for $($entry.Path)\$($entry.Name): $($_.Exception.Message)"
        }
    }
    Write-Output "[+] Rollback completed ($($reversed.Count) entries)"
    Write-PTWDetail "TRANSACTION rollback completed ($($reversed.Count) entries)"
}

function Stop-PTWTransaction {
    $script:PTWTransactionEntries = $null
    Write-Verbose "PTW Transaction stopped"
    Write-PTWDetail "TRANSACTION stopped"
}
#endregion

#region Persistent pre-Apply state
# Snapshots live in the protected state directory so Restore Default can put back the values that
# existed before Apply instead of guessing a Windows default.
function Test-PTWState {
    param([Parameter(Mandatory)][string]$Name)
    return [bool](Test-Path -LiteralPath (Get-PTWStatePath -Name $Name))
}

function Read-PTWState {
    param([Parameter(Mandatory)][string]$Name)

    $path = Get-PTWStatePath -Name $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "Protected state '$Name' is unreadable; refusing to guess its contents: $($_.Exception.Message)"
    }
}

function Write-PTWState {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Data
    )

    $path = Get-PTWStatePath -Name $Name
    $tempPath = "$path.tmp"
    $Data | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $tempPath -Encoding UTF8 -Force -ErrorAction Stop
    Move-Item -LiteralPath $tempPath -Destination $path -Force -ErrorAction Stop
}

function Remove-PTWState {
    param([Parameter(Mandatory)][string]$Name)
    Remove-Item -LiteralPath (Get-PTWStatePath -Name $Name) -Force -ErrorAction SilentlyContinue
}

# Record registry values before the first Apply. An existing record is kept, so applying twice
# cannot replace the original values with already-tweaked ones. Throws when the record cannot be
# written; callers must then stop before changing anything.
function Save-PTWRegistrySnapshot {
    param(
        [Parameter(Mandatory)][string]$StateName,
        [Parameter(Mandatory)][object[]]$Values
    )

    if ($null -ne (Read-PTWState -Name $StateName)) {
        Write-PTWDetail "SNAPSHOT ${StateName}: keeping the existing pre-Apply record"
        return
    }

    $entries = @(foreach ($item in $Values) {
        $path = ConvertTo-PSDrivePath ([string]$item.Path)
        $entry = [ordered]@{
            Path       = $path
            Name       = [string]$item.Name
            KeyExisted = $false
            Existed    = $false
            Kind       = $null
            Value      = $null
        }
        $key = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if ($key) {
            $entry.KeyExisted = $true
            if (@($key.GetValueNames()) -contains $entry.Name) {
                $kind = $key.GetValueKind($entry.Name).ToString()
                $raw = $key.GetValue($entry.Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $entry.Existed = $true
                $entry.Kind = $kind
                $entry.Value = if ($kind -eq 'Binary') { [Convert]::ToBase64String([byte[]]$raw) } else { $raw }
            }
        }
        [pscustomobject]$entry
    })

    # Values may carry the type and data the tweak is about to write (TargetKind, TargetValue). When every one
    # of them is already there (applied by an older version), the snapshot would only hold the tweaked
    # state, so none is kept and Restore Default uses its documented default.
    $withTarget = @($Values | Where-Object { $_.TargetKind })
    if ($withTarget.Count -eq @($Values).Count -and $withTarget.Count -gt 0) {
        $allEqual = $true
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if (-not (Test-PTWRecordEqualsTarget -Record $entries[$i] -Kind ([string]$Values[$i].TargetKind) -Value $Values[$i].TargetValue)) { $allEqual = $false; break }
        }
        if ($allEqual) {
            Write-PTWDetail "SNAPSHOT ${StateName}: the values already match the tweak; nothing recorded"
            return
        }
    }

    Write-PTWState -Name $StateName -Data ([ordered]@{
        SchemaVersion = 1
        CreatedUtc    = [DateTime]::UtcNow.ToString('o')
        Values        = $entries
    })
    Write-PTWDetail "SNAPSHOT ${StateName}: recorded $($entries.Count) value(s)"
}

# Put back every recorded value; values that did not exist before Apply are deleted, and keys that
# Apply created are removed again when they are left empty. The record is deleted only when every
# value was restored, so a failed restore can be retried.
function Restore-PTWRegistrySnapshot {
    param([Parameter(Mandatory)][string]$StateName)

    $state = Read-PTWState -Name $StateName
    if ($null -eq $state) { return }

    $errorsBefore = $script:PTWErrorCount
    foreach ($entry in @($state.Values)) {
        Restore-PTWRegistryEntry -Entry $entry
    }

    if ($script:PTWErrorCount -eq $errorsBefore) {
        Remove-PTWState -Name $StateName
        foreach ($entry in @($state.Values)) {
            Remove-PTWJournalEntry -Key (Get-PTWJournalKey -Path ([string]$entry.Path) -Name ([string]$entry.Name))
        }
    } else {
        Write-Warning "Some values from '$StateName' could not be restored; the saved record was kept so Restore Default can be retried."
    }
}

# Record the category of every connected network before 'Set all networks to Public'. Networks
# already in the record keep their original category when Apply runs again.
function Save-PTWNetworkCategorySnapshot {
    param([Parameter(Mandatory)][object[]]$Profiles)

    $stateName = 'network-categories.json'
    $state = Read-PTWState -Name $stateName
    $saved = New-Object System.Collections.Generic.List[object]
    if ($null -ne $state) {
        foreach ($existing in @($state.Profiles)) { $saved.Add($existing) }
    }
    foreach ($networkProfile in $Profiles) {
        # A network that is already Public is not recorded: it would only bring Public back.
        if ([string]$networkProfile.NetworkCategory -eq 'Public') { continue }
        $known = @($saved | Where-Object {
            $_.Name -eq [string]$networkProfile.Name -and $_.InterfaceAlias -eq [string]$networkProfile.InterfaceAlias
        })
        if ($known.Count -gt 0) { continue }
        $saved.Add([pscustomobject]@{
            Name           = [string]$networkProfile.Name
            InterfaceAlias = [string]$networkProfile.InterfaceAlias
            Category       = [string]$networkProfile.NetworkCategory
        })
    }
    Write-PTWState -Name $stateName -Data ([ordered]@{
        SchemaVersion = 1
        UpdatedUtc    = [DateTime]::UtcNow.ToString('o')
        Profiles      = $saved.ToArray()
    })
}

# Put back the categories saved by 'Set all networks to Public'. Networks without a saved category
# keep their current one (Windows treats unknown networks as Public). Entries for networks that are
# not connected right now stay in the record for a later Restore Default.
function Restore-PTWNetworkCategorySnapshot {
    $stateName = 'network-categories.json'
    $state = Read-PTWState -Name $stateName
    if ($null -eq $state) {
        Write-Output "[i] No network categories were saved by this app (the tweak was applied by an older version or never applied)."
        Write-Output "[i] Network categories were left unchanged. Windows treats new networks as Public; mark trusted networks as Private in Settings > Network & internet."
        return
    }

    $profiles = @(Get-NetConnectionProfile -ErrorAction Stop)
    $remaining = New-Object System.Collections.Generic.List[object]
    $failed = 0
    foreach ($saved in @($state.Profiles)) {
        $current = @($profiles | Where-Object {
            [string]$_.Name -eq $saved.Name -and [string]$_.InterfaceAlias -eq $saved.InterfaceAlias
        }) | Select-Object -First 1
        if (-not $current) {
            $remaining.Add($saved)
            Write-Output "  [i] $($saved.Name) ($($saved.InterfaceAlias)) is not connected; its saved category ($($saved.Category)) is kept for a later Restore Default."
            continue
        }
        if ($saved.Category -notin @('Public', 'Private')) {
            Write-Output "  [i] $($saved.Name): category '$($saved.Category)' is assigned by Windows; left as $($current.NetworkCategory)."
            continue
        }
        if ([string]$current.NetworkCategory -eq $saved.Category) {
            Write-Output "  [=] $($saved.Name) is already $($saved.Category)"
            continue
        }
        try {
            Set-NetConnectionProfile -InterfaceIndex $current.InterfaceIndex -NetworkCategory $saved.Category -ErrorAction Stop
            Write-Output "  [+] $($saved.Name) -> $($saved.Category)"
        } catch {
            $failed++
            $remaining.Add($saved)
            Write-Warning "Could not set $($saved.Name) to $($saved.Category): $($_.Exception.Message)"
        }
    }

    foreach ($networkProfile in $profiles) {
        $wasSaved = @($state.Profiles | Where-Object {
            $_.Name -eq [string]$networkProfile.Name -and $_.InterfaceAlias -eq [string]$networkProfile.InterfaceAlias
        })
        if ($wasSaved.Count -eq 0) {
            Write-Output "  [i] $($networkProfile.Name): no saved category; left as $($networkProfile.NetworkCategory)."
        }
    }

    if ($failed -gt 0) { $script:PTWErrorCount++ }
    if ($remaining.Count -gt 0) {
        Write-PTWState -Name $stateName -Data ([ordered]@{
            SchemaVersion = 1
            UpdatedUtc    = [DateTime]::UtcNow.ToString('o')
            Profiles      = $remaining.ToArray()
        })
    } else {
        Remove-PTWState -Name $stateName
    }
}
#endregion

#region Registry journal
# Apply records the value each helper replaces (existence, type, data); Restore Default writes it back.
# Without a record, or without PTW_ACTION_KIND, the helpers write or remove the documented default.
$script:PTWActionKind = switch ([string]$env:PTW_ACTION_KIND) { 'apply' { 'Apply' } 'revert' { 'Revert' } default { $null } }
$script:PTWJournalName = 'registry-journal.json'
# Apply id of the running toggle; a record lists its users so a shared value outlives the first Restore.
$script:PTWPairId = [string]$env:PTW_ACTION_PAIR
# Toggles that promise a concrete result (Customize) restore their value even while another tweak shares it.
$script:PTWLiteralRestore = $false
$script:PTWJournalAdded = @{}
$script:PTWJournalClearedFirst = @{}
$script:PTWKeptReported = @{}
$script:PTWJournalSuspended = $false
$script:PTWJournalSeen = @{}
$script:PTWJournalRestored = @{}
$script:PTWJournalCache = $null
$script:PTWJournalCacheLoaded = $false

# The app may run several scripts at once, so every read-modify-write of a state file is serialised.
function Invoke-PTWStateLock {
    param([Parameter(Mandatory)][scriptblock]$Script)

    $mutex = New-Object System.Threading.Mutex($false, 'Local\PleaseTweakWindows-state')
    $held = $false
    try {
        try { $held = $mutex.WaitOne(30000) } catch [System.Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'Timed out waiting for the PleaseTweakWindows state lock.' }
        & $Script
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Get-PTWJournalKey {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    $normalized = [regex]::Replace((ConvertTo-PSDrivePath $Path), '\\+', '\').TrimEnd('\')
    return ("$normalized|$Name").ToLowerInvariant()
}

# Read one value as the journal stores it: key existence, value existence, registry type and data.
function Get-PTWRegistryValueRecord {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)

    $entry = [ordered]@{
        Path       = $Path
        Name       = $Name
        KeyExisted = $false
        Existed    = $false
        Kind       = $null
        Value      = $null
    }
    $valueName = if ($Name -eq '(Default)') { '' } else { $Name }
    $key = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($key) {
        $entry.KeyExisted = $true
        if (@($key.GetValueNames()) -contains $valueName) {
            $kind = $key.GetValueKind($valueName).ToString()
            $raw = $key.GetValue($valueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $entry.Existed = $true
            $entry.Kind = $kind
            $entry.Value = if ($kind -eq 'Binary') { [Convert]::ToBase64String([byte[]]$raw) } else { $raw }
        }
    }
    return [pscustomobject]$entry
}

function Read-PTWJournalEntry {
    $state = Read-PTWState -Name $script:PTWJournalName
    if ($null -eq $state) { return @() }
    return @($state.Entries)
}

# True when the value already has the type and data about to be written.
function Test-PTWRecordEqualsTarget {
    param($Record, [string]$Kind, $Value)
    if (-not $Record.Existed -or [string]$Record.Kind -ne $Kind) { return $false }
    try {
        switch ($Kind) {
            'DWord' { return (([int64]$Record.Value -band 0xFFFFFFFFL) -eq ([int64]$Value -band 0xFFFFFFFFL)) }
            'QWord' { return ([uint64]([BitConverter]::ToUInt64([BitConverter]::GetBytes([int64]$Record.Value), 0)) -eq [uint64]([BitConverter]::ToUInt64([BitConverter]::GetBytes([int64]$Value), 0))) }
            'MultiString' { return ((@($Record.Value) -join "`0") -ceq (@($Value) -join "`0")) }
            'Binary' { return ([string]$Record.Value -ceq [Convert]::ToBase64String([byte[]]$Value)) }
            default { return ([string]$Record.Value -ceq [string]$Value) }
        }
    } catch {
        return $false
    }
}

# Apply side: record the value about to be replaced (-NewKind/-NewValue, or -Removal). An existing record
# is kept, and nothing is recorded when the write changes nothing, so Restore uses the documented default.
# Throws when the record cannot be saved, so the caller leaves the value alone.
function Add-PTWJournalEntry {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [string]$NewKind,
        $NewValue,
        [switch]$Removal
    )

    if ($script:PTWActionKind -ne 'Apply' -or $script:PTWJournalSuspended) { return }
    $psPath = ConvertTo-PSDrivePath $Path
    $key = Get-PTWJournalKey -Path $psPath -Name $Name
    if ($script:PTWJournalSeen.ContainsKey($key)) {
        # Clear-then-set (the Windows Update modes): a value the old version wrote is not a "previous" one.
        if ($NewKind -and $script:PTWJournalClearedFirst.ContainsKey($key)) {
            $script:PTWJournalClearedFirst.Remove($key)
            $mine = @(Read-PTWJournalEntry | Where-Object { $_.Key -eq $key })
            if ($mine.Count -gt 0 -and @($mine[0].Users | Where-Object { $_ -and $_ -ne $script:PTWPairId }).Count -eq 0 -and
                (Test-PTWRecordEqualsTarget -Record $mine[0] -Kind $NewKind -Value $NewValue)) {
                Remove-PTWJournalEntry -Key $key
            }
        }
        return
    }

    $skip = @{ Unchanged = $false }
    $kind = $NewKind
    $data = $NewValue
    $isRemoval = [bool]$Removal
    $pairId = $script:PTWPairId
    Invoke-PTWStateLock {
        $entries = @(Read-PTWJournalEntry)
        $known = @($entries | Where-Object { $_.Key -eq $key })
        if ($known.Count -gt 0) {
            $users = @($known[0].Users | Where-Object { $_ })
            if ($pairId -and $users -notcontains $pairId) {
                $script:PTWJournalAdded[$key] = $true
                $known[0] | Add-Member -NotePropertyName Users -NotePropertyValue @($users + $pairId) -Force
                Write-PTWState -Name $script:PTWJournalName -Data ([ordered]@{ SchemaVersion = 1; Entries = $entries })
            }
        } else {
            $record = Get-PTWRegistryValueRecord -Path $psPath -Name $Name
            if (($isRemoval -and -not $record.Existed) -or
                ($kind -and (Test-PTWRecordEqualsTarget -Record $record -Kind $kind -Value $data))) {
                $skip.Unchanged = $true
                return
            }
            $entries += [pscustomobject][ordered]@{
                Key         = $key
                Path        = $record.Path
                Name        = $record.Name
                KeyExisted  = $record.KeyExisted
                Existed     = $record.Existed
                Kind        = $record.Kind
                Value       = $record.Value
                RecordedUtc = [DateTime]::UtcNow.ToString('o')
                Users       = @(if ($pairId) { $pairId })
            }
            Write-PTWState -Name $script:PTWJournalName -Data ([ordered]@{ SchemaVersion = 1; Entries = $entries })
            $script:PTWJournalAdded[$key] = $true
            Write-PTWDetail "JOURNAL recorded previous value of $psPath\$Name (existed: $($record.Existed))"
        }
    }
    if (-not $skip.Unchanged) {
        $script:PTWJournalSeen[$key] = $true
        if ($isRemoval -and $script:PTWJournalAdded.ContainsKey($key)) { $script:PTWJournalClearedFirst[$key] = $true }
    }
}

# Put one recorded value back. Values that did not exist are removed, and a key that Apply created is
# removed again when it is left empty.
function Restore-PTWRegistryEntry {
    param([Parameter(Mandatory)]$Entry)

    $path = [string]$Entry.Path
    $name = [string]$Entry.Name
    $previous = $script:PTWJournalSuspended
    $script:PTWJournalSuspended = $true
    try {
        if ($Entry.Existed) {
            $kind = [string]$Entry.Kind
            if ($kind -notin @('DWord', 'QWord', 'String', 'ExpandString', 'MultiString', 'Binary')) {
                Write-Warning "Cannot restore ${path}\${name}: unsupported registry type '$kind'."
                $script:PTWErrorCount++
                return
            }
            $value = switch ($kind) {
                'Binary'      { [Convert]::FromBase64String([string]$Entry.Value) }
                'MultiString' { [string[]]@($Entry.Value) }
                default       { $Entry.Value }
            }
            Set-RegValueSafe -Path $path -Name $name -Type $kind -Value $value
        } else {
            Remove-RegValueSafe -Path $path -Name $name
            if (-not $Entry.KeyExisted) {
                $key = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
                if ($key -and $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) {
                    Remove-RegKeySafe -Path $path
                }
            }
        }
    } finally {
        $script:PTWJournalSuspended = $previous
    }
}

function Remove-PTWJournalEntry {
    param([Parameter(Mandatory)][string]$Key)

    $target = $Key
    try {
        Invoke-PTWStateLock {
            $entries = @(Read-PTWJournalEntry)
            $kept = @($entries | Where-Object { $_.Key -ne $target })
            if ($kept.Count -eq $entries.Count) { return }
            if ($kept.Count -eq 0) {
                Remove-PTWState -Name $script:PTWJournalName
            } else {
                Write-PTWState -Name $script:PTWJournalName -Data ([ordered]@{ SchemaVersion = 1; Entries = $kept })
            }
        }
    } catch {
        Write-Warning "Could not update the saved registry values: $($_.Exception.Message)"
    }
    $script:PTWJournalCacheLoaded = $false
}

# A write failed after this run recorded (or joined) the value: leave the record, or Restore would write the
# original back to the same key, fail again and report an error for something that never changed.
function Undo-PTWJournalEntry {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)

    if ($script:PTWActionKind -ne 'Apply') { return }
    $psPath = ConvertTo-PSDrivePath $Path
    $key = Get-PTWJournalKey -Path $psPath -Name $Name
    if (-not $script:PTWJournalSeen.ContainsKey($key) -and -not $script:PTWJournalAdded.ContainsKey($key)) { return }
    $pairId = $script:PTWPairId
    $added = $script:PTWJournalAdded.ContainsKey($key)
    try {
        Invoke-PTWStateLock {
            $entries = @(Read-PTWJournalEntry)
            $hit = @($entries | Where-Object { $_.Key -eq $key })
            if ($hit.Count -eq 0) { return }
            $live = Get-PTWRegistryValueRecord -Path $psPath -Name $Name
            $unchanged = ($live.Existed -eq $hit[0].Existed -and [string]$live.Kind -eq [string]$hit[0].Kind -and [string]$live.Value -eq [string]$hit[0].Value)
            if (-not $unchanged -and -not $added) { return }
            $others = @($hit[0].Users | Where-Object { $_ -and $_ -ne $pairId })
            if ($others.Count -gt 0 -or -not $unchanged) {
                $hit[0] | Add-Member -NotePropertyName Users -NotePropertyValue $others -Force
                Write-PTWState -Name $script:PTWJournalName -Data ([ordered]@{ SchemaVersion = 1; Entries = $entries })
                return
            }
            $kept = @($entries | Where-Object { $_.Key -ne $key })
            if ($kept.Count -eq 0) { Remove-PTWState -Name $script:PTWJournalName }
            else { Write-PTWState -Name $script:PTWJournalName -Data ([ordered]@{ SchemaVersion = 1; Entries = $kept }) }
        }
    } catch {
        Write-Warning "Could not update the saved registry values: $($_.Exception.Message)"
    }
    $script:PTWJournalSeen.Remove($key)
    $script:PTWJournalAdded.Remove($key)
    $script:PTWJournalCacheLoaded = $false
}

# The toggles other than this one that still need the value, when it is recorded.
function Get-PTWValueOtherUser {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    if (-not $script:PTWPairId) { return @() }
    $key = Get-PTWJournalKey -Path $Path -Name $Name
    try { $entry = @(Read-PTWJournalEntry | Where-Object { $_.Key -eq $key }) | Select-Object -First 1 } catch { return @() }
    if (-not $entry) { return @() }
    return @($entry.Users | Where-Object { $_ -and $_ -ne $script:PTWPairId })
}

# Runs a bulk reset (a .reg of defaults) without losing values another applied tweak still needs.
function Invoke-PTWKeepingSharedValue {
    param([Parameter(Mandatory)][scriptblock]$Script)

    $held = @()
    if ($script:PTWPairId -and $script:PTWActionKind) {
        try {
            foreach ($entry in @(Read-PTWJournalEntry)) {
                $others = @($entry.Users | Where-Object { $_ -and $_ -ne $script:PTWPairId })
                if ($others.Count -eq 0) { continue }
                $held += [pscustomobject]@{ Live = (Get-PTWRegistryValueRecord -Path ([string]$entry.Path) -Name ([string]$entry.Name)); Others = $others }
            }
        } catch {
            Write-Warning "Could not read the saved registry values: $($_.Exception.Message)"
        }
    }
    $result = & $Script
    foreach ($h in $held) {
        $now = Get-PTWRegistryValueRecord -Path $h.Live.Path -Name $h.Live.Name
        if ($now.Existed -eq $h.Live.Existed -and [string]$now.Kind -eq [string]$h.Live.Kind -and [string]$now.Value -eq [string]$h.Live.Value) { continue }
        $null = Restore-PTWRegistryEntry -Entry $h.Live
        $keptKey = Get-PTWJournalKey -Path $h.Live.Path -Name $h.Live.Name
        if (-not $script:PTWKeptReported.ContainsKey($keptKey)) {
            $script:PTWKeptReported[$keptKey] = $true
            Write-Host "[i] Kept $($h.Live.Path)\$($h.Live.Name): still needed by $($h.Others -join ', ')."
        }
    }
    return $result
}

function Remove-PTWJournalUser {
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$User)

    $target = $Key
    $who = $User
    try {
        Invoke-PTWStateLock {
            $entries = @(Read-PTWJournalEntry)
            $hit = @($entries | Where-Object { $_.Key -eq $target })
            if ($hit.Count -eq 0) { return }
            $hit[0] | Add-Member -NotePropertyName Users -NotePropertyValue @(@($hit[0].Users | Where-Object { $_ -and $_ -ne $who })) -Force
            Write-PTWState -Name $script:PTWJournalName -Data ([ordered]@{ SchemaVersion = 1; Entries = $entries })
        }
    } catch {
        Write-Warning "Could not update the saved registry values: $($_.Exception.Message)"
    }
    $script:PTWJournalCacheLoaded = $false
}

# Restore side: returns $true when the key had a record, which was put back instead of the caller's value.
# A record is consumed only after it was restored, so a failed restore can be retried.
function Invoke-PTWJournalRestore {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)

    if ($script:PTWActionKind -ne 'Revert' -or $script:PTWJournalSuspended) { return $false }
    $key = Get-PTWJournalKey -Path $Path -Name $Name
    if ($script:PTWJournalRestored.ContainsKey($key)) { return $true }

    if (-not $script:PTWJournalCacheLoaded) {
        try {
            $script:PTWJournalCache = @(Read-PTWJournalEntry)
        } catch {
            Write-Warning "The saved registry values are unreadable ($($_.Exception.Message)); using Windows defaults."
            $script:PTWJournalCache = @()
        }
        $script:PTWJournalCacheLoaded = $true
    }
    $entry = @($script:PTWJournalCache | Where-Object { $_.Key -eq $key }) | Select-Object -First 1
    if (-not $entry) { return $false }

    # Another applied toggle writes this value too: keep the record until the last one is restored.
    $users = @($entry.Users | Where-Object { $_ })
    if ($script:PTWPairId -and $users.Count -gt 0) {
        # This toggle never wrote the value: the caller writes the documented default and the record stays.
        if ($users -notcontains $script:PTWPairId) { return $false }
        $others = @($users | Where-Object { $_ -ne $script:PTWPairId })
        if ($others.Count -gt 0) {
            if (-not $script:PTWLiteralRestore) {
                Remove-PTWJournalUser -Key $key -User $script:PTWPairId
                $script:PTWJournalRestored[$key] = $true
                if (-not $script:PTWKeptReported.ContainsKey($key)) {
                    $script:PTWKeptReported[$key] = $true
                    Write-Host "[i] Kept ${Path}\${Name}: still needed by $($others -join ', ')."
                }
                return $true
            }
            Restore-PTWRegistryEntry -Entry $entry
            Remove-PTWJournalUser -Key $key -User $script:PTWPairId
            $script:PTWJournalRestored[$key] = $true
            return $true
        }
    }

    $errorsBefore = $script:PTWErrorCount
    Restore-PTWRegistryEntry -Entry $entry
    $script:PTWJournalRestored[$key] = $true
    if ($script:PTWErrorCount -eq $errorsBefore) {
        Write-PTWDetail "JOURNAL restored previous value of $Path\$Name"
        Remove-PTWJournalEntry -Key $key
    }
    return $true
}

# Removing a whole key also removes values that existed before Apply: write the recorded ones back.
function Restore-PTWJournalUnderKey {
    param([Parameter(Mandatory)][string]$Path)

    if ($script:PTWActionKind -ne 'Revert' -or $script:PTWJournalSuspended) { return }
    $root = [regex]::Replace((ConvertTo-PSDrivePath $Path), '\\+', '\').TrimEnd('\').ToLowerInvariant()
    try { $entries = @(Read-PTWJournalEntry) } catch { return }
    # The key itself ("path|name") and everything below it ("path\sub|name").
    $under = @($entries | Where-Object {
            $k = [string]$_.Key
            $k.StartsWith("$root|") -or $k.StartsWith("$root\")
        })
    foreach ($entry in $under) {
        $key = [string]$entry.Key
        if ($script:PTWJournalRestored.ContainsKey($key)) { continue }
        $users = @($entry.Users | Where-Object { $_ })
        if ($script:PTWPairId -and $users.Count -gt 0 -and $users -notcontains $script:PTWPairId) { continue }
        $shared = $script:PTWPairId -and @($users | Where-Object { $_ -ne $script:PTWPairId }).Count -gt 0
        if (-not $entry.Existed) {
            # The value did not exist before Apply, and the key removal took it away.
            if ($shared) { Remove-PTWJournalUser -Key $key -User $script:PTWPairId } else { Remove-PTWJournalEntry -Key $key }
            continue
        }
        $errorsBefore = $script:PTWErrorCount
        Restore-PTWRegistryEntry -Entry $entry
        $script:PTWJournalRestored[$key] = $true
        if ($script:PTWErrorCount -eq $errorsBefore) {
            if ($shared) { Remove-PTWJournalUser -Key $key -User $script:PTWPairId } else { Remove-PTWJournalEntry -Key $key }
        }
    }
}

# For values that are changed outside the helpers (cmdlets such as Set-SmbServerConfiguration): record
# the value as it is before the cmdlet runs. No effect on Restore.
function Register-PTWRegistryValue {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$Targets)
    foreach ($name in $Targets.Keys) { Add-PTWJournalEntry -Path $Path -Name $name -NewKind DWord -NewValue $Targets[$name] }
}
#endregion

#region Registry files (.reg)
# Values a .reg file writes, as the journal records them. Key deletions ([-HKEY...]) are not listed.
function Get-PTWRegFileValue {
    param([Parameter(Mandatory)][string]$RegFile)

    $bytes = [IO.File]::ReadAllBytes($RegFile)
    $text = if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        [Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
    } else {
        [Text.Encoding]::UTF8.GetString($bytes)
    }
    $lines = New-Object System.Collections.Generic.List[string]
    $pending = $null
    foreach ($raw in ($text -split "`r?`n")) {
        $line = if ($null -ne $pending) { $pending + $raw.Trim() } else { $raw.Trim() }
        if ($line.EndsWith('\') -and $line -match '=hex') { $pending = $line.Substring(0, $line.Length - 1); continue }
        $pending = $null
        $lines.Add($line)
    }

    $drives = @{ HKEY_LOCAL_MACHINE = 'HKLM:'; HKEY_CURRENT_USER = 'HKCU:'; HKEY_CLASSES_ROOT = 'HKCR:' }
    $path = $null
    foreach ($line in $lines) {
        if ($line -match '^\[(-?)(HKEY_[A-Z_]+)\\?(.*)\]$') {
            $path = $null
            if ($Matches[1] -ne '-' -and $drives.ContainsKey($Matches[2])) { $path = "$($drives[$Matches[2]])\$($Matches[3])".TrimEnd('\') }
            continue
        }
        if (-not $path) { continue }
        if ($line -notmatch '^(@|"((?:[^"\\]|\\.)*)")=(.*)$') { continue }
        $name = if ($Matches[1] -eq '@') { '(Default)' } else { [regex]::Replace($Matches[2], '\\(.)', '$1') }
        $data = $Matches[3]
        $entry = [ordered]@{ Path = $path; Name = $name; Kind = $null; Value = $null; Removal = $false }
        if ($data -eq '-') {
            $entry.Removal = $true
        } elseif ($data -match '^dword:([0-9a-fA-F]{1,8})$') {
            $entry.Kind = 'DWord'
            $entry.Value = [BitConverter]::ToInt32([BitConverter]::GetBytes([Convert]::ToUInt32($Matches[1], 16)), 0)
        } elseif ($data -match '^"((?:[^"\\]|\\.)*)"$') {
            $entry.Kind = 'String'
            $entry.Value = [regex]::Replace($Matches[1], '\\(.)', '$1')
        } elseif ($data -match '^hex(?:\(([0-9a-fA-F]+)\))?:(.*)$') {
            $type = if ($Matches[1]) { $Matches[1].ToLowerInvariant() } else { '3' }
            $hex = @($Matches[2] -split ',' | Where-Object { $_.Trim() } | ForEach-Object { [Convert]::ToByte($_.Trim(), 16) })
            switch ($type) {
                '3' { $entry.Kind = 'Binary'; $entry.Value = [byte[]]$hex }
                '2' { $entry.Kind = 'ExpandString'; $entry.Value = [Text.Encoding]::Unicode.GetString([byte[]]$hex).TrimEnd([char]0) }
                '7' { $entry.Kind = 'MultiString'; $entry.Value = [string[]]@([Text.Encoding]::Unicode.GetString([byte[]]$hex).TrimEnd([char]0) -split "`0" | Where-Object { $_ }) }
                'b' { $entry.Kind = 'QWord'; $entry.Value = if ($hex.Count -eq 8) { [BitConverter]::ToInt64([byte[]]$hex, 0) } else { $null } }
                default { $entry.Kind = $null }
            }
        }
        [pscustomobject]$entry
    }
}

# Apply side of a .reg import: record what each value holds before the file overwrites it.
function Register-PTWRegFileValue {
    param([Parameter(Mandatory)][string]$RegFile)

    if ($script:PTWActionKind -ne 'Apply') { return }
    foreach ($v in @(Get-PTWRegFileValue -RegFile $RegFile)) {
        if ($v.Removal) {
            Add-PTWJournalEntry -Path $v.Path -Name $v.Name -Removal
        } elseif ($v.Kind -and $null -ne $v.Value) {
            Add-PTWJournalEntry -Path $v.Path -Name $v.Name -NewKind $v.Kind -NewValue $v.Value
        } else {
            Add-PTWJournalEntry -Path $v.Path -Name $v.Name
        }
    }
}

# Restore side: after the documented defaults were imported, put back the values that were recorded for
# the file Apply imported.
function Restore-PTWRegFileValue {
    param([Parameter(Mandatory)][string]$RegFile)

    if ($script:PTWActionKind -ne 'Revert') { return }
    foreach ($v in @(Get-PTWRegFileValue -RegFile $RegFile)) {
        [void](Invoke-PTWJournalRestore -Path $v.Path -Name $v.Name)
    }
}
#endregion

#region Previous state of settings outside the registry
# Items keyed by name (a feature, a task, an adapter binding ...) recorded before the first Apply. An
# existing key is never overwritten, so a second Apply cannot replace the original with its own result.
function Get-PTWStateItem {
    param([Parameter(Mandatory)][string]$StateName)
    $state = Read-PTWState -Name $StateName
    if ($null -eq $state) { return @() }
    return @($state.Items)
}

function Add-PTWStateItem {
    param([Parameter(Mandatory)][string]$StateName, [Parameter(Mandatory)][object[]]$Items)

    $name = $StateName
    $new = $Items
    Invoke-PTWStateLock {
        $existing = @(Get-PTWStateItem -StateName $name)
        $known = @($existing | ForEach-Object { [string]$_.Key })
        $added = @($new | Where-Object { $known -notcontains [string]$_.Key })
        if ($added.Count -gt 0) {
            Write-PTWState -Name $name -Data ([ordered]@{
                SchemaVersion = 1
                UpdatedUtc    = [DateTime]::UtcNow.ToString('o')
                Items         = @($existing + $added)
            })
        }
    }
}

function Remove-PTWStateItem {
    param([Parameter(Mandatory)][string]$StateName, [Parameter(Mandatory)][string[]]$Keys)

    $name = $StateName
    $drop = $Keys
    try {
        Invoke-PTWStateLock {
            $existing = @(Get-PTWStateItem -StateName $name)
            $kept = @($existing | Where-Object { $drop -notcontains [string]$_.Key })
            if ($kept.Count -eq $existing.Count) { return }
            if ($kept.Count -eq 0) {
                Remove-PTWState -Name $name
            } else {
                Write-PTWState -Name $name -Data ([ordered]@{
                    SchemaVersion = 1
                    UpdatedUtc    = [DateTime]::UtcNow.ToString('o')
                    Items         = $kept
                })
            }
        }
    } catch {
        Write-Warning "Could not update the saved state '$StateName': $($_.Exception.Message)"
    }
}

# Apply side. Throws when the item cannot be saved, so the caller leaves the setting unchanged.
function Save-PTWPreviousState {
    param(
        [Parameter(Mandatory)][string]$StateName,
        [Parameter(Mandatory)][string]$Key,
        [hashtable]$Data = @{}
    )
    if ($script:PTWActionKind -ne 'Apply') { return }
    Add-PTWStateItem -StateName $StateName -Items @([pscustomobject]($Data + @{ Key = $Key }))
}

# Restore side: the saved items, or an empty list when this is not a Restore or nothing was saved.
function Get-PTWPreviousState {
    param([Parameter(Mandatory)][string]$StateName)
    if ($script:PTWActionKind -ne 'Revert') { return @() }
    try {
        return @(Get-PTWStateItem -StateName $StateName)
    } catch {
        Write-Warning "The saved state '$StateName' is unreadable ($($_.Exception.Message)); using Windows defaults."
        return @()
    }
}

# Exploit-protection mitigations (Set-ProcessMitigation). The state of each mitigation is read per
# mitigation, so restoring one tweak never undoes another one that shares the same registry value.
$script:PTWMitigationProperty = @{
    DEP                     = @('DEP', 'Enable')
    BottomUp                = @('ASLR', 'BottomUp')
    HighEntropy             = @('ASLR', 'HighEntropy')
    ForceRelocateImages     = @('ASLR', 'ForceRelocateImages')
    SEHOP                   = @('SEHOP', 'Enable')
    DisableExtensionPoints  = @('ExtensionPoint', 'DisableExtensionPoints')
    BlockLowLabelImageLoads = @('ImageLoad', 'BlockLowLabelImageLoads')
}

# 'ON', 'OFF' or 'NOTSET'; $null when it cannot be read.
function Get-PTWMitigationState {
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Mitigation)
    $map = $script:PTWMitigationProperty[$Mitigation]
    if (-not $map) { return $null }
    try {
        $current = if ($Target -eq 'System') { Get-ProcessMitigation -System -ErrorAction Stop } else { Get-ProcessMitigation -Name $Target -ErrorAction Stop }
        $value = $current.($map[0]).($map[1])
        if ($null -eq $value) { return $null }
        return ([string]$value).ToUpperInvariant()
    } catch {
        return $null
    }
}

# The registry values Set-ProcessMitigation writes. It cannot return a mitigation to "not set" (-Remove
# -Disable only prints C000000D), so these are recorded and put back as they were.
function Get-PTWMitigationRegistry {
    param([Parameter(Mandatory)][string]$Target)
    if ($Target -eq 'System') {
        return @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel'; Names = @('MitigationOptions', 'MitigationAuditOptions', 'EAFModules') }
    }
    return @{ Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$Target"; Names = @('MitigationOptions', 'MitigationAuditOptions', 'EAFModules') }
}

# Apply side. -Wanted is the state the tweak is about to set ('ON' or 'OFF'); a mitigation that already has
# it is not recorded, so Restore Default then returns it to the Windows default (not set).
function Save-PTWMitigationState {
    param(
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string[]]$Mitigations,
        [Parameter(Mandatory)][ValidateSet('ON', 'OFF')][string]$Wanted
    )
    if ($script:PTWActionKind -ne 'Apply') { return }
    $reg = Get-PTWMitigationRegistry -Target $Target
    # Every mitigation already has the wanted state (an older version applied it): nothing to put back later.
    $states = @($Mitigations | ForEach-Object { Get-PTWMitigationState -Target $Target -Mitigation $_ })
    if (@($states | Where-Object { $_ -ne $Wanted }).Count -gt 0) {
        foreach ($name in $reg.Names) { Add-PTWJournalEntry -Path $reg.Path -Name $name }
    }
    foreach ($m in $Mitigations) {
        $state = Get-PTWMitigationState -Target $Target -Mitigation $m
        if ($state -and $state -ne $Wanted) {
            Save-PTWPreviousState -StateName 'exploit-mitigations.json' -Key "$Target|$m" -Data @{ State = $state }
        }
    }
}

# Restore side: a recorded ON or OFF is set again; anything else goes back to not set, which is what
# Microsoft documents for "-Remove -Disable <mitigation>". Returns $true when every call succeeded.
function Restore-PTWMitigationState {
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string[]]$Mitigations)

    $saved = @{}
    foreach ($item in @(Get-PTWPreviousState -StateName 'exploit-mitigations.json')) { $saved[[string]$item.Key] = [string]$item.State }
    # Not $target: variable names ignore case, so that would overwrite the [string]$Target parameter.
    $mitigationTarget = if ($Target -eq 'System') { @{ System = $true } } else { @{ Name = $Target } }
    $ok = $true
    $done = New-Object System.Collections.Generic.List[string]
    $reg = Get-PTWMitigationRegistry -Target $Target
    $recorded = $false
    $errorsBefore = $script:PTWErrorCount
    foreach ($name in $reg.Names) { if (Invoke-PTWJournalRestore -Path $reg.Path -Name $name) { $recorded = $true } }
    if ($recorded) {
        Remove-PTWStateItem -StateName 'exploit-mitigations.json' -Keys @($Mitigations | ForEach-Object { "$Target|$_" })
        return ($script:PTWErrorCount -eq $errorsBefore)
    }
    foreach ($m in $Mitigations) {
        $state = $saved["$Target|$m"]
        try {
            switch ($state) {
                'ON' { Set-ProcessMitigation @mitigationTarget -Enable $m -ErrorAction Stop }
                'OFF' { Set-ProcessMitigation @mitigationTarget -Disable $m -ErrorAction Stop }
                default {
                    Set-ProcessMitigation @mitigationTarget -Remove -Disable $m -ErrorAction Stop
                    $now = Get-PTWMitigationState -Target $Target -Mitigation $m
                    if ($now -and $now -ne 'NOTSET') { Write-Host "[!] $m stays $now for ${Target}: Windows cannot clear it without the value saved by Apply (applied by an earlier version)." }
                }
            }
            $done.Add("$Target|$m")
        } catch {
            $ok = $false
            $script:PTWErrorCount++
            Write-Warning "Could not restore mitigation $m for ${Target}: $($_.Exception.Message)"
        }
    }
    if ($done.Count -gt 0) { Remove-PTWStateItem -StateName 'exploit-mitigations.json' -Keys $done.ToArray() }
    return $ok
}

function Test-PTWFeatureEnabled {
    param([string]$State)
    return $State -in @('Enabled', 'EnablePending')
}

# Put optional features back the way they were before Apply (or apply Fallback to features with no record).
function Restore-PTWFeatureState {
    param(
        [Parameter(Mandatory)][string[]]$Names,
        [ValidateSet('Enable', 'Disable', 'None')][string]$Fallback = 'None'
    )

    $saved = @{}
    foreach ($item in (Get-PTWPreviousState -StateName 'optional-features.json')) { $saved[[string]$item.Key] = [string]$item.State }
    $done = New-Object System.Collections.Generic.List[string]
    foreach ($name in $Names) {
        $target = $Fallback
        if ($saved.ContainsKey($name)) { $target = if (Test-PTWFeatureEnabled $saved[$name]) { 'Enable' } else { 'Disable' } }
        $errorsBefore = $script:PTWErrorCount
        switch ($target) {
            'Enable'  { Enable-OptionalFeaturesSafe -Names @($name) }
            'Disable' { Disable-OptionalFeaturesSafe -Names @($name) }
        }
        if ($saved.ContainsKey($name) -and $script:PTWErrorCount -eq $errorsBefore) { $done.Add($name) }
    }
    if ($done.Count -gt 0) { Remove-PTWStateItem -StateName 'optional-features.json' -Keys $done.ToArray() }
}
#endregion

#region Power plan settings (powercfg)
# powercfg values belong to one power plan. Apply records the value the active plan had (AC and DC);
# Restore Default puts it back on that same plan, and writes the documented default only without a record.
function Get-PTWActivePowerScheme {
    $active = & powercfg.exe /getactivescheme 2>$null
    if ("$active" -match '([0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12})') { return $Matches[1] }
    return $null
}

# powercfg /query prints translated labels, so take the last two 0x values: AC, then DC.
function ConvertFrom-PTWPowerCfgQuery {
    param($Text)
    $values = @([regex]::Matches((@($Text) -join "`n"), '0x([0-9A-Fa-f]{8})\b') | ForEach-Object { [Convert]::ToInt64($_.Groups[1].Value, 16) })
    if ($values.Count -lt 2) { return $null }
    return @{ AC = [int]$values[-2]; DC = [int]$values[-1] }
}

# The current index of one setting on one plan, or $null when the plan does not have that setting.
function Get-PTWPowerIndex {
    param([string]$Scheme, [string]$Sub, [string]$Setting, [ValidateSet('AC', 'DC')][string]$Source)
    $parsed = ConvertFrom-PTWPowerCfgQuery -Text (& powercfg.exe /query $Scheme $Sub $Setting 2>$null)
    if ($null -eq $parsed) { return $null }
    return $parsed[$Source]
}

function Invoke-PTWPowerCfgSet {
    param([string]$Scheme, [string]$Sub, [string]$Setting, [string]$Source, [int]$Value)
    $verb = if ($Source -eq 'AC') { '/setacvalueindex' } else { '/setdcvalueindex' }
    & powercfg.exe $verb $Scheme $Sub $Setting $Value 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "powercfg $verb $Scheme $Sub $Setting $Value failed with exit code $LASTEXITCODE" }
}

function Set-PTWPowerSetting {
    param([Parameter(Mandatory)][string]$Sub, [Parameter(Mandatory)][string]$Setting, [Parameter(Mandatory)][int]$Value, [ValidateSet('AC', 'DC')][string[]]$Source = @('AC', 'DC'))

    $scheme = Get-PTWActivePowerScheme
    if (-not $scheme) { throw 'The active power plan could not be read.' }
    foreach ($src in $Source) {
        $current = Get-PTWPowerIndex -Scheme $scheme -Sub $Sub -Setting $Setting -Source $src
        if ($null -ne $current -and $current -ne $Value) {
            Save-PTWPreviousState -StateName 'powercfg-values.json' -Key "$scheme|$Sub|$Setting|$src" -Data @{ Scheme = $scheme; Sub = $Sub; Setting = $Setting; Source = $src; Index = $current }
        }
        Invoke-PTWPowerCfgSet -Scheme $scheme -Sub $Sub -Setting $Setting -Source $src -Value $Value
    }
    & powercfg.exe /setactive $scheme 2>&1 | Out-Null
}

# -DefaultValue: written on the active plan when nothing was recorded; omit it to change nothing then.
function Restore-PTWPowerSetting {
    param([Parameter(Mandatory)][string]$Sub, [Parameter(Mandatory)][string]$Setting, $DefaultValue = $null, [ValidateSet('AC', 'DC')][string[]]$Source = @('AC', 'DC'))

    $saved = @(Get-PTWPreviousState -StateName 'powercfg-values.json' | Where-Object { $_.Sub -eq $Sub -and $_.Setting -eq $Setting })
    $done = New-Object System.Collections.Generic.List[string]
    $plans = @{}
    foreach ($item in $saved) {
        $exists = & powercfg.exe /list 2>$null | Select-String -SimpleMatch ([string]$item.Scheme)
        if (-not $exists) { $done.Add([string]$item.Key); continue }
        Invoke-PTWPowerCfgSet -Scheme ([string]$item.Scheme) -Sub $Sub -Setting $Setting -Source ([string]$item.Source) -Value ([int]$item.Index)
        $plans[[string]$item.Scheme] = $true
        $done.Add([string]$item.Key)
    }
    if ($saved.Count -eq 0 -and $null -ne $DefaultValue) {
        $scheme = Get-PTWActivePowerScheme
        if (-not $scheme) { throw 'The active power plan could not be read.' }
        foreach ($src in $Source) { Invoke-PTWPowerCfgSet -Scheme $scheme -Sub $Sub -Setting $Setting -Source $src -Value ([int]$DefaultValue) }
        $plans[$scheme] = $true
    }
    $active = Get-PTWActivePowerScheme
    if ($active -and $plans.ContainsKey($active)) { & powercfg.exe /setactive $active 2>&1 | Out-Null }
    if ($done.Count -gt 0) { Remove-PTWStateItem -StateName 'powercfg-values.json' -Keys $done.ToArray() }
}
#endregion

#region Audit subcategories
# auditpol /backup rows end in a number that does not depend on the language: 0 none, 1 success, 2 failure, 3 both.
function ConvertFrom-PTWAuditBackup {
    param($Lines, [Parameter(Mandatory)][string]$Guid)
    foreach ($row in @($Lines | ConvertFrom-Csv -Header 'Machine', 'Target', 'Subcategory', 'Guid', 'Inclusion', 'Exclusion', 'Value')) {
        if ([string]$row.Guid -eq $Guid -and [string]$row.Value -match '^[0-3]$') { return [int]$row.Value }
    }
    return $null
}

function Get-PTWAuditSetting {
    param([Parameter(Mandatory)][string]$Subcategory)
    $file = Get-PTWStatePath ('audit-read-{0}.csv' -f [Guid]::NewGuid().ToString('N'))
    try {
        & auditpol.exe /backup /file:"$file" 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $file)) { return $null }
        return ConvertFrom-PTWAuditBackup -Lines (Get-Content -LiteralPath $file) -Guid $Subcategory
    } finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
}

# Apply side, before success auditing is switched on: record what the subcategory had.
function Save-PTWAuditSetting {
    param([Parameter(Mandatory)][string]$Subcategory)
    if ($script:PTWActionKind -ne 'Apply') { return }
    $current = Get-PTWAuditSetting -Subcategory $Subcategory
    if ($null -ne $current -and -not ($current -band 1)) {
        Save-PTWPreviousState -StateName 'audit-subcategories.json' -Key $Subcategory -Data @{ Setting = $current }
    }
}

# Restore side: put the recorded setting back; without a record switch success auditing off, as before.
# Returns the auditpol exit code.
function Restore-PTWAuditSetting {
    param([Parameter(Mandatory)][string]$Subcategory)
    $saved = @(Get-PTWPreviousState -StateName 'audit-subcategories.json' | Where-Object { $_.Key -eq $Subcategory }) | Select-Object -First 1
    if ($saved) {
        $setting = [int]$saved.Setting
        $success = if ($setting -band 1) { 'enable' } else { 'disable' }
        $failure = if ($setting -band 2) { 'enable' } else { 'disable' }
        & auditpol.exe /set /subcategory:"$Subcategory" /success:$success /failure:$failure 2>&1 | Out-Null
    } else {
        & auditpol.exe /set /subcategory:"$Subcategory" /success:disable 2>&1 | Out-Null
    }
    $code = $LASTEXITCODE
    if ($saved -and $code -eq 0) { Remove-PTWStateItem -StateName 'audit-subcategories.json' -Keys @($Subcategory) }
    return $code
}
#endregion

#region Account lockout snapshot
# Read the lockout policy from a secedit export: its keys do not depend on the Windows display language,
# unlike the text printed by `net accounts`.
function Get-PTWAccountLockoutPolicy {
    $cfg = Get-PTWRuntimePath -Name ("lockout-{0}.inf" -f [Guid]::NewGuid().ToString('N'))
    try {
        & secedit.exe /export /cfg "$cfg" /areas SECURITYPOLICY 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $cfg)) {
            throw "secedit export failed (exit $LASTEXITCODE)"
        }
        $policy = @{}
        foreach ($line in (Get-Content -LiteralPath $cfg -ErrorAction Stop)) {
            if ($line -match '^\s*(LockoutBadCount|ResetLockoutCount|LockoutDuration)\s*=\s*(-?\d+)\s*$') {
                $policy[$Matches[1]] = [int]$Matches[2]
            }
        }
        if (-not $policy.ContainsKey('LockoutBadCount')) {
            throw 'the exported policy has no LockoutBadCount value'
        }
        return $policy
    } finally {
        Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
    }
}

# Record the lockout policy before the first Apply; an existing record is kept. Throws when it cannot be
# read or written, so callers stop before changing anything.
function Save-PTWAccountLockoutSnapshot {
    param([int]$TargetThreshold = -1, [int]$TargetDuration = -1, [int]$TargetWindow = -1)

    $stateName = 'account-lockout.json'
    if ($null -ne (Read-PTWState -Name $stateName)) { return }
    $policy = Get-PTWAccountLockoutPolicy
    # Nothing to record when the policy already has the values about to be set (an older version applied
    # it): Restore Default then uses its documented defaults.
    if ($TargetThreshold -ge 0 -and
        [string]$policy['LockoutBadCount'] -eq [string]$TargetThreshold -and
        [string]$policy['LockoutDuration'] -eq [string]$TargetDuration -and
        [string]$policy['ResetLockoutCount'] -eq [string]$TargetWindow) { return }
    Write-PTWState -Name $stateName -Data ([ordered]@{
        SchemaVersion   = 1
        CreatedUtc      = [DateTime]::UtcNow.ToString('o')
        Threshold       = $policy['LockoutBadCount']
        DurationMinutes = $policy['LockoutDuration']
        WindowMinutes   = $policy['ResetLockoutCount']
    })
}

# Put back the recorded lockout policy. Returns $false when nothing was recorded. The record is deleted
# only after net.exe accepted the values, so a failed restore can be retried.
function Restore-PTWAccountLockoutSnapshot {
    $stateName = 'account-lockout.json'
    $state = Read-PTWState -Name $stateName
    if ($null -eq $state) { return $false }

    $netArgs = @("/lockoutthreshold:$([int]$state.Threshold)")
    # Duration and window are only meaningful (and only exported) while a threshold is set.
    if ([int]$state.Threshold -gt 0 -and $null -ne $state.DurationMinutes -and $null -ne $state.WindowMinutes) {
        # secedit reports "until an administrator unlocks" as -1; net.exe expects 0.
        $duration = [Math]::Max(0, [int]$state.DurationMinutes)
        $netArgs += "/lockoutduration:$duration"
        $netArgs += "/lockoutwindow:$([int]$state.WindowMinutes)"
    }
    & net.exe accounts @netArgs 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Could not restore the saved account lockout policy (net.exe exit $LASTEXITCODE); the record was kept so Restore Default can be retried."
        $script:PTWErrorCount++
        return $true
    }
    Remove-PTWState -Name $stateName
    return $true
}
#endregion

#region GPU Registry Helpers
function Get-GpuClassKeysByVendor {
    param(
        [Parameter(Mandatory)][ValidateSet('NVIDIA','AMD')][string]$Vendor
    )
    $classPath = "Registry::HKLM\\SYSTEM\\CurrentControlSet\\Control\\Class\\{4d36e968-e325-11ce-bfc1-08002be10318}"
    if (-not (Test-Path $classPath)) { return @() }

    $vendorId = if ($Vendor -eq 'NVIDIA') { 'VEN_10DE' } else { 'VEN_1002' }
    $vendorName = if ($Vendor -eq 'NVIDIA') { 'NVIDIA' } else { 'AMD|Advanced Micro Devices|Radeon' }

    $keys = @()
    foreach ($key in Get-ChildItem -Path $classPath -Force -ErrorAction SilentlyContinue) {
        if ($key.Name -like '*Configuration') { continue }
        try {
            $props = Get-ItemProperty -Path $key.PSPath -ErrorAction SilentlyContinue
        } catch { continue }

        $ids = @()
        if ($props.MatchingDeviceId) { $ids += $props.MatchingDeviceId }
        if ($props.HardwareID) { $ids += $props.HardwareID }

        $hasVendor = $false
        foreach ($id in $ids) {
            if ($id -match $vendorId) { $hasVendor = $true; break }
        }
        if (-not $hasVendor) {
            $desc = @($props.DriverDesc, $props.ProviderName) -join ' '
            if ($desc -match $vendorName) { $hasVendor = $true }
        }

        if ($hasVendor) {
            $keys += $key.Name
            Write-PTWDetail "  Found $Vendor GPU key: $($key.Name)"
        }
    }
    Write-PTWDetail "GPU scan for $Vendor complete: $($keys.Count) key(s) found"
    return $keys
}
#endregion

#region File Download with Checksum Verification

# Runtime cache for dynamic file checksums (persisted per session)
$script:RuntimeChecksumCache = @{}

function Get-ChecksumFromFile {
    param ([Parameter(Mandatory)][string]$URL)

    $scriptsRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path $MyInvocation.MyCommand.Path -Parent }
    $checksumFile = Join-Path $scriptsRoot "file-checksums.json"
    
    if (Test-Path $checksumFile) {
        try {
            $checksumData = Get-Content $checksumFile -Raw | ConvertFrom-Json
            
            # Check downloads section first
            if ($checksumData.downloads.PSObject.Properties.Name -contains $URL) {
                $hash = $checksumData.downloads.$URL
                if ($null -ne $hash -and $hash -ne "" -and $hash -ne "DYNAMIC" -and $hash -ne "REQUIRED") {
                    return $hash
                }
                if ($hash -eq "REQUIRED") {
                    return "REQUIRED"
                }
                # DYNAMIC - check runtime cache
                if ($hash -eq "DYNAMIC" -and $script:RuntimeChecksumCache.ContainsKey($URL)) {
                    Write-Verbose "Using cached checksum for dynamic file: $URL"
                    return $script:RuntimeChecksumCache[$URL]
                }
            }
        } catch {
            Write-Warning "Failed to load checksums: $($_.Exception.Message)"
        }
    }
    return $null
}

function Set-RuntimeChecksum {
    param (
        [Parameter(Mandatory)][string]$URL,
        [Parameter(Mandatory)][string]$Hash
    )
    $script:RuntimeChecksumCache[$URL] = $Hash
    Write-Verbose "Cached runtime checksum for: $URL"
}

# Verify shipped payloads against the embedded checksum manifest.
function Test-PtwFileChecksum {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $scriptsRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path $MyInvocation.MyCommand.Path -Parent }
        $checksumFile = Join-Path $scriptsRoot "file-checksums.json"
        # Refuse payloads when the checksum manifest is missing.
        if (-not (Test-Path $checksumFile)) {
            Write-PTWDetail "  file-checksums.json missing; refusing to import unverified."
            return $false
        }

        $full = [System.IO.Path]::GetFullPath($Path)
        $rootFull = [System.IO.Path]::GetFullPath($scriptsRoot)
        # Reject payload paths outside the scripts root.
        $rootPrefix = $rootFull.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
        if (-not $full.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            Write-PTWDetail "  Refusing to verify a path outside the scripts root: $Path"
            return $false
        }
        $rel = ($full.Substring($rootFull.Length).TrimStart('\', '/')) -replace '\\', '/'

        $data = Get-Content $checksumFile -Raw | ConvertFrom-Json
        if (-not ($data.scripts.PSObject.Properties.Name -contains $rel)) {
            Write-PTWDetail "  No checksum entry for $rel; refusing to import unverified."
            return $false
        }
        $expected = $data.scripts.$rel
        $actual = (Get-FileHash -Path $Path -Algorithm SHA256).Hash
        if ($actual -ne $expected) {
            Write-PTWDetail "  Checksum MISMATCH for ${rel}: expected $expected, got $actual"
            return $false
        }
        Write-PTWDetail "  Checksum verified OK: $rel"
        return $true
    } catch {
        Write-PTWDetail "  Checksum verification error: $($_.Exception.Message)"
        return $false
    }
}

# Shared function for downloading files with URL validation and optional checksum verification
function Get-FileFromWeb {
    param (
        [Parameter(Mandatory)][string]$URL,
        [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory=$false)][string]$ExpectedHash,
        # Limit response size unless the caller provides a larger cap.
        [Parameter(Mandatory=$false)][long]$MaxBytes = 1GB
    )

    Write-PTWDetail "DOWNLOAD $URL -> $File"
    $maxDownloadBytes = $MaxBytes

    $fullFile = [IO.Path]::GetFullPath($File)
    if ($env:PTW_EMBEDDED -eq '1') {
        $runtimeFull = [IO.Path]::GetFullPath($script:PTWRuntimeDir).TrimEnd('\', '/')
        $runtimePrefix = $runtimeFull + [IO.Path]::DirectorySeparatorChar
        if (-not $fullFile.StartsWith($runtimePrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "SECURITY: Embedded downloads must stay in the protected runtime directory: $fullFile"
        }
    }
    $File = $fullFile
    # Prefer TLS 1.2 and 1.3 while remaining compatible with older .NET Framework builds.
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
    } catch {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    }
    # Auto-load hash from file-checksums.json if not provided
    if (-not $ExpectedHash) {
        $ExpectedHash = Get-ChecksumFromFile -URL $URL
        if ($ExpectedHash -eq "REQUIRED") {
            throw "SECURITY: Hash verification is REQUIRED for $URL but no hash found in file-checksums.json. Update the file with actual SHA256 hash."
        }
    }

    # Validate URL - only allow HTTPS and trusted domains
    if ($URL -notmatch '^https://') {
        throw "Only HTTPS URLs are allowed for security. URL: $URL"
    }

    $trustedDomains = @(
        'microsoft.com',
        'download.microsoft.com',
        'aka.ms',
        'go.microsoft.com',
        'github.com',
        'raw.githubusercontent.com',
        # Allow GitHub release-asset CDN hosts while retaining checksum verification.
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
        'download.sysinternals.com',
        'oo-software.com',
        'geforce.com',
        'nvidia.com',
        '7-zip.org',
        'wagnardsoft.com',
        'amd.com'
    )

    # Validate download hosts with exact domain matching.
    try {
        $uri = [System.Uri]$URL
        $hostname = $uri.Host
        $isTrusted = $false
        foreach ($domain in $trustedDomains) {
            # Exact match or ends with trusted domain (e.g., download.microsoft.com matches microsoft.com)
            if ($hostname -eq $domain -or $hostname.EndsWith(".$domain")) {
                $isTrusted = $true
                break
            }
        }
    } catch {
        throw "Invalid URL format: $URL"
    }

    if (-not $isTrusted) {
        if ($env:PTW_EMBEDDED -eq '1') {
            # In GUI mode, block untrusted domains — scripts must be non-interactive
            throw "SECURITY: Download blocked from non-trusted domain in GUI mode: $hostname. Add the domain to the trusted list in CommonFunctions.ps1 if it is safe."
        } else {
            Write-Warning "Downloading from non-trusted domain: $URL"
            $response = Read-Host "Continue? (y/n)"
            if ($response -ne 'y') {
                throw "Download cancelled by user"
            }
        }
    }

    # Require checksums for security-sensitive third-party downloads.
    $isThirdParty = $hostname -like "*.githubusercontent.com" -or $hostname -eq 'github.com' -or $hostname -like "*.github.com"
    if ($isThirdParty -and -not $ExpectedHash) {
        throw "SECURITY: Unverified third-party download blocked. Add SHA256 hash to file-checksums.json for: $URL"
    }

    function Show-Progress {
        param (
            [Parameter(Mandatory)][Single]$TotalValue,
            [Parameter(Mandatory)][Single]$CurrentValue,
            [Parameter(Mandatory)][string]$ProgressText,
            [Parameter()][switch]$Complete
        )
        if ($TotalValue -le 0) { return }
        if ($Complete) {
            Write-Progress -Id 0 -Activity $ProgressText -Completed
            return
        }
        $percentComplete = ($CurrentValue / $TotalValue) * 100
        $status = "{0:N2}% Complete" -f $percentComplete
        Write-Progress -Id 0 -Activity $ProgressText -Status $status -PercentComplete $percentComplete
    }
    try {
        $request = [System.Net.HttpWebRequest]::Create($URL)
        $request.UserAgent = "PleaseTweakWindows/1.0"
        $request.Timeout = 30000
        $request.ReadWriteTimeout = 30000
        $response = $request.GetResponse()
        if ($response.ContentLength -gt 1GB) {
            throw "Download is unexpectedly large ($($response.ContentLength) bytes): $URL"
        }

        # Revalidate the final download host after redirects.
        $finalUri = $response.ResponseUri
        $finalHost = $finalUri.Host
        if ($finalUri.Scheme -ne 'https') {
            $response.Close()
            throw "SECURITY: download redirected to non-HTTPS URL '$finalUri'. Blocked."
        }
        $finalTrusted = $false
        foreach ($domain in $trustedDomains) {
            if ($finalHost -eq $domain -or $finalHost.EndsWith(".$domain")) { $finalTrusted = $true; break }
        }
        if (-not $finalTrusted) {
            try { $response.Close() } catch { Write-Verbose "Response close failed: $($_.Exception.Message)" }
            throw "SECURITY: download redirected to non-trusted host '$finalHost' (from $URL). Blocked."
        }
        # Apply third-party checksum requirements to the final redirected host.
        $finalThirdParty = $finalHost -like "*.githubusercontent.com" -or $finalHost -eq 'github.com' -or $finalHost -like "*.github.com"
        if ($finalThirdParty -and -not $ExpectedHash) {
            try { $response.Close() } catch { Write-Verbose "Response close failed: $($_.Exception.Message)" }
            throw "SECURITY: Unverified third-party download blocked (redirected to '$finalHost'). Add SHA256 hash to file-checksums.json for: $URL"
        }
        if ($File -match '^\.\\') { $File = Join-Path (Get-Location -PSProvider 'FileSystem') ($File -Split '^\.')[1] }
        if ($File -and !(Split-Path $File)) { $File = Join-Path (Get-Location -PSProvider 'FileSystem') $File }
        if ($File) { $fileDirectory = $([System.IO.Path]::GetDirectoryName($File)); if (!(Test-Path($fileDirectory))) { [System.IO.Directory]::CreateDirectory($fileDirectory) | Out-Null } }
        [long]$fullSize = $response.ContentLength
        if ($fullSize -gt $maxDownloadBytes) {
            throw "Download is too large ($fullSize bytes; maximum $maxDownloadBytes): $URL"
        }
        [byte[]]$buffer = new-object byte[] 1048576
        [long]$total = [long]$count = 0
        if (Test-Path -LiteralPath $File) {
            Remove-Item -LiteralPath $File -Force -ErrorAction Stop
        }
        $reader = $response.GetResponseStream()
        $writer = New-Object System.IO.FileStream $File, 'CreateNew'
        do {
            $count = $reader.Read($buffer, 0, $buffer.Length)
            $writer.Write($buffer, 0, $count)
            $total += $count
            if ($total -gt $maxDownloadBytes) {
                throw "Download exceeded the $maxDownloadBytes-byte limit: $URL"
            }
            if ($fullSize -gt 0) { Show-Progress -TotalValue $fullSize -CurrentValue $total -ProgressText " $([System.IO.Path]::GetFileName($File))" }
        } while ($count -gt 0)
        if ($fullSize -gt 0) { Show-Progress -TotalValue $fullSize -CurrentValue $fullSize -ProgressText " $([System.IO.Path]::GetFileName($File))" -Complete }

        # Close streams before hash verification to release the file lock
        if ($writer) { $writer.Close(); $writer = $null }
        if ($reader) { $reader.Close(); $reader = $null }

        # Verify checksum if provided, or compute and cache for dynamic files
        $actualHash = (Get-FileHash -Path $File -Algorithm SHA256).Hash
        if ($ExpectedHash) {
            Write-Information "`nVerifying file integrity..." -InformationAction Continue
            if ($actualHash -ne $ExpectedHash) {
                Remove-Item -Path $File -Force -ErrorAction SilentlyContinue
                throw "SECURITY: File hash mismatch! Expected: $ExpectedHash, Got: $actualHash. File deleted for safety."
            }
            Write-Information "File integrity verified successfully." -InformationAction Continue
            Write-PTWDetail "  Hash verified OK: $actualHash"
        } else {
            # Cache checksum for dynamic files (for re-downloads in same session)
            Set-RuntimeChecksum -URL $URL -Hash $actualHash
            Write-Verbose "Computed checksum for dynamic file: $actualHash"
            Write-PTWDetail "  Downloaded OK, hash cached: $actualHash"
        }
    }
    catch {
        if ($writer) { try { $writer.Close() } catch { Write-Verbose "Writer close failed: $($_.Exception.Message)" }; $writer = $null }
        if ($reader) { try { $reader.Close() } catch { Write-Verbose "Reader close failed: $($_.Exception.Message)" }; $reader = $null }
        if ($File -and (Test-Path -LiteralPath $File)) {
            Remove-Item -LiteralPath $File -Force -ErrorAction SilentlyContinue
        }
        throw
    }
    finally {
        if ($reader) { $reader.Close() }
        if ($writer) { $writer.Close() }
    }
}

# Download public CIDR lists only from constrained sources and validate every entry.
function Get-CidrListFromWeb {
    param([Parameter(Mandatory)][string]$URL)

    try { $uri = [System.Uri]$URL } catch { throw "Invalid URL: $URL" }
    if ($uri.Scheme -ne 'https') { throw "Only HTTPS is allowed for CIDR lists: $URL" }
    if ($uri.Host -ne 'raw.githubusercontent.com') { throw "CIDR lists may only be fetched from raw.githubusercontent.com: $URL" }
    # Lists are pinned to one upstream commit and must match the SHA256 shipped in file-checksums.json,
    # so a changed or compromised upstream file is refused instead of turned into firewall rules.
    if ($uri.AbsolutePath -notmatch '^/HotCakeX/Official-IANA-IP-blocks/[0-9a-f]{40}/Curated-Lists/[A-Za-z0-9_-]+\.txt$') {
        throw "CIDR lists must be fetched from a commit-pinned path: $($uri.AbsolutePath)"
    }
    $expectedHash = Get-ChecksumFromFile -URL $URL
    if (-not $expectedHash -or $expectedHash -in @('DYNAMIC', 'REQUIRED')) {
        throw "No pinned SHA256 for this CIDR list in file-checksums.json: $URL"
    }

    $listFile = Get-PTWRuntimePath ('cidr-' + [IO.Path]::GetFileName($uri.AbsolutePath))
    try {
        Get-FileFromWeb -URL $URL -File $listFile -ExpectedHash $expectedHash -MaxBytes 10MB | Out-Null
        $content = [IO.File]::ReadAllText($listFile)
    } finally {
        Remove-Item -LiteralPath $listFile -Force -ErrorAction SilentlyContinue
    }
    $lines = ($content -split "`r?`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ -and ($_ -notmatch '^#') }

    # Reject invalid, catch-all, and over-broad CIDR ranges.
    $valid = New-Object System.Collections.Generic.List[string]
    $skipped = 0
    foreach ($line in $lines) {
        $parts = $line -split '/', 2
        if ($parts.Count -ne 2) { $skipped++; continue }
        $ipRef = [ref]([System.Net.IPAddress]::None)
        if (-not [System.Net.IPAddress]::TryParse($parts[0], $ipRef)) { $skipped++; continue }
        $prefix = 0
        if (-not [int]::TryParse($parts[1], [ref]$prefix)) { $skipped++; continue }
        $ip = $ipRef.Value
        if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            # Reject IPv4 prefixes below /8 (over-broad) and the all-zero base (catch-all).
            if ($prefix -lt 8 -or $prefix -gt 32) { $skipped++; continue }
        } else {
            if ($prefix -lt 16 -or $prefix -gt 128) { $skipped++; continue }
        }
        if ($ip.ToString() -eq '0.0.0.0' -or $ip.ToString() -eq '::') { $skipped++; continue }
        $valid.Add("$($ip.ToString())/$prefix")
    }

    if ($valid.Count -lt 100 -or $valid.Count -gt 60000) {
        throw "CIDR list from $URL has an unexpected size ($($valid.Count) entries); refusing."
    }
    # A few benign bad lines are tolerated; a high invalid ratio is the real tampering signal.
    if ($skipped -gt [Math]::Max(50, [int]($valid.Count * 0.05))) {
        throw "Refusing CIDR list from ${URL}: $skipped invalid line(s) vs $($valid.Count) valid (possible tampering)."
    }

    [double]$ipv4Coverage = 0
    [double]$ipv6Coverage = 0
    foreach ($cidr in $valid) {
        $cidrParts = $cidr -split '/', 2
        $parsedAddress = [System.Net.IPAddress]::Parse($cidrParts[0])
        $parsedPrefix = [int]$cidrParts[1]
        if ($parsedAddress.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            $ipv4Coverage += [Math]::Pow(2, 32 - $parsedPrefix)
        } else {
            $ipv6Coverage += [Math]::Pow(2, 128 - $parsedPrefix)
        }
    }
    if (($ipv4Coverage / [Math]::Pow(2, 32)) -gt 0.25 -or
        ($ipv6Coverage / [Math]::Pow(2, 128)) -gt 0.25) {
        throw "CIDR list from $URL covers an implausibly large share of the internet; refusing."
    }
    return $valid.ToArray()
}

# Verify downloaded executables against expected Authenticode publisher names.
function Test-SignedFile {
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$PublisherPatterns
    )
    if (-not (Test-Path $Path)) {
        throw "Test-SignedFile: file not found: $Path"
    }
    $sig = Get-AuthenticodeSignature -FilePath $Path
    if ($sig.Status -ne 'Valid') {
        throw "SECURITY: Authenticode signature not valid for $Path (status=$($sig.Status)). Refusing to execute."
    }
    $subject = [string]$sig.SignerCertificate.Subject
    $signerName = $sig.SignerCertificate.GetNameInfo(
        [System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    $matched = $false
    foreach ($pattern in $PublisherPatterns) {
        if ([string]::Equals($signerName, $pattern, [StringComparison]::OrdinalIgnoreCase)) {
            $matched = $true
            break
        }
    }
    if (-not $matched) {
        throw ("SECURITY: Signer '$subject' does not match expected publisher(s): " +
               ($PublisherPatterns -join ', ') + ". Refusing to execute $Path.")
    }
    Write-PTWDetail "  Authenticode OK: $subject"
}

# Export existing registry paths to a timestamped backup before destructive changes.
function Backup-RegistryPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Action,
        [Parameter(Mandatory)][string[]]$Paths
    )

    $logDir = if ($env:PTW_LOG_DIR) {
        $env:PTW_LOG_DIR
    } else {
        Join-Path $env:TEMP 'PleaseTweakWindows'
    }
    $backupDir = Join-Path $logDir 'registry-backups'
    if (-not (Test-Path $backupDir)) {
        try {
            New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        } catch {
            Write-Warning "[WARN] Could not create registry backup dir ${backupDir}: $($_.Exception.Message)"
            return
        }
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $safeAction = ($Action -replace '[^A-Za-z0-9_-]','_')
    $combined = Join-Path $backupDir "${safeAction}_${stamp}.reg"

    # Clear any stale identical-second file (very unlikely but defensive).
    if (Test-Path $combined) {
        Remove-Item -Path $combined -Force -ErrorAction SilentlyContinue
    }

    $reg = Get-Command reg.exe -ErrorAction SilentlyContinue
    if (-not $reg) {
        Write-Warning "[WARN] reg.exe not found; skipping registry backup for $Action"
        return
    }

    foreach ($p in $Paths) {
        # Convert "HKLM:\Path" → "HKLM\Path" for reg.exe.
        $regPath = $p -replace '^HKLM:\\', 'HKLM\' `
                       -replace '^HKCU:\\', 'HKCU\' `
                       -replace '^HKU:\\', 'HKU\' `
                       -replace '^HKCR:\\', 'HKCR\' `
                       -replace '^Registry::', ''

        # Skip non-existent keys silently (nothing to back up).
        $testPath = $p
        if ($testPath -notmatch '^(HKLM:|HKCU:|HKU:|HKCR:|Registry::)') {
            $testPath = "Registry::$regPath"
        }
        if (-not (Test-Path $testPath -ErrorAction SilentlyContinue)) { continue }

        $tempFile = [IO.Path]::GetTempFileName()
        Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue
        $tempFile = "$tempFile.reg"

        try {
            & $reg.Path export $regPath $tempFile /y 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0 -and (Test-Path $tempFile)) {
                # Append to combined file (strip BOM/header on subsequent appends).
                $content = Get-Content -LiteralPath $tempFile -Encoding Unicode -Raw -ErrorAction SilentlyContinue
                if ($content) {
                    if (-not (Test-Path $combined)) {
                        # First write: keep the Windows Registry Editor header.
                        [IO.File]::WriteAllText($combined, $content, [Text.UnicodeEncoding]::new($false, $true))
                    } else {
                        # Append: strip the duplicate header line.
                        $stripped = $content -replace '^(?:\uFEFF)?Windows Registry Editor Version 5\.00\r?\n\r?\n', ''
                        [IO.File]::AppendAllText($combined, "`r`n" + $stripped, [Text.UnicodeEncoding]::new($false, $true))
                    }
                }
            }
        } catch {
            Write-Warning "[WARN] Failed to back up ${regPath}: $($_.Exception.Message)"
        } finally {
            Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue
        }
    }

    if (Test-Path $combined) {
        Write-PTWDetail "  Registry backup: $combined"
    }
}
