function Invoke-AnalyzerWithRetry {
    <#
    .SYNOPSIS
    Runs the analyzer, and runs it again when the analyzer itself fails.

    .DESCRIPTION
    PSScriptAnalyzer can end with an error of its own and no finding: one CI run stopped on "You
    cannot have more than one dynamic module in each dynamic assembly" for a commit that has no
    finding. That is a failure of the tool, not of the code, and the same command passed on the
    next run.

    The script block is run up to -MaximumAttempts times. A run that returns, with findings or
    without, ends the loop: findings are never a reason to run again, so code that has a finding
    fails on the first pass. Only a run that throws is tried again. The result says which of the
    two happened, so the caller can tell a reader whether to look at the code or at the tool.

    .PARAMETER Analyze
    The call to Invoke-ScriptAnalyzer. It must throw when the analyzer fails, so pass
    -ErrorAction Stop inside it. What it writes is taken as the findings.

    .PARAMETER MaximumAttempts
    How many times to run the script block before giving up. The default is 3.

    .EXAMPLE
    Invoke-AnalyzerWithRetry -Analyze { Invoke-ScriptAnalyzer -Path . -Recurse -ErrorAction Stop }

    Analyzes the current folder, and runs the analyzer again, twice at most, if it throws.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.AnalyzerRun. Findings, the findings of the run that returned; Attempts,
    how many runs were made; AnalyzerErrors, the message of each run that threw; and Completed,
    whether a run returned at all.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.AnalyzerRun')]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Analyze,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaximumAttempts = 3
    )

    $analyzerErrors = [System.Collections.Generic.List[string]]::new()
    $findings = @()
    $completed = $false
    $attempts = 0
    while (-not $completed -and $attempts -lt $MaximumAttempts) {
        $attempts++
        try {
            $findings = @(& $Analyze)
            $completed = $true
        } catch {
            # Whatever the analyzer threw is the reason to run it again, so nothing narrower
            # than every error can be caught here. The message is kept and reported.
            $analyzerErrors.Add($_.Exception.Message)
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.AnalyzerRun'
        Findings = $findings
        Attempts = $attempts
        AnalyzerErrors = $analyzerErrors.ToArray()
        Completed = $completed
    }
}


function Get-AnalyzerRunVerdict {
    <#
    .SYNOPSIS
    Judges a run of the analyzer: whether it fails the gate, and why.

    .DESCRIPTION
    A run with findings fails, and the failure counts them. A run in which the analyzer threw on
    every attempt fails too, and the failure says that the analyzer failed and reported no
    finding, so that nobody looks for a finding in the code. A run that returned no finding
    passes; when an earlier attempt threw, a warning says so, because an analyzer that fails
    often is worth knowing about even while the gate passes.

    .PARAMETER Run
    The result of Invoke-AnalyzerWithRetry.

    .EXAMPLE
    Get-AnalyzerRunVerdict -Run (Invoke-AnalyzerWithRetry -Analyze $analyze)

    Returns the failure and the warning of the run, either of which can be empty.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.AnalyzerVerdict. Failure and Warning, each a message or $null.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.AnalyzerVerdict')]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('TestEnvironment.Tests.AnalyzerRun')]
        [object]$Run
    )

    $failure = $null
    $warning = $null
    $errorCount = @($Run.AnalyzerErrors).Count
    if (-not $Run.Completed) {
        $failure = ('PSScriptAnalyzer itself failed on each of {0} attempt(s) and reported no finding. ' +
            'This is an error inside the analyzer, not a finding in the code. The last error: {1}') -f
            $Run.Attempts, @($Run.AnalyzerErrors)[-1]
    } else {
        $findingCount = @($Run.Findings).Count
        if ($findingCount -gt 0) {
            $failure = "PSScriptAnalyzer reported $findingCount finding(s)."
        }
        if ($errorCount -gt 0) {
            $warning = ('PSScriptAnalyzer itself failed on {0} attempt(s) before it completed on attempt {1}. ' +
                'The first error: {2}') -f $errorCount, $Run.Attempts, @($Run.AnalyzerErrors)[0]
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.AnalyzerVerdict'
        Failure = $failure
        Warning = $warning
    }
}


function ConvertTo-WorkflowWarning {
    <#
    .SYNOPSIS
    Formats a message as a GitHub Actions warning annotation.

    .DESCRIPTION
    A warning written to the log of a step that passes is seen by nobody. GitHub Actions shows a
    line of the form ::warning title=<title>::<message> as an annotation on the run's summary and
    on the pull request's checks. A workflow command is one line, so the percent sign, the
    carriage return and the line feed are escaped in the message, and the colon and the comma as
    well in the title, as the runner's own toolkit escapes them.

    .PARAMETER Title
    The heading of the annotation.

    .PARAMETER Message
    The text of the annotation. It may hold line breaks, as an analyzer error does.

    .EXAMPLE
    ConvertTo-WorkflowWarning -Title 'Analyzer retried' -Message "Failed once.`nThen passed."

    Returns ::warning title=Analyzer retried::Failed once.%0AThen passed.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The workflow command, on one line.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string]$Message
    )

    $data = $Message.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
    $property = $Title.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A').
        Replace(':', '%3A').Replace(',', '%2C')
    '::warning title={0}::{1}' -f $property, $data
}


