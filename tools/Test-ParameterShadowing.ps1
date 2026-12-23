#Requires -Version 5.1
# Variable names ignore case, so "$target = ..." inside a function with a [string]$Target parameter
# overwrites the parameter. Fails when an assignment or foreach variable in a script block matches one
# of its parameters under a different casing.

[CmdletBinding()]
param([string[]]$Roots = @('scripts', 'tools'))

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$findings = [System.Collections.Generic.List[string]]::new()
$astNs = 'System.Management.Automation.Language'

foreach ($root in $Roots) {
    $rootPath = Join-Path $repoRoot $root
    foreach ($file in Get-ChildItem -LiteralPath $rootPath -Recurse -File -Include *.ps1, *.psm1) {
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        $blocks = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.ScriptBlockAst] }, $true)
        foreach ($block in $blocks) {
            $params = @()
            if ($block.ParamBlock) { $params += $block.ParamBlock.Parameters }
            if ($block.Parent -is [Management.Automation.Language.FunctionDefinitionAst] -and $block.Parent.Parameters) {
                $params += $block.Parent.Parameters
            }
            if (-not $params) { continue }
            $map = @{}
            foreach ($p in $params) { $map[$p.Name.VariablePath.UserPath] = $p }
            $targets = $block.FindAll({
                    param($n)
                    $n -is [Management.Automation.Language.AssignmentStatementAst] -or
                    $n -is [Management.Automation.Language.ForEachStatementAst]
                }, $true)
            foreach ($t in $targets) {
                $v = if ($t -is [Management.Automation.Language.ForEachStatementAst]) { $t.Variable } else { $t.Left }
                if ($v -isnot [Management.Automation.Language.VariableExpressionAst]) { continue }
                $owner = $t.Parent
                while ($owner -and $owner -isnot [Management.Automation.Language.ScriptBlockAst]) { $owner = $owner.Parent }
                if ($owner -ne $block) { continue }
                $name = $v.VariablePath.UserPath
                if ($map.ContainsKey($name) -and $map[$name].Name.VariablePath.UserPath -cne $name) {
                    $relative = $file.FullName.Substring($repoRoot.Length + 1)
                    $findings.Add(('{0}:{1} assigns ${2}, which is the parameter ${3} under another casing' -f
                            $relative, $t.Extent.StartLineNumber, $name, $map[$name].Name.VariablePath.UserPath))
                }
            }
        }
    }
}

if ($findings.Count -gt 0) {
    $findings | ForEach-Object { Write-Error $_ -ErrorAction Continue }
    exit 1
}
Write-Host 'No parameter is overwritten by a variable that differs only in case.'
