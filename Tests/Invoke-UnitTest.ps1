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

It also fails when a test wrote a warning that it neither asserted nor silenced: such a warning
is printed among hundreds of lines and read by nobody, so a test that expects one captures it
with -WarningVariable and -WarningAction SilentlyContinue together. Each warning is printed as
it arrives, beside the test file that wrote it. An error record that reached the console fails
the run the same way, because it reads as a failure in a run that passed and hides a stray one;
a test that provokes an error captures it, with 2>&1 or with -ErrorAction SilentlyContinue and
-ErrorVariable. Each is printed as an ERROR: line, with the test file and line that wrote it.

The tests run in a new process of the same PowerShell, whose profile is an empty folder under the
temporary path: the profile variables of its environment name that folder, so $HOME in it, and in
every runspace, job and process the tests start, is that folder. None of them can read or create
the credential folder in the profile of the person who runs them, and nothing in the session that
runs this script changes. The run fails when anything was written into that folder, or when it
could not be removed afterwards. With -PassThru, the result comes back from that process as a
deserialized copy.

After the tests, the variables the loaded module keeps are compared with those of a fresh import
in a runspace of its own, and the run fails on any that a test added, changed or removed and did
not put back. The contract suite makes the same comparison before its forced import, which would
otherwise discard what the files before it left.

Several runs can be started side by side. Each has a process, a profile folder and a coverage file
of its own, and Pester's TestRegistry plugin, whose keys all runs would share, is off.

The order of files, blocks and tests is shuffled on every run, and the seed is printed at the
start and repeated in the failure message. Pass it back with -ShuffleSeed to repeat an order.

The run also has a time budget. It warns when the tests take longer than the budget, and fails
when they take more than a quarter longer than that. The budget is a time for each test that
ran, so it grows with the suite. A run of part of the suite, with -Path or -TagFilter, has no
budget unless -DurationBudget gives one. The time on a CI runner varies by more than two to one with
the runner a job lands on, and the budget is about the slowest run, so it catches a large
slowdown when it lands rather than every slowdown. A failed budget or coverage floor is
reported after all the figures the run measured.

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
takes more than a quarter longer fails. The default is the number of tests that ran times the
time for a test measured on CI for the running edition of PowerShell, which CLAUDE.md states
under Checks. What is judged is Pester's own duration, the one the summary line prints. 0 turns
the check off, for a workstation that is slower than the CI runners. With -Path or -TagFilter
the default is 0, because the time for a test was measured on the whole suite.

.PARAMETER Verbosity
How much Pester writes while it runs: None, Normal, Detailed or Diagnostic.

.PARAMETER PassThru
Returns the Pester result object after the checks have passed. The tests run in a process of
their own, so this is a deserialized copy of it, four levels deep.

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
    [string]$Path,

    [Parameter()]
    [version]$PesterVersion = '6.3.0',

    [Parameter()]
    [ValidateRange(1, 2147483647)]
    [int]$ShuffleSeed,

    [Parameter()]
    [string[]]$TagFilter,

    [Parameter()]
    [switch]$Coverage,

    [Parameter()]
    [ValidateRange(0, 100)]
    [double]$MinimumCoverage = 80,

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

# The tests run in a new process whose profile is an empty folder of their own, so nothing they run
# can reach the credential folder in the profile of the person who runs them. This process starts
# that one with the same parameters, waits for it, and judges the folder; the new process finds the
# folder named in TESTENVIRONMENT_UNIT_PROFILE and runs the suite below.
if (-not $env:TESTENVIRONMENT_UNIT_PROFILE) {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'Helpers/UnitTestGate.ps1')
    $childParameter = @{}
    foreach ($key in $PSBoundParameters.Keys) {
        $value = $PSBoundParameters[$key]
        if ($value -is [switch]) {
            $value = $value.IsPresent
        }
        $childParameter[$key] = $value
    }
    $resultPath = ''
    if ($PassThru) {
        $resultName = 'TestEnvironment-result-{0}.xml' -f [guid]::NewGuid().ToString('N')
        $resultPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath $resultName
    }
    $runParameters = @{
        ScriptPath = $PSCommandPath
        Parameter = $childParameter
        ResultPath = $resultPath
    }
    $profileRun = Invoke-UnitTestInStandInProfile @runParameters

    $parentFailure = [System.Collections.Generic.List[string]]::new()
    if ($profileRun.ExitCode -ne 0) {
        $parentFailure.Add("The unit run failed with exit code $($profileRun.ExitCode); its output is above.")
    }
    $profileFailure = Get-UnitTestProfileFailure -Item $profileRun.ProfileItems -LeftBehind (
        $profileRun.ProfileLeftBehind)
    if ($profileFailure) {
        $parentFailure.Add($profileFailure)
    }
    $output = $null
    if ($resultPath) {
        try {
            if (Test-Path -LiteralPath $resultPath) {
                $output = Import-Clixml -LiteralPath $resultPath
            }
        } catch {
            $parentFailure.Add("The result of the run could not be read: $($_.Exception.Message)")
        } finally {
            $leftBehind = Remove-UnitTestRunFile -LiteralPath $resultPath
        }
        if ($leftBehind) {
            Write-Warning $leftBehind
        }
    }
    if ($parentFailure.Count -gt 0) {
        throw ($parentFailure -join ' ')
    }
    $output
    return
}

