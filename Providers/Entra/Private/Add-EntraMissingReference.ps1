function Add-EntraMissingReference {
    <#
    .SYNOPSIS
    Keeps an object that the seed data names and the tenant does not hold

    .DESCRIPTION
    Adds an error record to the list that a seed step writes once its result is out. The object is then
    not as the data describes it, and New-EntraEnvironment judges a step by its errors.

    Under -WhatIf the message is a warning and no error is kept, because a preview of a tenant that is
    not seeded yet has none of the objects that an earlier step would have made.

    .PARAMETER ErrorList
    The list of the step.

    .PARAMETER Message
    What was named, and what it was left out of.

    .PARAMETER ErrorId
    The identifier of the error record.

    .PARAMETER TargetObject
    The key, or the keys, that the tenant does not hold.

    .EXAMPLE
    Add-EntraMissingReference -ErrorList $passOn -Message $message -ErrorId $errorId -TargetObject $key

    Keeps the message as an error of the step, or writes a warning in a preview.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    None.

    .NOTES
    Private to the Entra provider. Not exported.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]$ErrorList,

        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter(Mandatory)]
        [string]$ErrorId,

        [Parameter(Mandatory)]
        [object]$TargetObject
    )

    if ($WhatIfPreference) {
        Write-Warning $Message
        return
    }

    $errorArgs = @{
        Message = $Message
        ErrorId = $ErrorId
        Category = [System.Management.Automation.ErrorCategory]::ObjectNotFound
        TargetObject = $TargetObject
    }
    $ErrorList.Add((New-TestErrorRecord @errorArgs))
}
