#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Tests/Invoke-UnitTest.ps1 decides whether both test jobs of the quality gate pass, and each
    of its decisions lives in Tests/Helpers/UnitTestGate.ps1. A check that broke would make CI
    pass when it should fail, and nothing else would notice, so each one is proved here against
    a fake Pester result: the run it must fail, and the run it must let through.
#>

BeforeAll {
    . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/UnitTestGate.ps1')

    # The members of a Pester.Run the gate reads, and nothing else.
    function Get-FakeRun {
        param(
            [int]$Passed = 1,
            [int]$Failed = 0,
            [string]$Outcome = 'Passed',
            [int]$FailedBlocks = 0,
            [int]$FailedContainers = 0
        )
        [PSCustomObject]@{
            PassedCount = $Passed
            FailedCount = $Failed
            Result = $Outcome
            FailedBlocksCount = $FailedBlocks
            FailedContainersCount = $FailedContainers
        }
    }
}

Describe 'Get-UnitTestRunFailure' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'fails a run for which Pester returned nothing' {
            Get-UnitTestRunFailure -Result $null -TestPath 'Tests/Unit' -Seed 7 |
                Should-Be "Pester ran no tests from 'Tests/Unit'."
        }

        It 'fails a run in which no test passed or failed, whatever discovery found' {
            # A tag filter can leave nothing to run while TotalCount still counts what was discovered.
            $run = Get-FakeRun -Passed 0 -Failed 0
            $run | Add-Member -NotePropertyName TotalCount -NotePropertyValue 3800

            Get-UnitTestRunFailure -Result $run -TestPath 'Tests/Unit' -Seed 7 |
                Should-Be "Pester ran no tests from 'Tests/Unit'."
        }

        It 'fails a run whose result is Failed although no test failed, as a failed <What> leaves it' -ForEach @(
            @{ What = 'BeforeAll'; Blocks = 1; Containers = 0 }
            @{ What = 'discovery'; Blocks = 0; Containers = 1 }
        ) {
            $run = Get-FakeRun -Passed 10 -Failed 0 -Outcome 'Failed' -FailedBlocks $Blocks -FailedContainers $Containers

            $message = Get-UnitTestRunFailure -Result $run -TestPath 'Tests/Unit' -Seed 1234

            $message | Should-BeLikeString "Pester result is 'Failed'.*"
            $message | Should-BeLikeString "*Failed blocks: $Blocks. Failed files: $Containers.*"
            $message | Should-BeLikeString '*-ShuffleSeed 1234.'
        }

        It 'fails a run with failed tests and names how many' {
            $message = Get-UnitTestRunFailure -Result (Get-FakeRun -Passed 5 -Failed 2 -Outcome 'Failed') -TestPath 'x' -Seed 1

            $message | Should-BeLikeString '*Failed tests: 2.*'
        }

        It 'lets a passed run through' {
            Get-UnitTestRunFailure -Result (Get-FakeRun -Passed 5) -TestPath 'x' -Seed 1 | Should-BeNull
        }
    }
}

Describe 'Resolve-UnitTestCoveragePath' -Tag 'Unit', 'Gate' {

    BeforeAll {
        $script:Root = Join-Path -Path $TestDrive -ChildPath 'repo'
        $null = New-Item -Path (Join-Path -Path $script:Root -ChildPath 'Core') -ItemType Directory -Force
        Set-Content -LiteralPath (Join-Path -Path $script:Root -ChildPath 'Core/A.ps1') -Value '1' -Encoding ascii
    }

    Context 'Core Functionality' {

        It 'returns each pattern joined to the root when it matches a file' {
            $paths = @(Resolve-UnitTestCoveragePath -RepositoryRoot $script:Root -Pattern 'Core/*.ps1')

            $paths | Should-BeCollection -Count 1
            $paths[0] | Should-Be (Join-Path -Path $script:Root -ChildPath 'Core/*.ps1')
        }
    }

    Context 'Error Handling' {

        It 'fails on a pattern that matches no file, and names it' {
            { Resolve-UnitTestCoveragePath -RepositoryRoot $script:Root -Pattern 'Core/*.ps1', 'Classes/*.ps1' } |
                Should-Throw -FullyQualifiedErrorId 'CoveragePathMatchesNothing,*' -ExceptionMessage "*'Classes/*.ps1'*"
        }
    }
}

