#requires -Version 5.1

<#
.SYNOPSIS
Runs the unit tests the way the quality gate runs them.

.DESCRIPTION
Runs the Pester tests under Tests/Unit in a shuffled order and fails, by throwing, unless the
run passed. A developer and both test jobs of the workflow run this one script, so a result on
a workstation means what it means in CI.

For that to hold, the module has to run under the same error preference in both places. A
module's functions read the global $ErrorActionPreference, which is Stop in a workflow step and
Continue at a prompt, so a function that writes a non-terminating error would end in one and
carry on in the other. The script sets the global preference to Stop while Pester runs, and
puts back the caller's value afterwards. Stop is the stricter of the two and the one the
workflow has always used: an error the module writes and nobody handles ends the test that
caused it, where under Continue it would be printed and the test could still pass. A test of
a failure that is meant to be non-terminating passes -ErrorAction to say so.

The run fails when Pester returns nothing, when it found no tests, and when its result is not
Passed. The result is tested, not the count of failed tests, because a failed BeforeAll or a
file that failed discovery fails no test.

The order of files, blocks and tests is shuffled on every run, and the seed is printed at the
start and repeated in the failure message. Pass it back with -ShuffleSeed to repeat an order.

The run also has a time budget. It warns when the tests take longer than -DurationBudget, and
fails when they take more than a quarter longer than that. The time on a CI runner varies by
more than two to one with the runner a job lands on, and the budget is set above the slowest,
so it catches a large slowdown when it lands rather than every slowdown. A failed budget or
coverage floor is reported after all the figures the run measured.

With -Coverage the script measures command coverage of the shipped code and fails when it is
below -MinimumCoverage. It lists the coverage of each area, because one figure for the module
hides an area that is far below the rest. Code that runs in a Start-Job body is in another
process and is never counted as covered.

The suite reaches no tenant, domain, org, instance, realm or environment.

.PARAMETER Path
The test file or folder to run. The default is the Unit folder next to this script.

.PARAMETER PesterVersion
The exact version of Pester to import. The default is the version the workflow installs.

.PARAMETER ShuffleSeed
The seed of an earlier run, to repeat its order. A new seed is chosen when it is left out.

.PARAMETER TagFilter
Runs only the tests that have one of these tags, such as Contract, Safety or Destructive.

.PARAMETER Coverage
Measures command coverage and enforces -MinimumCoverage.

.PARAMETER MinimumCoverage
The lowest coverage, in percent of commands, that passes. The default is the floor the
workflow enforces. It is ignored without -Coverage.

.PARAMETER DurationBudget
The time budget of the run in seconds. A run that takes longer writes a warning, and one that
takes more than a quarter longer fails. The default is the budget measured on CI for the running
edition of PowerShell, 300 seconds on PowerShell 7 and 500 on Windows PowerShell. The time is
Pester's own duration, the one the summary line prints. 0
turns the check off, for a workstation that is slower than the CI runners.

.PARAMETER Verbosity
How much Pester writes while it runs: None, Normal, Detailed or Diagnostic.

.PARAMETER PassThru
Returns the Pester result object after the checks have passed.

.EXAMPLE
./Tests/Invoke-UnitTest.ps1

Runs the whole unit suite in a new shuffled order.

.EXAMPLE
./Tests/Invoke-UnitTest.ps1 -ShuffleSeed 1719944540 -Verbosity Detailed

Repeats the order of the run that printed that seed, naming each test as it runs.

.EXAMPLE
./Tests/Invoke-UnitTest.ps1 -Coverage

Runs the suite, lists the coverage of each area, and fails below the floor.

.INPUTS
None. This script does not accept pipeline input.

