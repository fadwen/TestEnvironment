function Add-TestStepError {
    <#
    .SYNOPSIS
    Keeps what a service refused in a seed step, to be written after the result

    .DESCRIPTION
    Adds the message to the errors that the step puts into its result, and an error record for it to the list
    that the step writes at its end. Nothing is written here. A step whose caller asked to stop ends at the
    first error it writes, so one written where the object failed cost every object after it, and the result.

    While Invoke-TestSeedStep runs the step, the message goes to it as well, as it does from
    Add-TestStepFailure. That one is for what a step skips and says at once with a warning.

    .PARAMETER Message
    What failed, and why.

    .PARAMETER ErrorId
    The id of the error, such as AuthentikRoleNotCreated.

    .PARAMETER TargetObject
    The name of the object that failed.

    .PARAMETER InnerException
    The exception that the failure arrived as, when there is one.

    .PARAMETER ErrorList
    The list that the step puts into the Errors of its result. The message is added to it.

    .PARAMETER RecordList
    The list whose records the step writes with $PSCmdlet.WriteError() in its last statement. The record is
    added to it.

    .EXAMPLE
    $errorArgs = @{ Message = 'Refused'; ErrorId = 'RoleNotCreated'; TargetObject = 'Auditor' }
    Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs

    Keeps the failure in the result and in the list that the step writes at its end.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    None.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter(Mandatory)]
        [string]$ErrorId,

        [Parameter()]
        [AllowNull()]
        [object]$TargetObject,

        [Parameter()]
        [AllowNull()]
        [System.Exception]$InnerException,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$ErrorList,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]$RecordList
    )

    $recordArgs = @{
        Message = $Message
        ErrorId = $ErrorId
        Category = [System.Management.Automation.ErrorCategory]::WriteError
        TargetObject = $TargetObject
        InnerException = $InnerException
    }
    $RecordList.Add((New-TestErrorRecord @recordArgs))
    $ErrorList.Add($Message)
    if ($null -ne $script:TestSeedStepFailure) { $script:TestSeedStepFailure.Add($Message) }
}
