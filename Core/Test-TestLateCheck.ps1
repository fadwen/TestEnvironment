function Test-TestLateCheck {
    <#
    .SYNOPSIS
        Tests whether time alone can still make a failed check pass

    .DESCRIPTION
        A directory with several copies can answer a read from one that does not have the last writes yet,
        so an object or a value that is missing right after a seed or a repair can still appear. This says
        whether a check fails for want of such a thing. It does not for an object that the data does not describe,
        for a count that is too high, or for a check that something else has decided.

    .PARAMETER Check
        The check, as New-TestEnvironmentCheck builds it

    .PARAMETER SettledCheck
        The names of the checks that waiting cannot change: no step owns them, or a step has reported that
        it could not write what they look for

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean.

    .EXAMPLE
        $after.Checks | Where-Object { Test-TestLateCheck -Check $_ -SettledCheck 'Guests' }

        Gives the failed checks that are worth another read.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSObject]$Check,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SettledCheck = @()
    )

    # An observational count has no verdict, and neither has a check that was not read.
    if ($Check.Passed -ne $false -or $SettledCheck -contains $Check.Name) { return $false }
    if ($Check.Kind -eq 'Count') { return $Check.Found -lt $Check.Expected }
    return @($Check.Missing).Count -gt 0
}