Describe 'Get-UnitTestDurationBudget' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'gives <Expected> seconds for <TestCount> tests on <Edition> when no budget is passed' -ForEach @(
            @{ Edition = 'Core'; TestCount = 4248; Expected = 765 }
            @{ Edition = 'Desktop'; TestCount = 4248; Expected = 850 }
            # An exact product is not rounded up a second.
            @{ Edition = 'Core'; TestCount = 3000; Expected = 540 }
            @{ Edition = 'Desktop'; TestCount = 3000; Expected = 600 }
            # A part of a second counts as a whole one, so a run of one test still has a budget.
            @{ Edition = 'Core'; TestCount = 1; Expected = 1 }
            @{ Edition = 'Desktop'; TestCount = 7; Expected = 2 }
        ) {
            Get-UnitTestDurationBudget -Edition $Edition -TestCount $TestCount | Should-Be $Expected
        }

        It 'gives a larger budget to a larger suite' {
            $smaller = Get-UnitTestDurationBudget -Edition 'Core' -TestCount 4000
            $larger = Get-UnitTestDurationBudget -Edition 'Core' -TestCount 5000

            $smaller | Should-Be 720
            $larger | Should-Be 900
        }

        It 'gives a run of part of the suite no budget on <Edition>' -ForEach @(
            @{ Edition = 'Core' }
            @{ Edition = 'Desktop' }
        ) {
            # 405 tests in 85 seconds is what a tag-filtered run measured: discovery of the whole
            # suite falls on a tenth of its tests, and a budget of its own size would be 49.
            Get-UnitTestDurationBudget -Edition $Edition -TestCount 405 -Partial | Should-Be 0
        }

        It 'judges a run of part of the suite against a passed budget of <Budget>' -ForEach @(
            @{ Budget = 0 }
            @{ Budget = 42 }
        ) {
            foreach ($edition in 'Core', 'Desktop') {
                Get-UnitTestDurationBudget -DurationBudget $Budget -Edition $edition -TestCount 405 -Partial |
                    Should-Be $Budget
            }
        }

        It 'gives the whole suite its budget when -Partial is passed as false' {
            Get-UnitTestDurationBudget -Edition 'Core' -TestCount 4248 -Partial:$false | Should-Be 765
        }

        It 'uses a passed budget of <Budget> over the edition''s' -ForEach @(
            # 0 turns the check off, so it must not fall back to the edition's budget.
            @{ Budget = 0 }
            @{ Budget = 42 }
        ) {
            foreach ($edition in 'Core', 'Desktop') {
                Get-UnitTestDurationBudget -DurationBudget $Budget -Edition $edition -TestCount 4248 |
                    Should-Be $Budget
            }
        }
    }
}

Describe 'Get-UnitTestDurationVerdict' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'judges <Seconds> seconds against 300 as <Judged>' -ForEach @(
            @{ Seconds = 300; Judged = 'within'; IsWarning = $false; IsFailure = $false }
            @{ Seconds = 301; Judged = 'a warning'; IsWarning = $true; IsFailure = $false }
            @{ Seconds = 375; Judged = 'a warning'; IsWarning = $true; IsFailure = $false }
            @{ Seconds = 376; Judged = 'a failure'; IsWarning = $false; IsFailure = $true }
        ) {
            $verdict = Get-UnitTestDurationVerdict -Seconds $Seconds -Budget 300

            $verdict | Should-HaveType 'TestEnvironment.Tests.DurationVerdict'
            [bool]$verdict.Warning | Should-Be $IsWarning
            [bool]$verdict.Failure | Should-Be $IsFailure
        }

        It 'names the figures in a failure' {
            (Get-UnitTestDurationVerdict -Seconds 400 -Budget 300).Failure |
                Should-Be 'The tests took 400 seconds, more than 375, a quarter over the budget of 300.'
        }

        It 'writes its figures the same way whatever the current culture' {
            $thread = [System.Threading.Thread]::CurrentThread
            $savedCulture = $thread.CurrentCulture
            try {
                # German writes 1.25 as 1,25.
                $thread.CurrentCulture = [System.Globalization.CultureInfo]::new('de-DE')
                $verdict = Get-UnitTestDurationVerdict -Seconds 2 -Budget 1
            } finally {
                $thread.CurrentCulture = $savedCulture
            }

            $verdict.Failure | Should-Be 'The tests took 2 seconds, more than 1.25, a quarter over the budget of 1.'
        }

        It 'judges nothing with a budget of 0' {
            $verdict = Get-UnitTestDurationVerdict -Seconds 100000 -Budget 0

            $verdict.Warning | Should-BeNull
            $verdict.Failure | Should-BeNull
        }
    }
}

