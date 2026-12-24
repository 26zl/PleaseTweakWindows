#Requires -Version 5.1
# Runs the DNS functions of privacy.ps1 against made-up adapters: one that is up but has no IPv4 must be
# passed over, while a choice that reached no adapter, or a query that failed, must still count as an error.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repoRoot 'scripts\Privacy Security\privacy.ps1'), [ref]$tokens, [ref]$errors)
foreach ($name in 'Test-AdapterHasIPv4', 'Set-DnsAddress') {
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { throw "$name not found in privacy.ps1" }
    . ([scriptblock]::Create($fn.Extent.Text))
}

# Adapter name -> how Windows answers for it.
$script:adapters = [ordered]@{}
$script:servers = @{}
$script:recorded = @()

function Get-ActiveAdapter { foreach ($n in $script:adapters.Keys) { [pscustomobject]@{ Name = $n } } }
function Get-DnsConfigState { [pscustomobject]@{ Servers = @('192.0.2.1'); Static = $false } }
function Save-PTWPreviousState { param([string]$StateName, [string]$Key, $Data) $script:recorded += "$StateName $Key $($Data.Servers)" }
function Get-DnsClientServerAddress {
    [CmdletBinding()]
    param([string]$InterfaceAlias, [string]$AddressFamily)
    switch ($script:adapters[$InterfaceAlias]) {
        'NoIPv4' { Write-Error "No matching MSFT_DNSClientServerAddress objects found for $InterfaceAlias $AddressFamily" -Category ObjectNotFound }
        'Broken' { Write-Error 'Access is denied.' -Category PermissionDenied }
        default { [pscustomobject]@{ ServerAddresses = $script:servers[$InterfaceAlias] } }
    }
}
function Set-DnsClientServerAddress {
    [CmdletBinding()]
    param([string]$InterfaceAlias, [string[]]$ServerAddresses)
    $script:servers[$InterfaceAlias] = $ServerAddresses
}

$failures = 0
function Assert-DnsChoice {
    param([string]$What, [Collections.IDictionary]$Adapters, [int]$Errors, [string[]]$Set)
    $script:adapters = $Adapters
    $script:servers = @{}
    $script:recorded = @()
    $script:PTWErrorCount = 0
    $output = @(Set-DnsAddress -Addresses '1.1.1.1', '1.0.0.1' -Label 'Test')
    $changed = @($script:servers.Keys | Sort-Object)
    if ($script:PTWErrorCount -ne $Errors -or "$changed" -ne "$Set" -or $script:recorded.Count -ne @($Set).Count) {
        $script:failures++
        Write-Host "[-] $What : expected $Errors error(s) and DNS set on '$Set', got $($script:PTWErrorCount) and '$changed' (recorded: $($script:recorded -join '; '))"
        $output | ForEach-Object { Write-Host "    $_" }
    }
}

Assert-DnsChoice 'one normal adapter' ([ordered]@{ 'Ethernet' = 'Normal' }) 0 @('Ethernet')
Assert-DnsChoice 'an adapter without IPv4 next to a normal one' ([ordered]@{ 'Bridge member' = 'NoIPv4'; 'Ethernet' = 'Normal' }) 0 @('Ethernet')
Assert-DnsChoice 'only an adapter without IPv4' ([ordered]@{ 'Bridge member' = 'NoIPv4' }) 1 @()
Assert-DnsChoice 'a query that fails for another reason' ([ordered]@{ 'Ethernet' = 'Normal'; 'Wi-Fi' = 'Broken' }) 1 @('Ethernet')

if ($failures -gt 0) { exit 1 }
Write-Host '[+] DNS choices skip adapters without IPv4 and report the ones that could not be set.'
