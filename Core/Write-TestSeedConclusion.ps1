function Write-TestSeedConclusion {
    <#
    .SYNOPSIS
        Writes the last line of a seed, which says how the run ended

    .DESCRIPTION
        The closing line of every seed that has one. It is the last thing a person reads, so it never
        says more than what happened: a seed with failed steps did not complete, and a preview created
        nothing. A preview with failed steps says that they failed.

    .PARAMETER FailedStep
        How many steps failed.

    .INPUTS
        None.

    .OUTPUTS
        None. The line is written to the information stream.

    .EXAMPLE
        Write-TestSeedConclusion -FailedStep 0

        Says that the test environment is complete or, under -WhatIf, that nothing was created.

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [ValidateRange(0, [int]::MaxValue)]
        [int]$FailedStep
    )

    if ($FailedStep -gt 0) {
        $message = "Test environment creation finished with $FailedStep failed step(s)."
        Write-TestMessage -Message $message -Type Error
    } elseif ($WhatIfPreference) {
        Write-TestMessage -Message 'This was a preview. Nothing was created.' -Type Warning
    } else {
        Write-TestMessage -Message 'Test environment creation complete.' -Type Success
    }
}
