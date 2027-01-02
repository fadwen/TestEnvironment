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


function Get-UnitTestConfiguration {
    <#
    .SYNOPSIS
    Gets the Pester configuration of a unit run.

    .DESCRIPTION
    Runs started side by side on one computer must not share anything, or one fails for what
    another does. So Pester's TestRegistry plugin, which is on by default, is turned off: every run
    makes its keys under the one key HKCU:\Software\Pester, and no test here uses the drive it
    offers. And the coverage report of each run has a file name of its own.

    The order is shuffled with the seed that is given, and Pester returns its result.

    .PARAMETER Path
    The full path of the test file or folder to run.

    .PARAMETER ShuffleSeed
    The seed of the order.

    .PARAMETER Verbosity
    How much Pester writes while it runs.

    .PARAMETER TagFilter
    Runs only the tests that have one of these tags.

    .PARAMETER CoveragePath
    The files to measure coverage of. Coverage is off without it.

    .PARAMETER MinimumCoverage
    The figure that Pester reports the coverage against.

    .EXAMPLE
    Get-UnitTestConfiguration -Path $testPath -ShuffleSeed 1719944540

    Gets the configuration of a run without coverage.

    .INPUTS
    None.

    .OUTPUTS
    PesterConfiguration.
    #>
    [CmdletBinding()]
    [OutputType('PesterConfiguration')]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [int]$ShuffleSeed,

        [Parameter()]
        [string]$Verbosity = 'Normal',

        [Parameter()]
        [string[]]$TagFilter,

        [Parameter()]
        [string[]]$CoveragePath,

        [Parameter()]
        [double]$MinimumCoverage
    )

    $configuration = New-PesterConfiguration
    $configuration.Run.Path = $Path
    $configuration.Run.PassThru = $true
    $configuration.Run.Shuffle = $true
    $configuration.Run.ShuffleSeed = $ShuffleSeed
    $configuration.Output.Verbosity = $Verbosity
    $configuration.TestRegistry.Enabled = $false
    if ($TagFilter) {
        $configuration.Filter.Tag = $TagFilter
    }

    if ($CoveragePath) {
        $reportName = 'TestEnvironment-coverage-{0}.xml' -f [guid]::NewGuid().ToString('N')
        $configuration.CodeCoverage.Enabled = $true
        $configuration.CodeCoverage.Path = $CoveragePath
        $configuration.CodeCoverage.CoveragePercentTarget = $MinimumCoverage
        $configuration.CodeCoverage.OutputPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath $reportName
    }

    $configuration
}


function Remove-UnitTestRunFile {
    <#
    .SYNOPSIS
    Removes a file that a unit run wrote for itself, without failing the run.

    .DESCRIPTION
    The runner writes the coverage report and, with -PassThru, the result of the run to files under
    the temporary path, reads what it needs and removes them. That is cleanup: a file that another
    process holds open, as a virus scanner can, says nothing about the tests, so it is reported and
    not raised, and the verdict and the figures of the run still come through. Returns the message
    to report, or nothing when the file is gone or was never written.

    .PARAMETER LiteralPath
    The path of the file.

    .EXAMPLE
    $leftBehind = Remove-UnitTestRunFile -LiteralPath $reportPath

    Removes the coverage report, and holds a message when it could not be removed.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The message about a file that is left, or nothing.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$LiteralPath
    )

    try {
        if ((Test-Path -LiteralPath $LiteralPath -ErrorAction Stop) -and
            $PSCmdlet.ShouldProcess($LiteralPath, 'Remove file')) {
            Remove-Item -LiteralPath $LiteralPath -Force -ErrorAction Stop
        }
    } catch {
        "The run's own file '$LiteralPath' could not be removed and is left there: $($_.Exception.Message)"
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
    a whole second. CLAUDE.md states that time under Checks, and Invoke-UnitTest.ps1 says how it was
    measured. The budget follows the number of tests, so a suite that gains tests as fast as the
    ones it has does not need a new figure. Slower ones raise the time for a test.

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

    Returns the budget of a run of 4,000 tests on Windows PowerShell.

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

    # Whole milliseconds, so the product is exact before it is rounded up. CLAUDE.md states the two
    # figures too, and a test compares them. No other file repeats them.
    $millisecondsPerTest = @{ Core = 210; Desktop = 250 }[$Edition]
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
    to every gate. An item with no text, such as a warning written with an empty message, is named
    as (no message), so that it is counted and seen. Returns $null when there are no items.

    .PARAMETER Item
    The items to name, as text. An empty string is allowed.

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
        [AllowEmptyString()]
        [string[]]$Item,

        [Parameter(Mandatory)]
        [string]$Lead,

        [Parameter(Mandatory)]
        [string]$Advice
    )

    if ($Item.Count -eq 0) {
        return $null
    }

    $shown = @($Item | Select-Object -First 10 | ForEach-Object {
            if ([string]::IsNullOrEmpty($_)) { '(no message)' } else { $_ }
        })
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
    Invoke-UnitTestInStandInProfile runs the suite in a process whose profile is an empty folder,
    so a suite that reaches the credential folder without stubbing Get-TestCredentialRoot creates
    it there and not in the profile of the person who runs the tests. Anything in that folder after
    the run means a test reached the profile, which on a workstation would have read or written
    that person's credential records. A folder that could not be removed afterwards is named too,
    because it holds what a test left there and is not cleaned up by anything else. Returns the
    failure message, or $null when the folder stayed empty and was removed.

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


