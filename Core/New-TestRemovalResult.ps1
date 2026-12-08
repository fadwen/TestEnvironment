function New-TestRemovalResult {
    <#
    .SYNOPSIS
        Builds the empty tally a teardown keeps for one type of object
    .DESCRIPTION
        A teardown result holds one of these for each type of object it removes: the names it
        removed and the errors it met. Both are lists, so a teardown adds to them with Add() and
        does not copy an array for every object it deletes, which is what += on an array does.
        Each call returns lists of its own, so two types never share one.
    .INPUTS
        None.

    .OUTPUTS
        System.Collections.Hashtable with Removed and Errors, each an empty list of strings.
    .EXAMPLE
        $results = [PSCustomObject]@{ Users = New-TestRemovalResult; Groups = New-TestRemovalResult }
        $results.Users.Removed.Add('zz-test-ada')

        Starts a teardown result for two types and records one removed user.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds a result object in memory and changes nothing outside it.')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    @{
        Removed = [System.Collections.Generic.List[string]]::new()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
}
