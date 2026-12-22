function Invoke-UnitTestUnderStop {
    <#
    .SYNOPSIS
    Runs a script block with the global error preference held at Stop.

    .DESCRIPTION
    A module's functions read the global $ErrorActionPreference, which is Stop in a workflow step
    and Continue at a prompt. The unit suite runs under Stop in both places, so a result on a
    workstation means what it means in CI. The caller's global preference is restored in finally,
    whether the block returns or throws.

    The block runs in a child scope with strict mode off and a local preference of Stop. Strict
    mode is inherited by every scope a script calls, and the test files are not run under it
    anywhere else; the test files read the local preference, not the global one.

    .PARAMETER ScriptBlock
    The work to run, usually the call to Invoke-Pester. Its output is returned.

    .EXAMPLE
    Invoke-UnitTestUnderStop -ScriptBlock { Invoke-Pester -Configuration $configuration }

    Runs Pester under Stop and returns its result.

    .INPUTS
    None.

    .OUTPUTS
    System.Object. Whatever the script block writes.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock
    )

    $callerErrorPreference = $global:ErrorActionPreference
    try {
        $global:ErrorActionPreference = 'Stop'
        & {
            param([scriptblock]$Work)
            Set-StrictMode -Off
            $ErrorActionPreference = 'Stop'
            & $Work
        } $ScriptBlock
    } finally {
        $global:ErrorActionPreference = $callerErrorPreference
    }
}


function Get-UnitTestRunFailure {
    <#
    .SYNOPSIS
    Gets the reason a Pester run fails the gate, or nothing when it passes.

    .DESCRIPTION
    A run fails when Pester returned nothing, when no test ran, and when its result is not
    Passed. TotalCount is what discovery found, whatever a tag filter left of it, so the tests
    that ran are counted from their outcomes. The result is tested rather than the count of
    failed tests, because a failed BeforeAll or a file that fails discovery fails no test.

    .PARAMETER Result
    The object Invoke-Pester returned with Run.PassThru, or $null when it returned nothing.

    .PARAMETER TestPath
    The file or folder that was run, named in the message.

    .PARAMETER Seed
    The shuffle seed of the run, repeated in the message so the order can be replayed.

    .EXAMPLE
    Get-UnitTestRunFailure -Result $result -TestPath $testPath -Seed $seed

    Returns a message when the run failed, and nothing when it passed.

    .INPUTS
    None.

    .OUTPUTS
    System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$Result,

        [Parameter(Mandatory)]
        [string]$TestPath,

        [Parameter(Mandatory)]
        [int]$Seed
    )

    if ($null -eq $Result -or ($Result.PassedCount + $Result.FailedCount) -eq 0) {
        return "Pester ran no tests from '$TestPath'."
    }

    if ($Result.Result -ne 'Passed') {
        $summary = 'Failed tests: {0}. Failed blocks: {1}. Failed files: {2}.' -f @(
            $Result.FailedCount, $Result.FailedBlocksCount, $Result.FailedContainersCount)
        return "Pester result is '$($Result.Result)'. $summary Repeat the order with -ShuffleSeed $Seed."
    }
}