# A profile that did not reach this process would leave the tests reading the real one.
if ($HOME -ne $env:TESTENVIRONMENT_UNIT_PROFILE) {
    throw "The run was meant to have its profile in '$env:TESTENVIRONMENT_UNIT_PROFILE', and `$HOME is '$HOME'."
}

# Windows PowerShell 5.1 leaves $PSScriptRoot empty while it binds the defaults of a script run
# with -File, so the default is set here, where it has its value, and not in the param block.
if (-not $PSBoundParameters.ContainsKey('Path')) {
    $Path = Join-Path -Path $PSScriptRoot -ChildPath 'Unit'
}

$repositoryRoot = Split-Path -Path $PSScriptRoot -Parent
$testPath = Convert-Path -LiteralPath $Path
# Each decision this script makes lives in a function there, so UnitTestGate.Tests.ps1 can prove
# that every one of them fails a run it should fail.
. (Join-Path -Path $PSScriptRoot -ChildPath 'Helpers/UnitTestGate.ps1')

Import-Module -Name Pester -RequiredVersion $PesterVersion -DisableNameChecking -ErrorAction Stop

$seed = $ShuffleSeed
if (-not $PSBoundParameters.ContainsKey('ShuffleSeed')) {
    $seed = Get-Random -Minimum 1 -Maximum 2147483647
}

$configurationParameters = @{
    Path = $testPath
    ShuffleSeed = $seed
    Verbosity = $Verbosity
}
if ($TagFilter) {
    $configurationParameters['TagFilter'] = $TagFilter
}

if ($Coverage) {
    $coveragePatterns = @(
        'TestEnvironment.psm1'
        'Core/*.ps1'
        'Public/*.ps1'
        'Providers/*/Private/*.ps1'
        'Providers/*/Public/*.ps1'
        'Providers/*/Initialize.ps1'
    )
    $coveragePaths = Resolve-UnitTestCoveragePath -RepositoryRoot $repositoryRoot -Pattern $coveragePatterns
    $configurationParameters['CoveragePath'] = @($coveragePaths)
    $configurationParameters['MinimumCoverage'] = $MinimumCoverage
}
$configuration = Get-UnitTestConfiguration @configurationParameters

Write-Information "PowerShell $($PSVersionTable.PSVersion), Pester $PesterVersion, shuffle seed $seed"

# Strict mode is inherited by every scope a script calls, so left on here it would be applied
# to the test files as well. They are not run under it anywhere else, and three tests fail under
# it for reasons that have nothing to do with the code they test. Whether a test passes must not
# depend on which script started Pester, so the suite runs in a scope with strict mode off.
#
# The global error preference is the one the module's functions see, and it differs between a
# workflow step and a prompt. It is held at Stop for the run, the stricter value and the one a
# workflow step has, and restored afterwards.
#
# Invoke-UnitTestRun also collects the warnings and errors that reached Invoke-Pester's warning
# and error streams, printing each as it arrives, so the run can fail on them below.
#
# Pester writes the coverage report to a file as well. The figures are read from its result, so the
# file, which has a name of its own for each run, does not outlive the run.
try {
    $run = Invoke-UnitTestRun -ScriptBlock { Invoke-Pester -Configuration $configuration }
} finally {
    if ($Coverage) {
        $leftBehind = Remove-UnitTestRunFile -LiteralPath $configuration.CodeCoverage.OutputPath.Value
        if ($leftBehind) {
            Write-Warning $leftBehind
        }
    }
}
$result = $run.Result

$runFailure = Get-UnitTestRunFailure -Result $result -TestPath $testPath -Seed $seed
if ($runFailure) {
    throw $runFailure
}

Write-Information ([string]::Format([System.Globalization.CultureInfo]::InvariantCulture,
        '{0} passed, {1} skipped, in {2:n0} seconds.',
        $result.PassedCount, $result.SkippedCount, $result.Duration.TotalSeconds))

# Failures of the warnings, the errors, the module's state, the time budget and the coverage floor
# are collected and thrown together after all are reported, so a run that fails one still prints
# every figure it measured. The stand-in profile is judged by the process that started this one.
$failures = [System.Collections.Generic.List[string]]::new()

$warningFailure = Get-UnitTestWarningFailure -Warning $run.Warnings
if ($warningFailure) {
    $failures.Add($warningFailure)
}

$errorFailure = Get-UnitTestErrorFailure -ErrorRecord $run.Errors
if ($errorFailure) {
    $failures.Add($errorFailure)
}

