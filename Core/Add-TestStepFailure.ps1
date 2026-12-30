function Add-TestStepFailure {
    <#
    .SYNOPSIS
    Keeps a failure of a step or a teardown for its result, and says it

    .DESCRIPTION
    Adds the message to the errors that the step puts into its result, and writes it as a warning. The
    result leaves a step only with -PassThru, so without the warning a person who runs one step by itself
    sees a step that looks complete. The teardowns of OneLogin and PingOne keep their errors in the same way
    and for the same reason. The steps of Okta and Authentik use it for a row that they skip, and write an
    error for what was refused. The steps of FreeIPA write an error for each entry of their Errors. In a
    seed the warning says it while the steps run, where the errors come only after the last one.

    While Invoke-TestSeedStep runs the step, the message goes to it as well. A step writes its result
    last, so one that ends on an error leaves none, and what it had kept until then would be lost.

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
    if ($null -ne $script:TestSeedStepFailure) { $script:TestSeedStepFailure.Add($Message) }
    Write-Warning $Message
}