function Resolve-UnitTestCoveragePath {
    <#
    .SYNOPSIS
    Turns coverage patterns into full paths, failing on one that matches no file.

    .DESCRIPTION
    Pester reports a coverage pattern that matches nothing as zero commands in zero files, and
    the run still passes, so a renamed folder would quietly drop out of the figure. Each
    pattern is joined to the repository root and must match at least one file.

    .PARAMETER RepositoryRoot
    The root folder of the repository.

    .PARAMETER Pattern
    The coverage patterns, relative to the repository root, such as Core/*.ps1.

    .EXAMPLE
    Resolve-UnitTestCoveragePath -RepositoryRoot $repositoryRoot -Pattern 'Core/*.ps1', 'Public/*.ps1'

    Returns the two patterns as full paths, or fails naming the one that matches nothing.

    .INPUTS
    None.

    .OUTPUTS
    System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory)]
        [string[]]$Pattern
    )

    foreach ($item in $Pattern) {
        $fullPattern = Join-Path -Path $RepositoryRoot -ChildPath $item
        if (@(Get-ChildItem -Path $fullPattern -File -ErrorAction SilentlyContinue).Count -eq 0) {
            $exception = [System.IO.FileNotFoundException]::new("The coverage path '$item' matches no file.")
            $category = [System.Management.Automation.ErrorCategory]::ObjectNotFound
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                $exception, 'CoveragePathMatchesNothing', $category, $item)
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
        $fullPattern
    }
}


function Get-UnitTestDurationBudget {
    <#
    .SYNOPSIS
    Gets the time budget of a run, in seconds.

    .DESCRIPTION
    A budget passed with -DurationBudget is used as it is, 0 among them, which turns the check
    off. Otherwise a run of part of the suite has no budget, 0, and a run of the whole suite has
    the number of tests that ran times the time one test may take on the edition, rounded up to
    a whole second: 120 milliseconds on PowerShell 7 and 150 on Windows PowerShell.
    Invoke-UnitTest.ps1 says how those were measured. The budget follows the number of tests so
    that a suite that gains tests does not need a new figure.

    A part of the suite has no budget of its own because the time for a test was measured on
    the whole suite. Pester discovers every file before a tag filter removes anything, and a
    run of one file is mostly the import, so the fixed cost that the whole suite spreads over
    thousands of tests falls on a few and the run would fail a budget of its own size.

    .PARAMETER DurationBudget
    The budget in seconds, when the caller chose one. Leave it out to take the edition's.

    .PARAMETER Edition
    The edition of the running PowerShell, Core or Desktop, as $PSVersionTable.PSEdition says.

    .PARAMETER TestCount
    The number of tests that ran, which is the passed and the failed ones: a skipped test takes
    no time. It is not read when -DurationBudget is passed or -Partial is set.

    .PARAMETER Partial
    The run is of part of the suite, chosen by a path or by tags. It has no budget unless
    -DurationBudget gives one.

    .EXAMPLE
    Get-UnitTestDurationBudget -Edition 'Desktop' -TestCount 4000

    Returns 600.

    .EXAMPLE
    Get-UnitTestDurationBudget -Edition 'Core' -TestCount 405 -Partial

    Returns 0: a run of part of the suite is not judged.

    .INPUTS
    None.

    .OUTPUTS
    System.Int32.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter()]
        [int]$DurationBudget,

        [Parameter(Mandatory)]
        [ValidateSet('Core', 'Desktop')]
        [string]$Edition,

        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int]$TestCount,

        [Parameter()]
        [switch]$Partial
    )

    if ($PSBoundParameters.ContainsKey('DurationBudget')) {
        return $DurationBudget
    }
    if ($Partial) {
        return 0
    }

    # Whole milliseconds, so the product is exact before it is rounded up.
    $millisecondsPerTest = @{ Core = 180; Desktop = 200 }[$Edition]
    [int][math]::Ceiling(([long]$TestCount * $millisecondsPerTest) / 1000)
}


function Get-UnitTestDurationVerdict {
    <#
    .SYNOPSIS
    Judges a run's duration against its budget.

    .DESCRIPTION
    A run over the budget earns a warning, and one more than a quarter over it a failure. A
    budget of 0 judges nothing. Exactly one of Failure and Warning is set when the run is over,
    and neither when it is within the budget.

    .PARAMETER Seconds
    The run's duration in whole seconds, Pester's own figure.

    .PARAMETER Budget
    The budget in seconds, from Get-UnitTestDurationBudget.

    .EXAMPLE
    Get-UnitTestDurationVerdict -Seconds 320 -Budget 300

    Returns a warning: 320 is over 300 but not over 375.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.DurationVerdict. Failure and Warning, each a message or $null.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.DurationVerdict')]
    param(
        [Parameter(Mandatory)]
        [double]$Seconds,

        [Parameter(Mandatory)]
        [int]$Budget
    )

    # Formatted with the invariant culture, so a workstation whose decimal separator is a comma
    # writes the same figures as CI.
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $failure = $null
    $warning = $null
    if ($Budget -gt 0) {
        $limit = $Budget * 1.25
        if ($Seconds -gt $limit) {
            $failure = [string]::Format($invariant,
                'The tests took {0} seconds, more than {1:0.##}, a quarter over the budget of {2}.',
                $Seconds, $limit, $Budget)
        } elseif ($Seconds -gt $Budget) {
            $warning = [string]::Format($invariant,
                'The tests took {0} seconds, over the budget of {1}. The run fails past {2:0.##}.',
                $Seconds, $Budget, $limit)
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.DurationVerdict'
        Failure = $failure
        Warning = $warning
    }
}


function Format-UnitTestListFailure {
    <#
    .SYNOPSIS
    Writes the failure message of a gate that lists what a run let through.

    .DESCRIPTION
    The gates that fail a run for stray output share one shape: a lead that counts the items, the
    first ten of them joined with ' | ', how many more there were, and a sentence on what to do.
    This is the one place that shape is written, so a change to the cap or the separator applies
    to every gate. Returns $null when there are no items.

    .PARAMETER Item
    The items to name, as text.

    .PARAMETER Lead
    The text before the list, with {0} where the count of items goes.

    .PARAMETER Advice
    The sentence after the list, saying what a test does instead.

    .EXAMPLE
    Format-UnitTestListFailure -Item 'a', 'b' -Lead 'Tests wrote {0} thing(s)' -Advice 'Do not.'

    Returns 'Tests wrote 2 thing(s): a | b. Do not.'

    .INPUTS
    None.

    .OUTPUTS
    System.String. The failure message, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Item,

        [Parameter(Mandatory)]
        [string]$Lead,

        [Parameter(Mandatory)]
        [string]$Advice
    )

    if ($Item.Count -eq 0) {
        return $null
    }

    $shown = @($Item | Select-Object -First 10)
    $text = ($Lead -f $Item.Count) + ': ' + ($shown -join ' | ')
    if ($Item.Count -gt 10) {
        $text += " | and $($Item.Count - 10) more"
    }
    $text + '. ' + $Advice
}


function Get-UnitTestWarningFailure {
    <#
    .SYNOPSIS
    Fails a run in which a test wrote a warning that nobody asserted or silenced.

    .DESCRIPTION
    A warning a test writes and does not capture reaches the warning stream of Invoke-Pester, and
    one in a log of hundreds is read by nobody. A test that expects a warning asserts it, with
    -WarningVariable and -WarningAction SilentlyContinue, or silences it; any other warning fails
    the run, so one that nobody expected stands out. Returns the failure message, naming the
    first ten warnings and how many more there were, or $null when there were none.

    .PARAMETER Warning
    The warnings the run wrote: WarningRecord objects, or their messages.

    .EXAMPLE
    Get-UnitTestWarningFailure -Warning $runWarnings

    Returns $null for an empty list, and a message naming the warnings otherwise.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The failure message, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$Warning
    )

    $messages = @($Warning | Where-Object { $null -ne $_ } | ForEach-Object {
            if ($_ -is [System.Management.Automation.WarningRecord]) { $_.Message } else { "$_" }
        })
    $failureParameters = @{
        Item = $messages
        Lead = 'Tests wrote {0} warning(s) that nothing asserted or silenced'
        Advice = 'A test that expects a warning captures it with -WarningVariable and ' +
            '-WarningAction SilentlyContinue together and asserts it; any other call that warns ' +
            'passes -WarningAction SilentlyContinue.'
    }
    Format-UnitTestListFailure @failureParameters
}


function Get-UnitTestErrorFailure {
    <#
    .SYNOPSIS
    Fails a run in which a test let an error record reach the console.

    .DESCRIPTION
    An error a test provokes on purpose and does not capture reaches the error stream of
    Invoke-Pester and is printed in a run that passes, where it reads as a failure and hides a
    stray error printed by another test. A test that expects an error captures it, by merging the
    error stream into its output with 2>&1 or with -ErrorAction SilentlyContinue and
    -ErrorVariable, and asserts it; any other error record fails the run. Returns the failure
    message, naming the first ten errors and how many more there were, or $null when there were
    none.

    .PARAMETER ErrorRecord
    The error records the run let through, or their messages.

    .EXAMPLE
    Get-UnitTestErrorFailure -ErrorRecord $run.Errors

    Returns $null for an empty list, and a message naming the errors otherwise.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The failure message, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$ErrorRecord
    )

    $messages = @($ErrorRecord | Where-Object { $null -ne $_ } | ForEach-Object { "$_" })
    $failureParameters = @{
        Item = $messages
        Lead = 'Tests let {0} error record(s) reach the console'
        Advice = 'A test that provokes an error captures it, with 2>&1 or with -ErrorAction ' +
            'SilentlyContinue and -ErrorVariable, and asserts it.'
    }
    Format-UnitTestListFailure @failureParameters
}


function Get-UnitTestProfileFailure {
    <#
    .SYNOPSIS
    Fails a run in which a test wrote into the folder that stood in for $HOME.

    .DESCRIPTION
    Invoke-UnitTestRun points $HOME at an empty folder for the run, so a suite that reaches the
    credential folder without stubbing Get-TestCredentialRoot creates it there and not in the
    profile of the person who runs the tests. Anything in that folder after the run means a test
    reached the profile, which on a workstation would have read or written that person's
    credential records. A folder that could not be removed afterwards is named too, because it
    holds what a test left there and is not cleaned up by anything else. Returns the failure
    message, or $null when the folder stayed empty and was removed.

    .PARAMETER Item
    The paths the run left in the stand-in profile, relative to it.

    .PARAMETER LeftBehind
    The path of the stand-in profile when it could not be removed, from the run's
    ProfileLeftBehind. Empty when it was removed.

    .EXAMPLE
    Get-UnitTestProfileFailure -Item $run.ProfileItems

    Returns $null for an empty list, and a message naming the items otherwise.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The failure message, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$Item,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$LeftBehind
    )

    $paths = @($Item | Where-Object { -not [string]::IsNullOrEmpty($_) })
    $failureParameters = @{
        Item = $paths
        Lead = 'Tests wrote {0} item(s) into the profile folder that stood in for $HOME'
        Advice = 'A suite that reaches the credential folder stubs Get-TestCredentialRoot with a ' +
            'folder under TestDrive, so no run reads or writes the credential records in a real profile.'
    }
    $failure = Format-UnitTestListFailure @failureParameters
    if ([string]::IsNullOrEmpty($LeftBehind)) {
        return $failure
    }

    $notRemoved = "The folder that stood in for `$HOME could not be removed and is left at '$LeftBehind'."
    if ($null -eq $failure) {
        return $notRemoved
    }
    "$failure $notRemoved"
}


function Invoke-UnitTestRun {
    <#
    .SYNOPSIS
    Runs the unit tests under Stop and keeps the stray warnings and errors.

    .DESCRIPTION
    Runs the script block through Invoke-UnitTestUnderStop with its warning stream merged into its
    output, so that only a warning that reached the stream is collected: one a test silenced with
    -WarningAction SilentlyContinue never gets there. -WarningVariable is not used for this,
    because it also records the warnings a test silenced. Each warning is written again as it
    arrives, so it is printed beside the test file that wrote it, and kept for
    Get-UnitTestWarningFailure. The error stream is merged the same way: an error record that a
    test did not capture is printed as an information line, with the test file and line that
    wrote it, and kept for Get-UnitTestErrorFailure. It is not written again as an error, which
    under the runner's preference of Stop would end the run at the first one. The block runs
    with warnings on, whatever -WarningAction this call is given; that parameter governs only the
    warnings written again. Everything else the block writes is the result; the last object
    wins, as Invoke-Pester writes one.

    The block runs with $HOME pointed at an empty folder under the temporary path, so no test can
    read or create the credential folder in the profile of the person who runs it: the module
    derives ~/.testenvironment and the legacy folders beside it from $HOME, and a suite that
    forgot to stub Get-TestCredentialRoot once created it on a fresh runner. The profile variables
    of the environment - USERPROFILE and HOME, and HOMEDRIVE and HOMEPATH on Windows - point
    there too, because a new runspace, a job or a child process takes its profile from them and
    not from this session's $HOME; an Invoke-TestParallel worker is such a runspace. All of it is
    put back in finally, whether the block returns or throws, and a variable that was not set
    before is removed again. Whatever the block left in that folder is returned, for
    Get-UnitTestProfileFailure, and the folder is removed; a folder that cannot be removed is
    returned as ProfileLeftBehind rather than raised, so the run's own result or error still
    comes through.

    .PARAMETER ScriptBlock
    The work to run, usually the call to Invoke-Pester.

    .EXAMPLE
    $run = Invoke-UnitTestRun -ScriptBlock { Invoke-Pester -Configuration $configuration }

    Runs Pester; $run.Result is its result, $run.Warnings and $run.Errors the warnings and errors
    its tests let through, and $run.ProfileItems what they left in the stand-in profile.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.UnitTestRun. Result, Warnings as WarningRecord objects, Errors as
    ErrorRecord objects, ProfileItems as paths relative to the stand-in profile, and
    ProfileLeftBehind, the path of that folder when it could not be removed.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.UnitTestRun')]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock
    )

    # Taken into a variable of another name and closed over, because Invoke-UnitTestUnderStop has
    # a parameter named ScriptBlock that the wrapper would otherwise find first.
    $work = $ScriptBlock
    $merged = { & $work 2>&1 3>&1 }.GetNewClosure()

    # The block finds its warning preference in this scope, where -WarningAction on this call has
    # set it. It is turned on for the block, so a warning a test did not silence itself always
    # reaches the stream to be judged, and the caller's value is kept for the warnings written again.
    $writeAction = $WarningPreference
    # Set-Variable, because the analyzer cannot see that the block reads this scope's value.
    Set-Variable -Name 'WarningPreference' -Value 'Continue'

    $warnings = [System.Collections.Generic.List[System.Management.Automation.WarningRecord]]::new()
    $errors = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $profileName = 'TestEnvironment-profile-{0}' -f [guid]::NewGuid().ToString('N')
    $standInProfile = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath $profileName
    $null = New-Item -Path $standInProfile -ItemType Directory -WhatIf:$false
    $callerHome = $HOME
    # A new runspace, a job or a child process reads its profile from these and not from $HOME.
    $profileVariable = [ordered]@{ USERPROFILE = $standInProfile; HOME = $standInProfile }
    $profileRoot = [System.IO.Path]::GetPathRoot($standInProfile)
    if ($profileRoot -match '^[A-Za-z]:\\$') {
        $profileVariable['HOMEDRIVE'] = $profileRoot.TrimEnd('\')
        $profileVariable['HOMEPATH'] = $standInProfile.Substring($profileRoot.Length - 1)
    }
    $callerVariable = @{}
    foreach ($name in $profileVariable.Keys) {
        # $null when it is not set, and setting $null removes it again.
        $callerVariable[$name] = [System.Environment]::GetEnvironmentVariable($name)
    }
    $output = @()
    try {
        # $HOME is read-only, and -Force is what lets a script give it another value. It is set
        # in the global scope, where the module's functions read it.
        Set-Variable -Name 'HOME' -Value $standInProfile -Scope Global -Force -WhatIf:$false
        foreach ($name in $profileVariable.Keys) {
            [System.Environment]::SetEnvironmentVariable($name, $profileVariable[$name])
        }
        # Streamed, so each record is written as it arrives; anything else passes on to $output.
        $output = @(Invoke-UnitTestUnderStop -ScriptBlock $merged | ForEach-Object {
                if ($_ -is [System.Management.Automation.WarningRecord]) {
                    $warnings.Add($_)
                    Write-Warning -Message $_.Message -WarningAction $writeAction
                } elseif ($_ -is [System.Management.Automation.ErrorRecord]) {
                    $errors.Add($_)
                    $source = @("$($_.ScriptStackTrace)" -split '\r?\n' |
                            Where-Object { $_ -like '*.Tests.ps1: line *' } | Select-Object -First 1)
                    $where = ''
                    if ($source.Count -gt 0) {
                        $where = " ($($source[0] -replace '^at [^,]*, ', ''))"
                    }
                    Write-Information -MessageData "ERROR: $_$where"
                } else {
                    $_
                }
            })
    } finally {
        Set-Variable -Name 'HOME' -Value $callerHome -Scope Global -Force -WhatIf:$false
        foreach ($name in $callerVariable.Keys) {
            [System.Environment]::SetEnvironmentVariable($name, $callerVariable[$name])
        }
        $profileItems = @(Get-ChildItem -LiteralPath $standInProfile -Recurse -Force -Name |
                ForEach-Object { $_ -replace '\\', '/' } | Sort-Object)
        # The folder's removal is cleanup: an error from it here would replace the block's own
        # error or result, so it is reported as a folder left behind instead.
        $profileLeftBehind = $null
        try {
            Remove-Item -LiteralPath $standInProfile -Recurse -Force -WhatIf:$false -ErrorAction Stop
        } catch {
            $profileLeftBehind = $standInProfile
        }
    }
    $result = $null
    if ($output.Count -gt 0) {
        $result = $output[-1]
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.UnitTestRun'
        Result = $result
        Warnings = $warnings.ToArray()
        Errors = $errors.ToArray()
        ProfileItems = $profileItems
        ProfileLeftBehind = $profileLeftBehind
    }
}


function Get-UnitTestCoverageArea {
    <#
    .SYNOPSIS
    Names the area of the module a file belongs to, for the coverage report.

    .DESCRIPTION
    A file under Providers belongs to its provider, a file directly in the repository root to
    the root module, and any other file to its top folder, such as Core or Public. One figure for
    the module hides an area far below the rest, so the coverage is listed by area.

    .PARAMETER RepositoryRoot
    The root folder of the repository.

    .PARAMETER File
    The full path of a file under the repository root, with either kind of separator.

    .EXAMPLE
    Get-UnitTestCoverageArea -RepositoryRoot 'C:\repo' -File 'C:\repo\Providers\Okta\Private\Get-OktaUser.ps1'

    Returns Providers/Okta.

    .INPUTS
    None.

    .OUTPUTS
    System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory)]
        [string]$File
    )

    $relative = $File.Substring($RepositoryRoot.Length).TrimStart('\', '/') -replace '\\', '/'
    $parts = @($relative -split '/')
    if ($parts[0] -eq 'Providers' -and $parts.Count -gt 1) {
        return 'Providers/' + $parts[1]
    }
    if ($parts.Count -eq 1) {
        return 'Root module'
    }
    $parts[0]
}


function Get-UnitTestCoverageReport {
    <#
    .SYNOPSIS
    Summarises a run's command coverage by area and against the floor.

    .DESCRIPTION
    Counts the executed and missed commands of each area, rounds the module's coverage to two
    places, and sets Failure when it is below the floor. Coverage that analysed no commands is a
    terminating error rather than a figure, because zero commands means the coverage paths
    matched nothing Pester could read, and the floor would pass or fail by accident.

    .PARAMETER CodeCoverage
    The CodeCoverage property of the Pester result.

    .PARAMETER RepositoryRoot
    The root folder of the repository, for naming each file's area.

    .PARAMETER MinimumCoverage
    The lowest coverage, in percent of commands, that passes.

    .EXAMPLE
    $coverage = $result.CodeCoverage
    Get-UnitTestCoverageReport -CodeCoverage $coverage -RepositoryRoot $repositoryRoot -MinimumCoverage 72

    Returns the coverage of each area, the module's figure, and a failure message below 72 percent.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.CoverageReport. Areas (one object per area, sorted by name, with Area,
    Executed and Total), Analyzed, Percent and Failure.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.CoverageReport')]
    param(
        [Parameter(Mandatory)]
        [object]$CodeCoverage,

        [Parameter(Mandatory)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory)]
        [double]$MinimumCoverage
    )

    $analyzed = $CodeCoverage.CommandsAnalyzedCount
    if ($analyzed -eq 0) {
        $exception = [System.InvalidOperationException]::new('Coverage analysed no commands, so the figure means nothing.')
        $category = [System.Management.Automation.ErrorCategory]::InvalidResult
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            $exception, 'CoverageAnalysedNothing', $category, $null)
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $counts = @{}
    foreach ($kind in 'CommandsExecuted', 'CommandsMissed') {
        foreach ($command in @($CodeCoverage.$kind)) {
            $area = Get-UnitTestCoverageArea -RepositoryRoot $RepositoryRoot -File $command.File
            if (-not $counts.ContainsKey($area)) {
                $counts[$area] = @{ CommandsExecuted = 0; CommandsMissed = 0 }
            }
            $counts[$area][$kind]++
        }
    }
    $areas = foreach ($area in ($counts.Keys | Sort-Object)) {
        $executed = $counts[$area]['CommandsExecuted']
        [PSCustomObject]@{
            Area = $area
            Executed = $executed
            Total = $executed + $counts[$area]['CommandsMissed']
        }
    }

    $percent = [math]::Round($CodeCoverage.CoveragePercent, 2)
    $failure = $null
    if ($percent -lt $MinimumCoverage) {
        $failure = "Code coverage is $percent percent. The minimum is $MinimumCoverage."
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.CoverageReport'
        Areas = @($areas)
        Analyzed = $analyzed
        Percent = $percent
        Failure = $failure
    }
}