Describe 'Format-UnitTestListFailure' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'returns nothing when there are no items' {
            Format-UnitTestListFailure -Item @() -Lead 'Tests wrote {0} thing(s)' -Advice 'Do not.' |
                Should-BeNull
        }

        It 'counts the items in the lead, joins them and ends with the advice' {
            $failure = Format-UnitTestListFailure -Item 'a', 'b' -Lead 'Tests wrote {0} thing(s)' -Advice 'Do not.'

            $failure | Should-Be 'Tests wrote 2 thing(s): a | b. Do not.'
        }

        It 'counts and names an item with no text' {
            $failure = Format-UnitTestListFailure -Item '', 'b' -Lead 'Tests wrote {0} thing(s)' -Advice 'Do not.'

            $failure | Should-Be 'Tests wrote 2 thing(s): (no message) | b. Do not.'
        }

        It 'names the first ten and how many more there were' {
            $items = 1..12 | ForEach-Object { "item $_" }

            $failure = Format-UnitTestListFailure -Item $items -Lead 'Tests wrote {0} thing(s)' -Advice 'Do not.'

            $failure | Should-BeLikeString 'Tests wrote 12 thing(s): item 1 | *item 10 | and 2 more. Do not.'
            $failure | Should-NotBeLikeString '*item 11*'
        }
    }
}

Describe 'Get-UnitTestWarningFailure' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'lets a run with no warnings through' {
            Get-UnitTestWarningFailure -Warning @() | Should-BeNull
        }

        It 'fails a run whose only warning has no message, rather than ending with an error' {
            $record = [System.Management.Automation.WarningRecord]::new('')

            $failure = Get-UnitTestWarningFailure -Warning @($record) -ErrorAction Stop

            $failure | Should-BeLikeString 'Tests wrote 1 warning(s) that nothing asserted or silenced: (no message).*'
        }

        It 'fails a run with one warning record, and names it' {
            $record = [System.Management.Automation.WarningRecord]::new('Manager not found')

            $failure = Get-UnitTestWarningFailure -Warning @($record)

            $failure | Should-BeLikeString 'Tests wrote 1 warning(s) that nothing asserted or silenced: Manager not found. A test that expects a warning captures it with -WarningVariable and -WarningAction SilentlyContinue together*'
        }

        It 'names the first ten of more warnings and counts the rest' {
            $warnings = @(1..12 | ForEach-Object { "warning $_" })

            $failure = Get-UnitTestWarningFailure -Warning $warnings

            $failure | Should-BeLikeString 'Tests wrote 12 warning(s)*warning 10 | and 2 more.*'
            $failure | Should-NotBeLikeString '*warning 11*'
        }
    }
}

Describe 'Get-UnitTestErrorFailure' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'lets a run with no error records through' {
            Get-UnitTestErrorFailure -ErrorRecord @() | Should-BeNull
        }

        It 'fails a run with one error record, and names it' {
            $exception = [System.InvalidOperationException]::new('record already exists')
            $record = [System.Management.Automation.ErrorRecord]::new(
                $exception, 'Probe', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)

            $failure = Get-UnitTestErrorFailure -ErrorRecord @($record)

            $failure | Should-BeLikeString 'Tests let 1 error record(s) reach the console: record already exists. A test that provokes an error captures it, with 2>&1 or with -ErrorAction SilentlyContinue and -ErrorVariable*'
        }

        It 'names the first ten of more errors and counts the rest' {
            $records = @(1..12 | ForEach-Object { "error $_" })

            $failure = Get-UnitTestErrorFailure -ErrorRecord $records

            $failure | Should-BeLikeString 'Tests let 12 error record(s)*error 10 | and 2 more.*'
            $failure | Should-NotBeLikeString '*error 11*'
        }
    }
}

