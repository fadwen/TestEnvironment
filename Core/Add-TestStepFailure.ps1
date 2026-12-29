function Add-TestStepFailure {
    <#
    .SYNOPSIS
    Keeps a failure of a seed step for its result and tells the caller of it

    .DESCRIPTION
    Adds the message to the errors that the step puts into its result, and writes it as a warning. The
    result leaves a step only with -PassThru, so without the warning a person who runs one step by itself
    sees a step that looks complete.

    Nothing is warned about while Invoke-TestSeedStep runs the step. The seed that calls it always asks for
    the result, prints each of its errors in the summary and writes each as an error, so a warning would
    say the same thing a third time.

    .PARAMETER Message
    What failed, and why.

    .PARAMETER ErrorList
    The list that the step puts into the Errors of its result. The message is added to it.

    .EXAMPLE
    $errors = [System.Collections.Generic.List[string]]::new()
    Add-TestStepFailure -ErrorList $errors -Message 'Could not create scope orders:read'

    Adds the message to the list and writes it as a warning.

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
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$ErrorList
    )

    $ErrorList.Add($Message)
    $seedStep = Get-Command -Name Invoke-TestSeedStep
    if (@(Get-PSCallStack).Command -notcontains $seedStep.Name) {
        Write-Warning $Message
    }
}