.OUTPUTS
None by default. With -PassThru, the Pester result object, Pester.Run.
#>
[CmdletBinding()]
[OutputType('Pester.Run')]
param(
    [Parameter()]
    [string]$Path = (Join-Path -Path $PSScriptRoot -ChildPath 'Unit'),

    [Parameter()]
    [version]$PesterVersion = '6.2.0',

    [Parameter()]
    [ValidateRange(1, 2147483647)]
    [int]$ShuffleSeed,

    [Parameter()]
    [string[]]$TagFilter,

    [Parameter()]
    [switch]$Coverage,

    [Parameter()]
    [ValidateRange(0, 100)]
    [double]$MinimumCoverage = 72,

    [Parameter()]
    [ValidateRange(0, 86400)]
    [int]$DurationBudget,

    [Parameter()]
    [ValidateSet('None', 'Normal', 'Detailed', 'Diagnostic')]
    [string]$Verbosity = 'Normal',

    [Parameter()]
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Status lines are for the person or the log that runs the script, and are not its output.
$InformationPreference = 'Continue'

$repositoryRoot = Split-Path -Path $PSScriptRoot -Parent
$testPath = Convert-Path -LiteralPath $Path

Import-Module -Name Pester -RequiredVersion $PesterVersion -DisableNameChecking -ErrorAction Stop

$seed = $ShuffleSeed
if (-not $PSBoundParameters.ContainsKey('ShuffleSeed')) {
    $seed = Get-Random -Minimum 1 -Maximum 2147483647
}

$configuration = New-PesterConfiguration
$configuration.Run.Path = $testPath
$configuration.Run.PassThru = $true
$configuration.Run.Shuffle = $true
$configuration.Run.ShuffleSeed = $seed
$configuration.Output.Verbosity = $Verbosity
if ($TagFilter) {
    $configuration.Filter.Tag = $TagFilter
}

if ($Coverage) {
    # Every entry has to match something: a pattern that matches nothing is reported as zero
    # commands in zero files, and the run still passes.
    $coveragePatterns = @(
        'TestEnvironment.psm1'
        'Core/*.ps1'
        'Public/*.ps1'
        'Providers/*/Private/*.ps1'
        'Providers/*/Public/*.ps1'
        'Providers/*/Initialize.ps1'
    )
    $coveragePaths = foreach ($pattern in $coveragePatterns) {
        $fullPattern = Join-Path -Path $repositoryRoot -ChildPath $pattern
        if (@(Get-ChildItem -Path $fullPattern -File).Count -eq 0) {
            throw "The coverage path '$pattern' matches no file."
        }
        $fullPattern
    }
    $configuration.CodeCoverage.Enabled = $true
    $configuration.CodeCoverage.Path = @($coveragePaths)
    $configuration.CodeCoverage.CoveragePercentTarget = $MinimumCoverage
    $configuration.CodeCoverage.OutputPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'TestEnvironment-coverage.xml'
}

Write-Information "PowerShell $($PSVersionTable.PSVersion), Pester $PesterVersion, shuffle seed $seed"

# Strict mode is inherited by every scope a script calls, so left on here it would be applied
# to the test files as well. They are not run under it anywhere else, and three tests fail under
# it for reasons that have nothing to do with the code they test. Whether a test passes must not
# depend on which script started Pester, so the suite runs in a scope with strict mode off.
#
# The global error preference is the one the module's functions see, and it differs between a
# workflow step and a prompt. It is held at Stop for the run, the stricter value and the one a
# workflow step has, and restored afterwards.
$callerErrorPreference = $global:ErrorActionPreference
$result = $null
try {
    $global:ErrorActionPreference = 'Stop'
    $result = & {
        Set-StrictMode -Off
        # The test files read this scope's preference, not the global one. Set here so that
        # they are under Stop as well, however the script was started.
        $ErrorActionPreference = 'Stop'
        Invoke-Pester -Configuration $configuration
    }
} finally {
    $global:ErrorActionPreference = $callerErrorPreference
}

# TotalCount is what discovery found, whatever the filter left of it, so the tests that ran
# are counted from their outcomes.
if ($null -eq $result -or ($result.PassedCount + $result.FailedCount) -eq 0) {
    throw "Pester ran no tests from '$testPath'."
}

if ($result.Result -ne 'Passed') {
    $summary = 'Failed tests: {0}. Failed blocks: {1}. Failed files: {2}.' -f @(
        $result.FailedCount, $result.FailedBlocksCount, $result.FailedContainersCount)
    throw "Pester result is '$($result.Result)'. $summary Repeat the order with -ShuffleSeed $seed."
}

Write-Information ('{0} passed, {1} skipped, in {2:n0} seconds.' -f @(
        $result.PassedCount, $result.SkippedCount, $result.Duration.TotalSeconds))

# Failures of the time budget and the coverage floor are collected and thrown together after
# both are reported, so a run that fails one still prints every figure it measured.
$failures = [System.Collections.Generic.List[string]]::new()

# The standards give a unit suite 30 seconds (TST-47). This suite has about 3,800 tests and runs
# for minutes, so the budget is measured on CI instead. The figure is Pester's own duration, the
# "in S seconds" line this script prints; the step time the Actions page shows is larger, by the
# import and, with -Coverage, by building the coverage report, so it is not the figure to measure.
# 50 successful quality-gate runs from 2026-11-30 to 2026-12-02 took 142 to 305 seconds, median
# 223, in the PowerShell 7.6 job, which also measures coverage, and 200 to 494, median 349.5, in
# the Windows PowerShell 5.1 job. The 5.1 times fall in three clusters, about 200 to 230, 265 to
# 390 and 443 to 494, set by the runner a job lands on and not by the suite: the same suite took
# 220 and 494 seconds on one day. Each budget is about the slowest run, and the run fails a
# quarter over it, so a budget failure is a suite slower than the slowest runner has ever made
# it. That never fails for the runner, and the price is that it catches a large slowdown, not
# every one: on a fast runner the suite can become more than twice as slow before a run fails.
$editionBudget = @{ Core = 300; Desktop = 500 }
$budget = $DurationBudget
if (-not $PSBoundParameters.ContainsKey('DurationBudget')) {
    # The edition is read here and not through Get-TestRuntime, which the module invariant names
    # as the one place that reads it, because this script does not ship and the module is not
    # imported until Pester runs. The contract test for that invariant covers shipped code only.
    $budget = $editionBudget[$PSVersionTable.PSEdition]
}
$seconds = [math]::Round($result.Duration.TotalSeconds)
if ($budget -gt 0) {
    $limit = $budget * 1.25
    if ($seconds -gt $limit) {
        $failures.Add(('The tests took {0} seconds, more than {1:0.##}, a quarter over the budget of {2}.' -f @(
                    $seconds, $limit, $budget)))
    } elseif ($seconds -gt $budget) {
        Write-Warning ('The tests took {0} seconds, over the budget of {1}. The run fails past {2:0.##}.' -f @(
                $seconds, $budget, $limit))
    }
}

if ($Coverage) {
    $analyzed = $result.CodeCoverage.CommandsAnalyzedCount
    if ($analyzed -eq 0) {
        throw 'Coverage analysed no commands, so the figure means nothing.'
    }

    # Missed and executed commands by area: Core, Public, the root module, and each provider.
    $areaOf = {
        param([string]$file)
        $relative = $file.Substring($repositoryRoot.Length).TrimStart('\', '/') -replace '\\', '/'
        $parts = $relative -split '/'
        if ($parts[0] -eq 'Providers' -and $parts.Count -gt 1) {
            return 'Providers/' + $parts[1]
        }
        if ($parts.Count -eq 1) {
            return 'Root module'
        }
        $parts[0]
    }
    $areas = @{}
    foreach ($kind in 'CommandsExecuted', 'CommandsMissed') {
        foreach ($command in @($result.CodeCoverage.$kind)) {
            $area = & $areaOf $command.File
            if (-not $areas.ContainsKey($area)) {
                $areas[$area] = @{ CommandsExecuted = 0; CommandsMissed = 0 }
            }
            $areas[$area][$kind]++
        }
    }
    Write-Information 'Coverage by area, in percent of commands:'
    foreach ($area in ($areas.Keys | Sort-Object)) {
        $executed = $areas[$area]['CommandsExecuted']
        $total = $executed + $areas[$area]['CommandsMissed']
        Write-Information ('  {0,-22} {1,6:n1}  of {2,5} commands' -f $area, (100 * $executed / $total), $total)
    }

    $percent = [math]::Round($result.CodeCoverage.CoveragePercent, 2)
    Write-Information "Coverage of the module: $percent percent of $analyzed commands. The minimum is $MinimumCoverage."
    if ($percent -lt $MinimumCoverage) {
        $failures.Add("Code coverage is $percent percent. The minimum is $MinimumCoverage.")
    }
}

if ($failures.Count -gt 0) {
    throw ($failures -join ' ')
}
if ($PassThru) {
    $result
}