Describe 'Get-UnitTestProfileFailure' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'lets a run that left the stand-in profile empty through' {
            Get-UnitTestProfileFailure -Item @() | Should-BeNull
        }

        It 'fails a run that wrote into the stand-in profile, and names what it left' {
            $failure = Get-UnitTestProfileFailure -Item '.testenvironment', '.testenvironment/x.json'

            $expected = 'Tests wrote 2 item(s) into the profile folder that stood in for $HOME: ' +
                '.testenvironment | .testenvironment/x.json. A suite that reaches the credential folder ' +
                'stubs Get-TestCredentialRoot*'
            $failure | Should-BeLikeString $expected
        }

        It 'names the first ten of more items and counts the rest' {
            $failure = Get-UnitTestProfileFailure -Item @(1..12 | ForEach-Object { "item$_" })

            $failure | Should-BeLikeString '*item10 | and 2 more.*'
            $failure | Should-NotBeLikeString '*item11*'
        }

        It 'names a stand-in profile that could not be removed, with or without items' {
            $left = 'C:\Temp\TestEnvironment-profile-x'

            $alone = Get-UnitTestProfileFailure -Item @() -LeftBehind $left
            $withItems = Get-UnitTestProfileFailure -Item 'locked.txt' -LeftBehind $left

            $alone | Should-Be "The folder that stood in for `$HOME could not be removed and is left at '$left'."
            $withItems | Should-BeLikeString "Tests wrote 1 item(s)*: locked.txt. *could not be removed*"
            $withItems | Should-BeLikeString "*is left at '$left'."
        }
    }
}

Describe 'Invoke-UnitTestRun' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'keeps the warning that reached the stream, not the silenced one, and returns the result' {
            $run = Invoke-UnitTestRun -WarningAction SilentlyContinue -ScriptBlock {
                Write-Warning 'loose'
                Write-Warning 'silenced' -WarningAction SilentlyContinue
                [PSCustomObject]@{ Name = 'result' }
            }

            $run | Should-HaveType 'TestEnvironment.Tests.UnitTestRun'
            $run.Result.Name | Should-Be 'result'
            @($run.Warnings) | Should-BeCollection -Count 1
            @($run.Warnings)[0].Message | Should-Be 'loose'
        }

        It 'writes each kept warning again, for the log' {
            $null = Invoke-UnitTestRun -WarningVariable written -WarningAction SilentlyContinue -ScriptBlock {
                Write-Warning 'loose'
                1
            }

            @($written) | Should-BeCollection -Count 1
            "$(@($written)[0])" | Should-Be 'loose'
        }

        It 'runs the block under Stop and reads the variables of its caller' {
            $expected = 'from the caller'

            $run = Invoke-UnitTestRun -ScriptBlock { "$global:ErrorActionPreference $expected" }

            $run.Result | Should-Be 'Stop from the caller'
            @($run.Warnings) | Should-BeCollection -Count 0
            @($run.Errors) | Should-BeCollection -Count 0
        }

        It 'keeps the error that reached the stream, not the silenced or captured one, and goes on' {
            $run = Invoke-UnitTestRun -InformationAction SilentlyContinue -ScriptBlock {
                Write-Error 'loose' -ErrorAction Continue
                Write-Error 'silenced' -ErrorAction SilentlyContinue
                $null = Write-Error 'captured' -ErrorAction Continue 2>&1
                'result'
            }

            $run.Result | Should-Be 'result'
            @($run.Errors) | Should-BeCollection -Count 1
            "$(@($run.Errors)[0])" | Should-Be 'loose'
        }

        It 'prints each kept error as an information line naming the test file that wrote it' {
            $null = Invoke-UnitTestRun -InformationVariable printed -InformationAction SilentlyContinue -ScriptBlock {
                Write-Error 'loose' -ErrorAction Continue
                1
            }

            @($printed) | Should-BeCollection -Count 1
            "$(@($printed)[0])" | Should-BeLikeString 'ERROR: loose (*UnitTestGate.Tests.ps1: line *)'
        }
    }
}

