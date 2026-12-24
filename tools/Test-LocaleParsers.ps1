#Requires -Version 5.1
# The scripts read powercfg and auditpol output, which Windows translates. This checks the two parsers
# against sample text in English and Norwegian (the Norwegian text was written from the documented labels, not captured from a machine): they must read the numbers, not the labels.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repoRoot 'scripts\CommonFunctions.ps1'), [ref]$tokens, [ref]$errors)
foreach ($name in 'ConvertFrom-PTWPowerCfgQuery', 'ConvertFrom-PTWAuditBackup') {
    $fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { throw "$name not found in CommonFunctions.ps1" }
    . ([scriptblock]::Create($fn.Extent.Text))
}

$failures = 0
function Assert-Equal {
    param([string]$What, $Actual, $Expected)
    if ("$Actual" -ne "$Expected") { $script:failures++; Write-Host "[-] $What : expected '$Expected', got '$Actual'" }
}

$powercfg = @{
    English   = @'
Power Scheme GUID: 381b4222-f694-41f0-9685-ff5bb260df2e  (Balanced)
  GUID Alias: SCHEME_BALANCED
  Subgroup GUID: 501a4d13-42af-4429-9fd1-a8218c268e20  (PCI Express)
    GUID Alias: SUB_PCIEXPRESS
    Power Setting GUID: ee12f906-d277-404b-b6da-e5fa1a576df5  (Link State Power Management)
      GUID Alias: ASPM
      Possible Setting Index: 000
      Possible Setting Friendly Name: Off
      Possible Setting Index: 001
      Possible Setting Friendly Name: Moderate power savings
    Current AC Power Setting Index: 0x00000002
    Current DC Power Setting Index: 0x00000001
'@
    Norwegian = @'
Strømsparingsplan-GUID: 381b4222-f694-41f0-9685-ff5bb260df2e  (Balansert)
  GUID-alias: SCHEME_BALANCED
  Undergruppe-GUID: 501a4d13-42af-4429-9fd1-a8218c268e20  (PCI Express)
    GUID-alias: SUB_PCIEXPRESS
    GUID for strøminnstilling: ee12f906-d277-404b-b6da-e5fa1a576df5  (Strømstyring for koblingstilstand)
      GUID-alias: ASPM
      Mulig innstillingsindeks: 000
      Mulig visningsnavn for innstilling: Av
      Mulig innstillingsindeks: 001
      Mulig visningsnavn for innstilling: Moderat strømsparing
    Gjeldende indeks for vekselstrøminnstilling: 0x00000002
    Gjeldende indeks for likestrøminnstilling: 0x00000001
'@
}
foreach ($lang in $powercfg.Keys) {
    $parsed = ConvertFrom-PTWPowerCfgQuery -Text ($powercfg[$lang] -split "`r?`n")
    Assert-Equal "powercfg $lang AC" $parsed.AC 2
    Assert-Equal "powercfg $lang DC" $parsed.DC 1
}
Assert-Equal 'powercfg without values' (ConvertFrom-PTWPowerCfgQuery -Text @('nothing here')) ''

$guid = '{0CCE922B-69AE-11D9-BED3-505054503030}'
$audit = @{
    English   = @(
        'Machine Name,Policy Target,Subcategory,Subcategory GUID,Inclusion Setting,Exclusion Setting,Setting Value'
        'HOST,System,Logon,{0CCE9215-69AE-11D9-BED3-505054503030},Success and Failure,,3'
        'HOST,System,Process Creation,{0CCE922B-69AE-11D9-BED3-505054503030},Success,,1'
    )
    Norwegian = @(
        'Maskinnavn,Prinsipalmål,Underkategori,GUID for underkategori,Innstilling for inkludering,Innstilling for ekskludering,Innstillingsverdi'
        'HOST,System,Pålogging,{0CCE9215-69AE-11D9-BED3-505054503030},Vellykket og mislykket,,3'
        'HOST,System,Opprettelse av prosess,{0CCE922B-69AE-11D9-BED3-505054503030},Vellykket,,1'
    )
}
foreach ($lang in $audit.Keys) {
    Assert-Equal "auditpol $lang Process Creation" (ConvertFrom-PTWAuditBackup -Lines $audit[$lang] -Guid $guid) 1
    Assert-Equal "auditpol $lang Logon" (ConvertFrom-PTWAuditBackup -Lines $audit[$lang] -Guid '{0CCE9215-69AE-11D9-BED3-505054503030}') 3
    Assert-Equal "auditpol $lang unknown" (ConvertFrom-PTWAuditBackup -Lines $audit[$lang] -Guid '{00000000-0000-0000-0000-000000000000}') ''
}

if ($failures -gt 0) { exit 1 }
Write-Host '[+] The powercfg and auditpol parsers read English and Norwegian output.'
