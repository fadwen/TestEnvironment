#requires -Version 5.1

<#
.SYNOPSIS
Runs PSScriptAnalyzer over the repository as the quality gate does.

.DESCRIPTION
Analyzes every script under -Path for findings of severity Error and Warning, prints them, and
fails when there is one.

PSScriptAnalyzer can also end with an error of its own and no finding. The script runs it again
when that happens, up to -MaximumAttempts times, and says which of the two failed the run: a
finding in the code, or the analyzer itself on every attempt. A finding fails on the first pass
and is never a reason to run again. The decisions are in Tests/Helpers/AnalyzerGate.ps1, and
Tests/Unit/AnalyzerGate.Tests.ps1 proves each of them.

.PARAMETER Path
The folder to analyze. The default is the repository root, the parent of this script's folder.

.PARAMETER MaximumAttempts
How many times to run the analyzer when it fails with an error of its own. The default is 3.

.EXAMPLE
./Tests/Invoke-ScriptAnalysis.ps1

Analyzes the repository and fails when PSScriptAnalyzer reports a finding.

.EXAMPLE
./Tests/Invoke-ScriptAnalysis.ps1 -Path ./Providers/Okta

Analyzes one provider's folder.

.INPUTS
None.

.OUTPUTS
None. The findings are written to the information stream as a table.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$Path,

    [Parameter()]
    [ValidateRange(1, 10)]
    [int]$MaximumAttempts = 3
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Status lines are for the person or the log that runs the script, and are not its output.
$InformationPreference = 'Continue'

# Windows PowerShell 5.1 leaves $PSScriptRoot empty while it binds the defaults of a script run
# with -File, so the default is set here, where it has its value, and not in the param block.
if (-not $PSBoundParameters.ContainsKey('Path')) {
    $Path = Split-Path -Path $PSScriptRoot -Parent
}
$analysisPath = Convert-Path -LiteralPath $Path

. (Join-Path -Path $PSScriptRoot -ChildPath 'Helpers/AnalyzerGate.ps1')

$analyze = {
    # -ErrorAction Stop makes an error inside the analyzer throw, which is what tells the gate to
    # run it again rather than to take an incomplete list of findings as the answer.
    Invoke-ScriptAnalyzer -Path $analysisPath -Recurse -Severity Error, Warning -ErrorAction Stop
}
$run = Invoke-AnalyzerWithRetry -Analyze $analyze -MaximumAttempts $MaximumAttempts
$verdict = Get-AnalyzerRunVerdict -Run $run

if ($run.Findings) {
    $table = $run.Findings |
        Format-Table -Property RuleName, Severity, ScriptName, Line -AutoSize |
        Out-String
    Write-Information $table
}
if ($verdict.Warning) {
    Write-Warning $verdict.Warning
}
if ($verdict.Failure) {
    throw $verdict.Failure
}
Write-Information 'PSScriptAnalyzer clean.'