Describe 'Invoke-UnitTestInStandInProfile' -Tag 'Unit', 'Gate' {

    BeforeAll {
        # The script the new process runs. It reports what it sees as its profile, in itself, in a
        # runspace it opens and in the module, into a file outside the stand-in, leaves what it is
        # asked to in its profile, and fails when it is asked to.
        $script:ProbeScript = Join-Path -Path $TestDrive -ChildPath 'Probe.ps1'
        $probe = @'
param([string]$ReportPath, [string[]]$Leave, [switch]$Fail, [string]$ManifestPath)
$shell = [powershell]::Create()
try {
    $workerHome = @($shell.AddScript('$HOME').Invoke())[0]
} finally {
    $shell.Dispose()
}
$moduleHome = $null
if ($ManifestPath) {
    $module = Import-Module -Name $ManifestPath -PassThru
    $moduleHome = & $module { Get-TestProfileFolder }
}
foreach ($item in $Leave) {
    $null = New-Item -Path (Join-Path -Path $HOME -ChildPath $item) -ItemType Directory -Force
}
[PSCustomObject]@{
    Home = $HOME
    Worker = $workerHome
    Module = $moduleHome
    Marker = $env:TESTENVIRONMENT_UNIT_PROFILE
    Location = (Get-Location).ProviderPath
    LocalAppData = [System.Environment]::GetFolderPath('LocalApplicationData')
    Leave = @($Leave)
} | Export-Clixml -LiteralPath $ReportPath
'result from the probe'
if ($Fail) {
    # Ends the process with a code of its own and without an error record to print.
    [System.Environment]::Exit(4)
}
'@
        Set-Content -LiteralPath $script:ProbeScript -Value $probe -Encoding ascii
    }

    Context 'Core Functionality' {

        It 'gives the process, its runspaces and the module the stand-in as their profile' {
            $repositoryRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
            $report = Join-Path -Path $TestDrive -ChildPath 'report-home.xml'
            $parameters = @{
                ReportPath = $report
                ManifestPath = Join-Path -Path $repositoryRoot -ChildPath 'TestEnvironment.psd1'
            }

            $run = Invoke-UnitTestInStandInProfile -ScriptPath $script:ProbeScript -Parameter $parameters
            $seen = Import-Clixml -LiteralPath $report

            $run.ExitCode | Should-Be 0
            $seen.Home | Should-Be $run.StandInProfile
            $seen.Worker | Should-Be $run.StandInProfile
            $seen.Module | Should-Be $run.StandInProfile
            $seen.Marker | Should-Be $run.StandInProfile
            Test-Path -LiteralPath $run.StandInProfile | Should-BeFalse
        }

        It 'resolves the local application data folder inside the stand-in on Windows' -Skip:(
            $PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
            # Windows PowerShell answers an empty path for a known folder that does not exist, and
            # a path built on it loses its root.
            $report = Join-Path -Path $TestDrive -ChildPath 'report-appdata.xml'

            $run = Invoke-UnitTestInStandInProfile -ScriptPath $script:ProbeScript -Parameter @{
                ReportPath = $report
            }
            $seen = Import-Clixml -LiteralPath $report

            $run.ExitCode | Should-Be 0
            $run.ProfileItems | Should-BeNull
            $seen.LocalAppData | Should-Be (Join-Path -Path $run.StandInProfile -ChildPath 'AppData\Local')
        }

        It 'starts the process in the location of the caller, not in its working directory' {
            # The process's own working directory stays where it was; only the location moves.
            $location = Join-Path -Path $TestDrive -ChildPath 'here'
            $null = New-Item -Path $location -ItemType Directory -Force
            $report = Join-Path -Path $TestDrive -ChildPath 'report-location.xml'

            Push-Location -LiteralPath $location
            try {
                $run = Invoke-UnitTestInStandInProfile -ScriptPath $script:ProbeScript -Parameter @{
                    ReportPath = $report
                }
            } finally {
                Pop-Location
            }
            $seen = Import-Clixml -LiteralPath $report

            $run.ExitCode | Should-Be 0
            $seen.Location | Should-Be (Convert-Path -LiteralPath $location)
        }

        It 'changes neither $HOME nor the environment of the process that calls it' {
            $names = @('USERPROFILE', 'HOME', 'HOMEDRIVE', 'HOMEPATH', 'TESTENVIRONMENT_UNIT_PROFILE')
            $before = @{}
            foreach ($name in $names) {
                $before[$name] = [System.Environment]::GetEnvironmentVariable($name)
            }
            $callerHome = $HOME
            $report = Join-Path -Path $TestDrive -ChildPath 'report-caller.xml'

            $parameters = @{ ReportPath = $report }
            $null = Invoke-UnitTestInStandInProfile -ScriptPath $script:ProbeScript -Parameter $parameters

            $HOME | Should-Be $callerHome
            foreach ($name in $names) {
                [System.Environment]::GetEnvironmentVariable($name) | Should-Be $before[$name] -Because $name
            }
        }

        It 'passes an array, and reports what the tests left in the profile and the output' {
            $report = Join-Path -Path $TestDrive -ChildPath 'report-left.xml'
            $resultPath = Join-Path -Path $TestDrive -ChildPath 'result.xml'
            # PowerShell writes its own files under AppData or .cache of the new profile; those are
            # passed over, and a folder of the tests' own beside them is not.
            $parameters = @{
                ReportPath = $report
                Leave = @('.testenvironment', 'AppData/Local/Left', 'other')
            }

            $runParameters = @{ ScriptPath = $script:ProbeScript; Parameter = $parameters; ResultPath = $resultPath }
            $run = Invoke-UnitTestInStandInProfile @runParameters

            $run.ExitCode | Should-Be 0
            @($run.ProfileItems) | Should-BeCollection -Count 3
            @($run.ProfileItems)[0] | Should-Be '.testenvironment'
            @($run.ProfileItems)[1] | Should-Be 'AppData/Local/Left'
            @($run.ProfileItems)[2] | Should-Be 'other'
            $run.ProfileLeftBehind | Should-BeNull
            Import-Clixml -LiteralPath $resultPath | Should-Be 'result from the probe'
        }
    }

    Context 'Error Handling' {

        It 'returns a stand-in profile it could not remove, with the exit code' {
            Mock Remove-Item { throw 'the folder is in use' } -ParameterFilter {
                $LiteralPath -like '*TestEnvironment-profile-*'
            }
            $report = Join-Path -Path $TestDrive -ChildPath 'report-locked.xml'

            $parameters = @{ ReportPath = $report; Fail = $true }
            $run = Invoke-UnitTestInStandInProfile -ScriptPath $script:ProbeScript -Parameter $parameters

            try {
                $run.ExitCode | Should-Be 4
                $run.ProfileLeftBehind | Should-Be $run.StandInProfile
                Test-Path -LiteralPath $run.ProfileLeftBehind | Should-BeTrue
            } finally {
                [System.IO.Directory]::Delete($run.StandInProfile, $true)
            }
        }
    }
}

