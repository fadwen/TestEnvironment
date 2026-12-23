function Resolve-TestReportOutputPath {
    <#
    .SYNOPSIS
    Checks the output path of a report and returns it trimmed.

    .DESCRIPTION
    Every provider's report takes -OutputPath, which a file format needs and the console does
    not. An optional [string] that the caller left out arrives as an empty string, and one of
    spaces passes a test for truth, so a report that tested the path that way read the whole
    directory first and failed only when it wrote the file. This is the one place the decision
    is made, before the report reads anything: for the console the path is not used and an empty
    string comes back; for a file format a path that is missing, empty or only white space is
    refused with the error ReportOutputPathMissing, and any other path comes back without the
    white space around it, to be passed on in place of the parameter.

    The caller makes the call inside try and ends with ThrowTerminatingError in its catch, so
    that a refused path ends the report whatever the caller's error preference.

    .PARAMETER OutputFormat
    The format the report was asked for: Console, JSON, HTML or CSV.

    .PARAMETER OutputPath
    The path the caller gave, which may be empty or missing.

    .EXAMPLE
    $reportPath = Resolve-TestReportOutputPath -OutputFormat 'JSON' -OutputPath ' ./report.json '

    DESCRIPTION: Checks a JSON report's path and trims it.
    OUTPUT: The string ./report.json.
    USE CASE: The first statement of a provider's report, before it connects or reads.

    .EXAMPLE
    Resolve-TestReportOutputPath -OutputFormat 'CSV' -OutputPath '   '

    DESCRIPTION: Refuses a CSV report whose path is only spaces.
    OUTPUT: A terminating error with the ID ReportOutputPathMissing.
    USE CASE: A path built from a variable that turned out empty.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The trimmed path, or an empty string for the console.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Console', 'JSON', 'HTML', 'CSV')]
        [string]$OutputFormat,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$OutputPath
    )

    if ($OutputFormat -eq 'Console') {
        return ''
    }

    if ([string]::IsNullOrWhiteSpace($OutputPath)) {
        $errorArgs = @{
            Message = "-OutputPath is required for the $OutputFormat format."
            ErrorId = 'ReportOutputPathMissing'
            Category = [System.Management.Automation.ErrorCategory]::InvalidArgument
            TargetObject = $OutputFormat
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }

    $OutputPath.Trim()
}
