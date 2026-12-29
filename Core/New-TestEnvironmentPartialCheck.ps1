function New-TestEnvironmentPartialCheck {
    <#
    .SYNOPSIS
        Builds a check from several reads, of which some may have been refused
    .DESCRIPTION
        A membership check is put together from one read for each group or user, and one of those can be
        refused while the others answer. What was expected from a refused read is not known to be missing,
        and what was read is still worth judging. So the identifiers in Unknown are left out of the
        expectation, and:

        - when something that was read is missing, the check fails and names only that
        - when nothing that was read is missing, the check is of the kind Unread, because a part of the
          answer is no reason to pass
        - when Unknown is empty, it is the check that New-TestEnvironmentCheck builds

        Only what is missing is judged, as with -MissingOnly there: a rule or a filter adds members that the
        data never lists.
    .PARAMETER Name
        What is being checked, as the console line and the result object name it
    .PARAMETER Expected
        The identifiers the seed data says should exist, those of the refused reads included
    .PARAMETER Found
        The identifiers the directory holds, from the reads that were answered
    .PARAMETER Unknown
        The expected identifiers that a refused read would have shown
    .PARAMETER IgnoreCase
        Compare identifiers case-insensitively
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentCheck, as New-TestEnvironmentCheck describes it.
    .EXAMPLE
        New-TestEnvironmentPartialCheck -Name 'Group nesting' -Expected $pairs -Found $found -Unknown $refused

        Fails when a pair that was read is missing, and is Unread when only the refused ones are.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds a result object in memory and changes nothing outside it.')]
    [CmdletBinding()]
    [OutputType('TestEnvironmentCheck')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$Expected,

        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$Found,

        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$Unknown,

        [Parameter()]
        [switch]$IgnoreCase
    )

    $comparer = if ($IgnoreCase) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $unknownSet = [System.Collections.Generic.HashSet[string]]::new($comparer)
    foreach ($item in @($Unknown)) {
        if ($item) { $null = $unknownSet.Add($item) }
    }

    $known = @($Expected | Where-Object { $_ -and -not $unknownSet.Contains($_) })
    $check = New-TestEnvironmentCheck -Name $Name -Expected $known -Found $Found -MissingOnly -IgnoreCase:$IgnoreCase
    if ($unknownSet.Count -gt 0 -and $check.Passed) { return New-TestEnvironmentCheck -Name $Name -Unread }
    return $check
}