# The module the run ends with is compared with a fresh import, not with a snapshot from before
# the run: the contract suite imports it again with -Force, so the one the run began with may be
# gone. That import would also discard what the files before it left, so the contract suite runs
# the same check just before it, and the two together judge every file whatever the order. A run
# of part of the suite that never imported the module has no state to judge.
$loadedModule = @(Get-Module -Name TestEnvironment)
if ($loadedModule.Count -gt 0) {
    $manifestPath = Join-Path -Path $repositoryRoot -ChildPath 'TestEnvironment.psd1'
    $stateFailure = Get-UnitTestModuleStateCheck -ManifestPath $manifestPath -Module $loadedModule[0]
    if ($stateFailure) {
        $failures.Add($stateFailure)
    }
}

# The standards give a unit suite 30 seconds (TST-47). This suite has more than 8,000 tests and runs
# for minutes, so the budget is measured on CI instead. The figure is Pester's own duration, the
# "in S seconds" line this script prints; the step time the Actions page shows is larger, by the
# import and, with -Coverage, by building the coverage report, so it is not the figure to measure.
# The quality-gate jobs from 2026-12-27 to 2027-01-02 that printed it, with 6,925 to 8,520 tests,
# took 558 to 1,768 seconds, median 992, in 231 PowerShell 7.6 jobs, which also measure coverage,
# and 661 to 1,987, median 1,239, in 232 Windows PowerShell 5.1 jobs. That is 0.079 to 0.210
# seconds a test on 7.6, median 0.129, and 0.090 to 0.249 on 5.1, median 0.156. On each day the
# slowest run took about twice as long as the fastest, so the spread is the runner a job lands on
# and not the suite. The Linux job has the budget of 7.6 and took at most 0.098 seconds a test.
# The suite did get slower as well. The fastest run of a day went from 0.079 seconds a test on
# 2026-12-27 to 0.099 on 2027-01-02. About half of the added time is the suites that run every
# seed step with each read and each write refused. Most of the rest is the suite of the PingOne
# verifier and the contract tests, which parse every shipped file and so grow with the source
# rather than their own count.
# The budget is a time for each test, about that of the slowest run on the edition, times the
# tests that ran, and the run fails a quarter over it. It was 0.18 and 0.20, measured from
# 2026-12-13 to 2026-12-17, and 23 of the 7.6 jobs and 52 of the 5.1 jobs above went over it
# with every test passing. None failed, and the slowest on 5.1 ended just below the limit.
# Before that it was 0.12 and 0.15, and 0.1 on 7.6, from days with no runner as slow as later
# ones. A budget for each test does not need measuring again when tests are added that take
# about as long as the others. Slower ones raise the time for each test, as they did in the days
# above. A failure means a suite slower than the slowest runner has made it. The price is that
# it catches a large slowdown, not every one: on a fast runner the suite can become more than
# twice as slow before a run fails.
# The edition is read here and not through Get-TestRuntime, which the module invariant names as
# the one place that reads it, because this script does not ship and the module is not imported
# until Pester runs. The contract test for that invariant covers shipped code only.
# The tests that ran are the passed and the failed ones, counted from their outcomes as
# Get-UnitTestRunFailure counts them: a skipped test takes no time and earns no budget. What a
# run of part of the suite means for the budget is decided in Get-UnitTestDurationBudget.
$budgetParameters = @{
    Edition = $PSVersionTable.PSEdition
    TestCount = $result.PassedCount + $result.FailedCount
    Partial = $PSBoundParameters.ContainsKey('Path') -or $PSBoundParameters.ContainsKey('TagFilter')
}
if ($PSBoundParameters.ContainsKey('DurationBudget')) {
    $budgetParameters['DurationBudget'] = $DurationBudget
}
$budget = Get-UnitTestDurationBudget @budgetParameters
$verdict = Get-UnitTestDurationVerdict -Seconds ([math]::Round($result.Duration.TotalSeconds)) -Budget $budget
if ($verdict.Warning) {
    Write-Warning $verdict.Warning
}
if ($verdict.Failure) {
    $failures.Add($verdict.Failure)
}

if ($Coverage) {
    $reportParameters = @{
        CodeCoverage = $result.CodeCoverage
        RepositoryRoot = $repositoryRoot
        MinimumCoverage = $MinimumCoverage
    }
    $report = Get-UnitTestCoverageReport @reportParameters
    Write-Information 'Coverage by area, in percent of commands:'
    # Every figure is written with the invariant culture, as the failure messages are: -f takes
    # the current culture and would write 72,42 on a workstation whose decimal separator is a comma.
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    foreach ($area in $report.Areas) {
        Write-Information ([string]::Format($invariant, '  {0,-22} {1,6:n1}  of {2,5} commands',
                $area.Area, (100 * $area.Executed / $area.Total), $area.Total))
    }
    Write-Information "Coverage of the module: $($report.Percent) percent of $($report.Analyzed) commands. The minimum is $MinimumCoverage."
    if ($report.Failure) {
        $failures.Add($report.Failure)
    }
}

if ($failures.Count -gt 0) {
    throw ($failures -join ' ')
}
if ($PassThru) {
    $result
}