Describe 'Get-UnitTestCoverageArea' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'puts <File> in <Expected>' -ForEach @(
            @{ File = 'C:\repo\Providers\Okta\Private\Get-OktaUser.ps1'; Expected = 'Providers/Okta' }
            @{ File = 'C:\repo\Providers\Okta\Initialize.ps1'; Expected = 'Providers/Okta' }
            @{ File = 'C:\repo\Core\Invoke-TestWebRequest.ps1'; Expected = 'Core' }
            @{ File = 'C:\repo\Public\New-TestEnvironment.ps1'; Expected = 'Public' }
            @{ File = 'C:\repo\TestEnvironment.psm1'; Expected = 'Root module' }
            @{ File = 'C:\repo/Providers/AD/Public/New-ADTestUser.ps1'; Expected = 'Providers/AD' }
        ) {
            Get-UnitTestCoverageArea -RepositoryRoot 'C:\repo' -File $File | Should-Be $Expected
        }
    }
}

Describe 'Get-UnitTestCoverageReport' -Tag 'Unit', 'Gate' {

    BeforeAll {
        $script:Root = 'C:\repo'
        function Get-FakeCoverage {
            param([int]$Analyzed, [double]$Percent, [string[]]$Executed, [string[]]$Missed)
            [PSCustomObject]@{
                CommandsAnalyzedCount = $Analyzed
                CoveragePercent = $Percent
                CommandsExecuted = @(foreach ($file in $Executed) { [PSCustomObject]@{ File = $file } })
                CommandsMissed = @(foreach ($file in $Missed) { [PSCustomObject]@{ File = $file } })
            }
        }
    }

    Context 'Core Functionality' {

        It 'counts each area and sorts the areas by name' {
            $coverage = Get-FakeCoverage -Analyzed 5 -Percent 60 -Executed @(
                'C:\repo\Providers\Okta\Private\A.ps1', 'C:\repo\Core\B.ps1', 'C:\repo\Core\B.ps1'
            ) -Missed @('C:\repo\Providers\Okta\Private\A.ps1', 'C:\repo\Providers\Okta\Public\C.ps1')

            $report = Get-UnitTestCoverageReport -CodeCoverage $coverage -RepositoryRoot $script:Root -MinimumCoverage 50

            $report | Should-HaveType 'TestEnvironment.Tests.CoverageReport'
            $report.Areas | Should-BeCollection -Count 2
            $report.Areas[0].Area | Should-Be 'Core'
            $report.Areas[0].Executed | Should-Be 2
            $report.Areas[0].Total | Should-Be 2
            $report.Areas[1].Area | Should-Be 'Providers/Okta'
            $report.Areas[1].Executed | Should-Be 1
            $report.Areas[1].Total | Should-Be 3
            $report.Analyzed | Should-Be 5
        }

        It 'sets a failure below the floor, judging the figure rounded to two places' {
            $below = Get-FakeCoverage -Analyzed 10 -Percent 71.994 -Executed @('C:\repo\Core\B.ps1') -Missed @()
            $atFloor = Get-FakeCoverage -Analyzed 10 -Percent 71.996 -Executed @('C:\repo\Core\B.ps1') -Missed @()

            (Get-UnitTestCoverageReport -CodeCoverage $below -RepositoryRoot $script:Root -MinimumCoverage 72).Failure |
                Should-Be 'Code coverage is 71.99 percent. The minimum is 72.'
            (Get-UnitTestCoverageReport -CodeCoverage $atFloor -RepositoryRoot $script:Root -MinimumCoverage 72).Failure |
                Should-BeNull
        }
    }

    Context 'Error Handling' {

        It 'fails when coverage analysed no commands' {
            $coverage = Get-FakeCoverage -Analyzed 0 -Percent 100 -Executed @() -Missed @()

            { Get-UnitTestCoverageReport -CodeCoverage $coverage -RepositoryRoot $script:Root -MinimumCoverage 72 } |
                Should-Throw -FullyQualifiedErrorId 'CoverageAnalysedNothing,*'
        }
    }
}

