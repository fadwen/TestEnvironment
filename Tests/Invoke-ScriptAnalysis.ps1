#requires -Version 5.1

<#
.SYNOPSIS
Runs PSScriptAnalyzer over the repository as the quality gate does.

.DESCRIPTION
Analyzes every script under -Path for findings of severity Error, Warning and ParseError, prints
them, and fails when there is one. A git worktree or clone checked out below -Path is left out,
and so are the .git and out folders directly under it, as the contract tests leave them out:
Get-AnalyzerTarget lists the files. ParseError is named because PSScriptAnalyzer reports a file
that does not parse under that severity alone, and a script that no suite loads would otherwise
pass as clean.

The analyzer is imported at the version -AnalyzerVersion names, the one the quality gate installs,
so a run on a workstation analyzes with the rules CI does. A module that is missing or is another
version fails the import, once and with its own error, before anything is analyzed.

PSScriptAnalyzer can also end with an error of its own and no finding. The script runs it again
when that happens, up to -MaximumAttempts times, and says which of the two failed the run: a
finding in the code, or the analyzer itself on every attempt. A finding fails on the first pass
and is never a reason to run again. A run that failed and then completed passes with a warning,
which under GitHub Actions is also written as a warning annotation, so that it shows on the run's
summary and not only in the log of a step that passed. The decisions are in
Tests/Helpers/AnalyzerGate.ps1, and Tests/Unit/AnalyzerGate.Tests.ps1 proves each of them.

.PARAMETER Path
The folder to analyze. The default is the repository root, the parent of this script's folder.

.PARAMETER MaximumAttempts
How many times to run the analyzer when it fails with an error of its own. The default is 3.

.PARAMETER AnalyzerVersion
The PSScriptAnalyzer version to import. The default is the version that the Install build modules
step of .github/workflows/quality-gates.yml installs; change the two together.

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
    [int]$MaximumAttempts = 3,

    # The same version as the install line in .github/workflows/quality-gates.yml.
    [Parameter()]
    [version]$AnalyzerVersion = '1.25.0'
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

. (Join-Path -Path $PSScriptRoot -ChildPath 'Helpers/RepositoryFile.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'Helpers/AnalyzerGate.ps1')

# Outside the retry: a module that is not installed is a setup problem, not the analyzer failing,
# and running it three times would report it as one.
Import-Module -Name PSScriptAnalyzer -RequiredVersion $AnalyzerVersion -ErrorAction Stop

# The list is taken once. A folder that cannot be read ends the run here, before the analyzer,
# rather than leaving its scripts out of a run that then passes.
$targets = @(Get-AnalyzerTarget -Path $analysisPath)
if ($targets.Count -eq 0) {
    # A run that analyzed nothing would pass, as a test run that ran no test would.
    throw "No script was found to analyze under '$analysisPath'."
}

$analyze = {
    # -ErrorAction Stop makes an error inside the analyzer throw, which is what tells the gate to
    # run it again rather than to take an incomplete list of findings as the answer.
    $severity = 'Error', 'Warning', 'ParseError'
    $targets | Invoke-ScriptAnalyzer -Severity $severity -ErrorAction Stop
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
    if ($env:GITHUB_ACTIONS -eq 'true') {
        # A workflow command is read from the step's standard output, so it is written there.
        $title = 'PSScriptAnalyzer failed and was retried'
        [Console]::Out.WriteLine((ConvertTo-WorkflowWarning -Title $title -Message $verdict.Warning))
    }
}
if ($verdict.Failure) {
    throw $verdict.Failure
}
Write-Information "PSScriptAnalyzer $AnalyzerVersion clean."