function Invoke-UnitTestInStandInProfile {
    <#
    .SYNOPSIS
    Runs a script in a new process whose profile is an empty folder of its own.

    .DESCRIPTION
    Creates a folder under the temporary path and runs the script in a new process of the running
    PowerShell, whose environment names that folder as the profile: USERPROFILE and HOME, and
    HOMEDRIVE, HOMEPATH, LOCALAPPDATA and APPDATA on Windows. On Windows the folder holds the empty
    AppData and Documents folders every profile has, and nothing else. PowerShell takes $HOME from
    those when it starts, and so does every runspace, job and process the script starts in turn, an
    Invoke-TestParallel worker among them, so nothing the script runs can reach the profile of the
    person who runs it. The module derives ~/.testenvironment, which holds that person's credential
    records, from $HOME. Nothing in this process changes: $HOME is not assigned, and the
    environment is changed for the new process only.

    The parameters reach the script serialized, through the environment of the new process, because
    a command line passed to -File cannot carry an array. The new process also finds the folder in
    TESTENVIRONMENT_UNIT_PROFILE, which is how the script tells that it runs in it. When ResultPath
    is given, the new process writes the script's output there as CLIXML. PowerShell's telemetry is
    off in the new process, so that several runs at once do not wait for each other.

    After the process ends, what it left in the folder is listed and the folder is removed. The
    folders PowerShell keeps its own files in under a profile - its startup data and its module
    cache, under AppData on Windows and under .cache, .local/share and .config elsewhere, and the
    folder PowerShellGet makes for installed scripts when it is loaded - are not listed, nor the
    empty folders above them: PowerShell writes there whatever the tests do. Anything else, the
    credential folder first among it, is. The folder's removal is cleanup: a folder that cannot be
    removed is returned as ProfileLeftBehind rather than raised, so the exit code still comes
    through.

    .PARAMETER ScriptPath
    The script to run.

    .PARAMETER Parameter
    The parameters to run it with, as a table. A switch is given as a boolean.

    .PARAMETER ResultPath
    A file, outside the stand-in profile, to write the script's output to. When omitted the output
    is not kept.

    .EXAMPLE
    $run = Invoke-UnitTestInStandInProfile -ScriptPath ./Tests/Invoke-UnitTest.ps1 -Parameter @{ Coverage = $true }

    Runs the unit suite with coverage in a new process; $run.ExitCode says whether it passed.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.StandInProfileRun. ExitCode, StandInProfile, ProfileItems as paths
    relative to the folder, and ProfileLeftBehind, its path when it could not be removed.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.StandInProfileRun')]
    param(
        [Parameter(Mandatory)]
        [string]$ScriptPath,

        [Parameter()]
        [hashtable]$Parameter = @{},

        [Parameter()]
        [string]$ResultPath
    )

    $profileName = 'TestEnvironment-profile-{0}' -f [guid]::NewGuid().ToString('N')
    $standInProfile = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath $profileName
    $null = New-Item -Path $standInProfile -ItemType Directory -WhatIf:$false
    # Windows resolves a profile's known folders under USERPROFILE, and Windows PowerShell answers an
    # empty path for one that does not exist: the SecretStore file path loses its root, and Start-Job
    # fails to find its persistence path. A real profile always has these three.
    $onWindows = $PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows
    $knownFolder = @{}
    if ($onWindows) {
        $knownFolder = [ordered]@{
            LOCALAPPDATA = Join-Path -Path $standInProfile -ChildPath 'AppData\Local'
            APPDATA = Join-Path -Path $standInProfile -ChildPath 'AppData\Roaming'
            Documents = Join-Path -Path $standInProfile -ChildPath 'Documents'
        }
        foreach ($folder in $knownFolder.Values) {
            $null = New-Item -Path $folder -ItemType Directory -Force -WhatIf:$false
        }
    }

    # The script finds its parameters, its path and where to write its output in the environment, so
    # the command line holds no value that would need quoting for the edition that reads it, and the
    # command holds no double quote. -Command and not -EncodedCommand: Windows PowerShell writes the
    # progress and errors of an encoded command as CLIXML when its output is not a console, as it is
    # not in a workflow step, whatever -OutputFormat says.
    $command = @(
        "`$ErrorActionPreference = 'Stop'"
        '$parameters = [System.Management.Automation.PSSerializer]::Deserialize(' +
        '$env:TESTENVIRONMENT_UNIT_PARAMETERS)'
        '$output = & $env:TESTENVIRONMENT_UNIT_SCRIPT @parameters'
        'if ($env:TESTENVIRONMENT_UNIT_RESULT) { $output | Export-Clixml -LiteralPath ' +
        '$env:TESTENVIRONMENT_UNIT_RESULT -Depth 4 }'
    ) -join '; '

    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Process -Id $PID).Path
    $start.Arguments = "-NoProfile -Command `"$command`""
    $start.UseShellExecute = $false
    # A process starts in its parent's working directory, which Set-Location does not change, so a
    # relative path given to the script would otherwise name what is under another folder.
    $start.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
    $variable = $start.EnvironmentVariables
    $variable['USERPROFILE'] = $standInProfile
    $variable['HOME'] = $standInProfile
    $profileRoot = [System.IO.Path]::GetPathRoot($standInProfile)
    if ($profileRoot -match '^[A-Za-z]:\\$') {
        $variable['HOMEDRIVE'] = $profileRoot.TrimEnd('\')
        $variable['HOMEPATH'] = $standInProfile.Substring($profileRoot.Length - 1)
    }
    # The two that also have a variable of their own name the stand-in's folders too, so code that
    # reads the variable rather than asking Windows finds the same place.
    foreach ($name in 'LOCALAPPDATA', 'APPDATA') {
        if ($knownFolder.Contains($name)) {
            $variable[$name] = $knownFolder[$name]
        }
    }
    # PowerShell 7 makes a telemetry ID in a profile that has none, under a mutex that every process
    # of the user shares. The stand-in never has one, so runs side by side waited for each other, and
    # one that never ended kept every later run from starting. With telemetry off no ID is made.
    $variable['POWERSHELL_TELEMETRY_OPTOUT'] = '1'
    $variable['TESTENVIRONMENT_UNIT_PROFILE'] = $standInProfile
    $variable['TESTENVIRONMENT_UNIT_SCRIPT'] = $ScriptPath
    $serialized = [System.Management.Automation.PSSerializer]::Serialize($Parameter)
    $variable['TESTENVIRONMENT_UNIT_PARAMETERS'] = $serialized
    $variable['TESTENVIRONMENT_UNIT_RESULT'] = $ResultPath

    $process = $null
    try {
        $process = [System.Diagnostics.Process]::Start($start)
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    } finally {
        if ($null -ne $process) {
            $process.Dispose()
        }
        $hostFolder = @(
            'AppData/Local/Microsoft/PowerShell'
            'AppData/Local/Microsoft/Windows/PowerShell'
            'AppData/Roaming/Microsoft/Windows/PowerShell'
            # PowerShellGet creates its folder for installed scripts when it is loaded, which a mock
            # of Install-Module does to read the command's parameters.
            'Documents/PowerShell/Scripts/InstalledScriptInfos'
            'Documents/WindowsPowerShell/Scripts/InstalledScriptInfos'
            '.cache/powershell'
            '.local/share/powershell'
            '.config/powershell'
        )
        $profileItems = @(foreach ($item in @(Get-ChildItem -LiteralPath $standInProfile -Recurse -Force)) {
                $relative = $item.FullName.Substring($standInProfile.Length + 1) -replace '\\', '/'
                $isHostFile = @($hostFolder | Where-Object {
                        $relative -eq $_ -or $relative.StartsWith("$_/") -or
                        ($item.PSIsContainer -and $_.StartsWith("$relative/"))
                    }).Count -gt 0
                if (-not $isHostFile) {
                    $relative
                }
            }) | Sort-Object
        $profileItems = @($profileItems)
        $profileLeftBehind = $null
        try {
            Remove-Item -LiteralPath $standInProfile -Recurse -Force -WhatIf:$false -ErrorAction Stop
        } catch {
            $profileLeftBehind = $standInProfile
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.StandInProfileRun'
        ExitCode = $exitCode
        StandInProfile = $standInProfile
        ProfileItems = $profileItems
        ProfileLeftBehind = $profileLeftBehind
    }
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

    .PARAMETER ScriptBlock
    The work to run, usually the call to Invoke-Pester.

    .EXAMPLE
    $run = Invoke-UnitTestRun -ScriptBlock { Invoke-Pester -Configuration $configuration }

    Runs Pester; $run.Result is its result, and $run.Warnings and $run.Errors the warnings and
    errors its tests let through.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.UnitTestRun. Result, Warnings as WarningRecord objects, and Errors as
    ErrorRecord objects.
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
    # Streamed, so each record is written as it arrives; anything else passes on to $output.
    $output = @(Invoke-UnitTestUnderStop -ScriptBlock $merged | ForEach-Object {
            if ($_ -is [System.Management.Automation.WarningRecord]) {
                $warnings.Add($_)
                Write-Warning -Message $_.Message -WarningAction $writeAction
            } elseif ($_ -is [System.Management.Automation.ErrorRecord]) {
                $errors.Add($_)
                $source = @("$($_.ScriptStackTrace)" -split '\r?\n' |
                        Where-Object { $_ -like '*.Tests.ps1: line *' } | Select-Object -First 1)
                $where = if ($source.Count -gt 0) { " ($($source[0] -replace '^at [^,]*, ', ''))" } else { '' }
                Write-Information -MessageData "ERROR: $_$where"
            } else {
                $_
            }
        })
    $result = $null
    if ($output.Count -gt 0) {
        $result = $output[-1]
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.UnitTestRun'
        Result = $result
        Warnings = $warnings.ToArray()
        Errors = $errors.ToArray()
    }
}


function ConvertTo-UnitTestStateText {
    <#
    .SYNOPSIS
    Writes a value of module state as text that two imports of the module agree on.

    .DESCRIPTION
    The run-time state check compares the module's variables after the run with those of a fresh
    import. The contract suite imports the module again with -Force during the run, so every
    table and list the module builds at load is a new object with the same content, and a
    comparison by reference would call each one changed. This text holds the content instead: a
    string or a value type as itself, a dictionary by its keys in ordinal order, a list by its
    items, an object by its properties and a script block by its text, each with its type name.
    It goes four levels deep, which is more than any of the module's tables need.

    .PARAMETER Value
    The value to describe. It may be $null.

    .PARAMETER Depth
    How many levels of a nested value are written out. Below that only the type name is written.

    .EXAMPLE
    ConvertTo-UnitTestStateText -Value @{ b = 2; a = 1 }

    Returns 'System.Collections.Hashtable{a=System.Int32:1;b=System.Int32:2}'.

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
        [object]$Value,

        [Parameter()]
        [int]$Depth = 4
    )

    if ($null -eq $Value) {
        return 'null'
    }

    $typeName = $Value.GetType().FullName
    if ($Value -is [string] -or $Value -is [System.ValueType]) {
        return "${typeName}:$Value"
    }
    if ($Value -is [scriptblock]) {
        return "${typeName}:$($Value.ToString().Trim())"
    }
    if ($Depth -le 0) {
        return $typeName
    }

    $next = $Depth - 1
    if ($Value -is [System.Collections.IDictionary]) {
        $keys = [System.Collections.Generic.List[string]]::new()
        foreach ($key in $Value.Keys) {
            $keys.Add([string]$key)
        }
        $keys.Sort([System.StringComparer]::Ordinal)
        $entries = foreach ($key in $keys) {
            '{0}={1}' -f $key, (ConvertTo-UnitTestStateText -Value $Value[$key] -Depth $next)
        }
        return '{0}{{{1}}}' -f $typeName, ($entries -join ';')
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = foreach ($item in $Value) {
            ConvertTo-UnitTestStateText -Value $item -Depth $next
        }
        return '{0}[{1}]' -f $typeName, ($items -join ',')
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $properties = foreach ($property in $Value.PSObject.Properties) {
            '{0}={1}' -f $property.Name, (ConvertTo-UnitTestStateText -Value $property.Value -Depth $next)
        }
        return '{0}{{{1}}}' -f $typeName, ($properties -join ';')
    }
    "${typeName}:$Value"
}


function Get-UnitTestModuleState {
    <#
    .SYNOPSIS
    Describes the variables a loaded module keeps in its own scope.

    .DESCRIPTION
    Returns a table of the module's script-scope variables, name to the text
    ConvertTo-UnitTestStateText writes for the value. Only the variables the module added are
    described: the module lists in TestEnvironmentInitialVariable what its scope held before it
    assigned anything, and those are PowerShell's own, such as Error and MyInvocation, which
    change on every call. PSDefaultParameterValues is the exception, because the Active Directory
    provider pins its domain controller there.

    .PARAMETER Module
    The loaded module to describe.

    .EXAMPLE
    Get-UnitTestModuleState -Module (Get-Module -Name TestEnvironment)

    Returns the names and values of the variables the loaded module keeps.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable. Variable name to the text of its value.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.PSModuleInfo]$Module
    )

    $variables = & $Module {
        $initial = @($script:TestEnvironmentInitialVariable)
        foreach ($variable in @(Get-Variable -Scope Script)) {
            if ($variable.Name -ne 'PSDefaultParameterValues' -and $initial -contains $variable.Name) {
                continue
            }
            [PSCustomObject]@{ Name = $variable.Name; Value = $variable.Value }
        }
    }

    $state = @{}
    foreach ($variable in $variables) {
        $state[$variable.Name] = ConvertTo-UnitTestStateText -Value $variable.Value
    }
    $state
}


function Get-UnitTestModuleBaseline {
    <#
    .SYNOPSIS
    Describes the module's variables as a fresh import leaves them.

    .DESCRIPTION
    Imports the module in a runspace of its own and returns Get-UnitTestModuleState for it, so the
    state after a run is compared with what an import produces and not with a snapshot taken
    before it: the contract suite imports the module again with -Force during the run, and the
    module a run ends with may not be the one it began with. The runspace dot-sources this file,
    which is where the description is made.

    .PARAMETER ManifestPath
    The path of the module manifest.

    .EXAMPLE
    Get-UnitTestModuleBaseline -ManifestPath ./TestEnvironment.psd1

    Returns the state of a fresh import, name to text.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable. Variable name to the text of its value.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$ManifestPath
    )

    $shell = [powershell]::Create()
    try {
        $null = $shell.AddScript({
                param($Helper, $Manifest)
                . $Helper
                $module = Import-Module -Name $Manifest -PassThru -ErrorAction Stop
                Get-UnitTestModuleState -Module $module
            }).AddArgument($PSCommandPath).AddArgument($ManifestPath)
        $output = @()
        $failure = $null
        try {
            $output = @($shell.Invoke())
        } catch {
            # The import ends the runspace's script with its error, which Invoke raises here.
            $failure = $_.Exception
            while ($null -ne $failure.InnerException) {
                $failure = $failure.InnerException
            }
        }
        if ($null -ne $failure -or $shell.HadErrors -or $output.Count -ne 1) {
            $reasons = @($shell.Streams.Error | ForEach-Object { "$_" })
            if ($null -ne $failure) {
                $reasons += $failure.Message
            }
            $message = "A fresh import of '$ManifestPath' to compare the module's state with failed. " +
                ($reasons -join ' ')
            $exception = [System.InvalidOperationException]::new($message, $failure)
            $category = [System.Management.Automation.ErrorCategory]::InvalidResult
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                $exception, 'UnitTestModuleBaselineFailed', $category, $ManifestPath)
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
    } finally {
        $shell.Dispose()
    }
    $output[0]
}


function Get-UnitTestModuleStateFailure {
    <#
    .SYNOPSIS
    Fails a run that left module variables other than a fresh import has them.

    .DESCRIPTION
    A test that writes a module variable and does not put it back changes what every test after
    it sees, and under a shuffled order that is a failure in another file on another day. The
    contract test that reads each test file's syntax tree catches the writes it can name; this
    compares the result. Each variable the run added, changed or removed is named with the type
    of its value now. No variable is passed over: a command keeps the counts of one call in
    variables of its own. Returns the failure message, or $null when the state matches.

    .PARAMETER Baseline
    The state of a fresh import, from Get-UnitTestModuleBaseline.

    .PARAMETER State
    The state after the run, from Get-UnitTestModuleState.

    .EXAMPLE
    Get-UnitTestModuleStateFailure -Baseline $baseline -State $state

    Returns $null when the two match, and a message naming each difference.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The failure message, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Baseline,

        [Parameter(Mandatory)]
        [hashtable]$State
    )

    $names = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($name in @($Baseline.Keys) + @($State.Keys)) {
        $null = $names.Add($name)
    }

    $differences = foreach ($name in $names) {
        $type = ''
        if ($State.ContainsKey($name)) {
            $type = ($State[$name] -split '[:\[{]', 2)[0]
        }
        if (-not $Baseline.ContainsKey($name)) {
            "added $name ($type)"
        } elseif (-not $State.ContainsKey($name)) {
            "removed $name"
        } elseif (-not [string]::Equals($Baseline[$name], $State[$name], [System.StringComparison]::Ordinal)) {
            "changed $name ($type)"
        }
    }
    $differences = @($differences)
    if ($differences.Count -eq 0) {
        return $null
    }

    "The run left $($differences.Count) module variable(s) other than a fresh import leaves them: " +
        ($differences -join ', ') + '. A test that writes a module variable puts it back, in AfterEach ' +
        'or AfterAll, and a command keeps the counts of one call in variables of its own.'
}


function Get-UnitTestModuleStateCheck {
    <#
    .SYNOPSIS
    Judges the module's variables against a fresh import, as one failure message.

    .DESCRIPTION
    Runs the whole state check: a fresh import in a runspace of its own as the baseline, the
    state of the loaded module, and the comparison of the two.
    Returns the failure message, or $null when the state matches. A baseline that cannot be made
    is a failure message too, naming the reason, and not an error, so the runner that calls this
    still reports the time budget and the coverage it measured. Two places call it: the runner
    after the tests, and the contract suite just before its forced import, which replaces the
    module and would otherwise discard what the files that ran before it left.

    .PARAMETER ManifestPath
    The path of the module manifest to import for the baseline.

    .PARAMETER Module
    The loaded module to judge.

    .EXAMPLE
    Get-UnitTestModuleStateCheck -ManifestPath $manifestPath -Module (Get-Module -Name TestEnvironment)

    Returns $null when the loaded module matches a fresh import, and a message otherwise.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The failure message, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ManifestPath,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSModuleInfo]$Module
    )

    try {
        $baseline = Get-UnitTestModuleBaseline -ManifestPath $ManifestPath -ErrorAction Stop
    } catch {
        return "The module's state could not be judged. $($_.Exception.Message)"
    }

    $stateParameters = @{
        Baseline = $baseline
        State = Get-UnitTestModuleState -Module $Module
    }
    Get-UnitTestModuleStateFailure @stateParameters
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
    Get-UnitTestCoverageReport -CodeCoverage $coverage -RepositoryRoot $repositoryRoot -MinimumCoverage 80

    Returns the coverage of each area, the module's figure, and a failure message below 80 percent.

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