Describe 'Invoke-UnitTestUnderStop' -Tag 'Unit', 'Gate' {

    BeforeEach {
        $script:SavedPreference = $global:ErrorActionPreference
        $global:ErrorActionPreference = 'Continue'
    }

    AfterEach {
        $global:ErrorActionPreference = $script:SavedPreference
    }

    Context 'Core Functionality' {

        It 'holds the global preference at Stop while the block runs, and returns its output' {
            Invoke-UnitTestUnderStop -ScriptBlock { $global:ErrorActionPreference } | Should-Be 'Stop'
        }

        It 'gives the block a preference of Stop when its caller''s own is Continue' {
            # The test files read the nearest local preference, so the caller's must not reach them.
            $seen = & {
                $ErrorActionPreference = 'Continue'
                Invoke-UnitTestUnderStop -ScriptBlock { $ErrorActionPreference }
            }

            $seen | Should-Be 'Stop'
        }

        It 'runs the block with strict mode off when its caller runs under strict mode' {
            # Invoke-UnitTest.ps1 itself runs under strict mode, where reading a variable that was
            # never assigned is an error; the test files must not inherit it.
            $result = & {
                Set-StrictMode -Version Latest
                Invoke-UnitTestUnderStop -ScriptBlock { $null -eq $neverAssignedInThisTest }
            }

            $result | Should-BeTrue
        }

        It 'puts the caller''s global preference back after the block returns' {
            $null = Invoke-UnitTestUnderStop -ScriptBlock { 1 }

            $global:ErrorActionPreference | Should-Be 'Continue'
        }
    }

    Context 'Error Handling' {

        It 'puts the caller''s global preference back after the block throws' {
            { Invoke-UnitTestUnderStop -ScriptBlock { throw 'boom' } } | Should-Throw -ExceptionMessage 'boom'

            $global:ErrorActionPreference | Should-Be 'Continue'
        }
    }
}
