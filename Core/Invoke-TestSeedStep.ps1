function Invoke-TestSeedStep {
    <#
    .SYNOPSIS
    Runs one step of a seed and says what it did and what failed

    .DESCRIPTION
    Runs the script block, and returns the entry the seed keeps for the step together with one error
    record for each failure, for the seed to write after its own result. A step fails in two ways. It
    ends on an error, or it returns a result whose Errors names what it could not do, so not ending on
    an error does not mean that it worked. A step that wrote its result and then ended on an error
    keeps both. What a step kept through Add-TestStepFailure is there also when it wrote no result. A step
    that writes its result and then the failures it names as errors ends on the first of them under Stop; that
    one is in the result already and is not named again.

    Nothing is written as an error here: under an error preference of Stop that would end the seed
    before its later steps ran. A step that ended on an error is announced with a warning as it
    happens, as Add-TestStepFailure does with each failure that it keeps.

    .PARAMETER Name
    The name of the step, as it is in the seed's -Skip.

    .PARAMETER Run
    The call that performs the step. It reads the variables of the function that passes it, except one
    that has a name this function uses (Name, Run, StepType, records, messages, outerFailure, kept or
    fail) or that
    Invoke-TestResultCall uses (Call, written, failure or result).

    .PARAMETER StepType
    The type name of the returned entry. The ID of an error record is this name followed by Failed.

    .EXAMPLE
    $call = Invoke-TestSeedStep -Name 'Users' -Run { [PSCustomObject]@{ Errors = @() } } -StepType 'LabStep'
    $steps.Add($call.Step)
    $passOn.AddRange($call.ErrorRecord)

    Runs the step, keeps its entry for the result, and keeps its errors to be written after it.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    TestSeedStepCall. Step is the entry, with Name, Attempted, Success, Result and Errors, the failures
    as text. ErrorRecord is an array with one record for each of them, empty when the step worked.
    #>
    [CmdletBinding()]
    [OutputType('TestSeedStepCall')]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [scriptblock]$Run,

        [Parameter(Mandatory)]
        [string]$StepType
    )

    $records = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $messages = [System.Collections.Generic.List[string]]::new()
    $fail = {
        param([string]$Message, $Cause)
        $exception = [System.InvalidOperationException]::new($Message, $Cause)
        $records.Add([System.Management.Automation.ErrorRecord]::new(
                $exception, "${StepType}Failed", 'NotSpecified', $Name))
    }

    $outerFailure = $script:TestSeedStepFailure
    $kept = [System.Collections.Generic.List[string]]::new()
    $script:TestSeedStepFailure = $kept
    try {
        $stepCall = Invoke-TestResultCall -Call $Run
    } finally {
        $script:TestSeedStepFailure = $outerFailure
    }
    $stepResult = $stepCall.Result
    $reported = @()
    if ($null -ne $stepResult -and $stepResult.PSObject.Properties['Errors']) {
        $reported = @($stepResult.Errors | Where-Object { $_ })
    }
    # The result of a step names what it kept, so of that only the rest is added here.
    foreach ($message in $reported) { $null = $kept.Remove([string]$message) }
    foreach ($message in @($reported) + $kept.ToArray()) {
        $messages.Add([string]$message)
        & $fail "Step ${Name}: $message" $null
    }
    if ($null -ne $stepCall.Failure) {
        $message = "Step $Name failed: $($stepCall.Failure.Exception.Message)"
        Write-Warning $message
        if ([array]::IndexOf([string[]]$reported, $stepCall.Failure.Exception.Message) -lt 0) {
            $messages.Add($message)
            & $fail $message $stepCall.Failure.Exception
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestSeedStepCall'
        Step = [PSCustomObject]@{
            PSTypeName = $StepType
            Name = $Name
            Attempted = $true
            Success = $messages.Count -eq 0
            Result = $stepResult
            Errors = $messages.ToArray()
        }
        ErrorRecord = $records.ToArray()
    }
}