function Get-AnalyzerTarget {
    <#
    .SYNOPSIS
    Gets the files to analyze, leaving out copies of the repository nested in it.

    .DESCRIPTION
    Invoke-ScriptAnalyzer -Recurse reads every script below the folder it is given, and a git
    worktree or clone checked out there is a whole second copy of the module, usually on another
    branch. A finding in that copy failed the local gate for a commit that had none, and each copy
    added a full analysis to the run. CI checks out no nested copy, so only a workstation saw it.

    This takes the list from Get-TestRepositoryFile, the walk the contract tests use, so the
    analyzer and the contract tests leave out the same folders: .git and out directly under the
    root, and any folder with a .git entry of its own. It looks for the four kinds of file the
    analyzer reads when it recurses: scripts, modules, data files, and the help topics that the
    rule PSUseUTF8EncodingForHelpFile is about. A folder that holds none of them is an error,
    because a run that analyzed nothing would pass. Tests/Helpers/RepositoryFile.ps1 must be
    loaded first.

    .PARAMETER Path
    The folder to analyze.

    .EXAMPLE
    Get-AnalyzerTarget -Path $repositoryRoot

    Emits the path of every file of the repository to analyze and none of a copy nested in it.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The full path of each script, module, data file and help topic to analyze.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $found = $false
    foreach ($filter in '*.ps1', '*.psm1', '*.psd1', '*.help.txt') {
        foreach ($file in Get-TestRepositoryFile -RepositoryRoot $Path -Filter $filter) {
            $found = $true
            $file.FullName
        }
    }

    if (-not $found) {
        $exception = [System.InvalidOperationException]::new("No script was found to analyze under '$Path'.")
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                $exception, 'AnalyzerTargetNotFound',
                [System.Management.Automation.ErrorCategory]::ObjectNotFound, $Path))
    }
}


function Invoke-RepositoryAnalysis {
    <#
    .SYNOPSIS
    Runs PSScriptAnalyzer over the files of a folder, again if the analyzer fails.

    .DESCRIPTION
    Takes the files from Get-AnalyzerTarget once, outside the retry: a folder that cannot be read
    or that holds no script ends the run before the analyzer, and is not an analyzer failure to
    try again. Then hands each file to Invoke-ScriptAnalyzer through Invoke-AnalyzerWithRetry.

    The analyzer's -Path takes wildcard characters, and a path with [ or ] in it matches nothing
    there, with no error even under -ErrorAction Stop. Each path is therefore escaped, or a file
    in such a folder would be left out of a run that then says clean.

    With -LayoutSettings, the files outside the Tests folder of -Path are analyzed a second time
    with that settings file, in the same attempt, so a layout finding fails the run as any other
    does. The test suites are left out of that pass until they are laid out as well (#100).

    .PARAMETER Path
    The folder to analyze.

    .PARAMETER MaximumAttempts
    How many times to run the analyzer when it fails with an error of its own.

    .PARAMETER LayoutSettings
    The path of a PSScriptAnalyzer settings file with the layout rules, Tests/LayoutRules.psd1.
    When it is omitted, only the default rules run. A path that is given but empty or only white
    space is refused with the error LayoutSettingsEmpty before the analyzer runs, because a gate
    asked for a layout pass that silently skipped it would report clean having checked nothing.

    .EXAMPLE
    Invoke-RepositoryAnalysis -Path $repositoryRoot -MaximumAttempts 3

    Analyzes the repository's files, up to three times if the analyzer itself fails.

    .EXAMPLE
    Invoke-RepositoryAnalysis -Path $repositoryRoot -LayoutSettings $layoutPath

    Analyzes every file with the default rules, and the module code with the layout rules too.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.AnalyzerRun. The run, as Invoke-AnalyzerWithRetry returns it.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.AnalyzerRun')]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaximumAttempts = 3,

        [Parameter()]
        [string]$LayoutSettings
    )

    if ($PSBoundParameters.ContainsKey('LayoutSettings') -and [string]::IsNullOrWhiteSpace($LayoutSettings)) {
        $exception = [System.ArgumentException]::new(
            'The layout settings path is empty. Name the settings file, or leave -LayoutSettings out.')
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                $exception, 'LayoutSettingsEmpty',
                [System.Management.Automation.ErrorCategory]::InvalidArgument, $LayoutSettings))
    }

    try {
        $files = @(Get-AnalyzerTarget -Path $Path -ErrorAction Stop)
        # Resolved the way the listed files are, against the PowerShell location, so a relative
        # -Path names the same Tests folder as the paths it is compared with.
        $root = (Convert-Path -LiteralPath $Path -ErrorAction Stop).TrimEnd('\', '/')
        $layoutFile = $null
        if ($PSBoundParameters.ContainsKey('LayoutSettings')) {
            $layoutFile = Convert-Path -LiteralPath $LayoutSettings.Trim() -ErrorAction Stop
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $testsFolder = [System.IO.Path]::Combine($root, 'Tests') + [System.IO.Path]::DirectorySeparatorChar
    $targets = @(foreach ($file in $files) { [System.Management.Automation.WildcardPattern]::Escape($file) })
    $layoutTargets = @(
        foreach ($file in $files) {
            $inTests = $file.StartsWith($testsFolder, [System.StringComparison]::OrdinalIgnoreCase)
            if ($null -ne $layoutFile -and -not $inTests) {
                [System.Management.Automation.WildcardPattern]::Escape($file)
            }
        }
    )

    $analyze = {
        # -ErrorAction Stop makes an error inside the analyzer throw, which is what tells the
        # gate to run it again rather than to take an incomplete list of findings as the answer.
        $severity = 'Error', 'Warning', 'ParseError'
        $targets | Invoke-ScriptAnalyzer -Severity $severity -ErrorAction Stop
        if ($layoutTargets.Count -gt 0) {
            $layoutTargets | Invoke-ScriptAnalyzer -Settings $layoutFile -Severity $severity -ErrorAction Stop
        }
    }
    Invoke-AnalyzerWithRetry -Analyze $analyze -MaximumAttempts $MaximumAttempts
}
