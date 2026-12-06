function Get-ADTestBatchError {
    <#
    .SYNOPSIS
    Gets the error messages a finished seed batch job contributes to its step.

    .DESCRIPTION
    Turns one received batch job into the messages its step adds to its Errors. A job that
    did not complete gives one message naming its state. A job that completed and returned
    nothing gives one message saying so, so the batch is not counted as clean. Otherwise each
    entry of the result's Errors is emitted as a string, and a null or empty entry is left
    out, because it names no failure. The result is the hashtable a batch job returns, as
    Receive-Job gives it back, or an object with the same properties.

    The user, manager and device steps of the AD provider read every finished job through
    this one function, so the rule is the same in all of them and is tested without a job.

    .PARAMETER Kind
    What the batch creates, for the message: User, Manager or Device.

    .PARAMETER JobName
    The name of the job, for the message.

    .PARAMETER State
    The state the job ended in. Anything but Completed is reported as a failure.

    .PARAMETER Result
    What Receive-Job returned for the job, or $null when it returned nothing.

    .EXAMPLE
    Get-ADTestBatchError -Kind User -JobName 'UserBatch_3' -State Completed -Result $result

    Emits each error the third user batch reported, or a message if it returned nothing.

    .INPUTS
    None.

    .OUTPUTS
    System.String. One message per error.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('User', 'Manager', 'Device')]
        [string]$Kind,

        [Parameter(Mandatory)]
        [string]$JobName,

        [Parameter(Mandatory)]
        [string]$State,

        [Parameter()]
        [AllowNull()]
        [object]$Result
    )

    if ($State -ne 'Completed') {
        "$Kind batch $JobName ended in state $State"
        return
    }

    if ($null -eq $Result) {
        "$Kind batch $JobName completed but returned no result"
        return
    }

    $errors = $null
    if ($Result -is [System.Collections.IDictionary]) {
        if ($Result.Contains('Errors')) {
            $errors = $Result['Errors']
        }
    } else {
        $property = $Result.PSObject.Properties['Errors']
        if ($null -ne $property) {
            $errors = $property.Value
        }
    }

    foreach ($entry in @($errors)) {
        if (-not [string]::IsNullOrEmpty([string]$entry)) {
            [string]$entry
        }
    }
}
