function Complete-TestResult {
    <#
    .SYNOPSIS
        Turns the lists in a finished result into arrays before it is returned
    .DESCRIPTION
        A step adds to the lists of its result with Add() while it works, because += on an array
        copies the array for every item. What a step returns holds arrays, as every other result
        in the module does, so a caller reads the same type whichever step it asked. This is the
        one place the lists become arrays: a step calls it where it returns its result.

        The result is changed in place and returned. A value that is itself a hashtable, such as
        the tally a teardown keeps for each type of object, is completed the same way. Anything
        that is not a list is left as it is.
    .PARAMETER Result
        The result a step built: a hashtable or an object whose properties may hold lists.
    .INPUTS
        None.

    .OUTPUTS
        System.Object. The result that was passed in, with an array where each list was.
    .EXAMPLE
        if ($PassThru) { return Complete-TestResult -Result $result }

        Returns a step's result with its Errors as an array of strings.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [object]$Result
    )

    $listDefinition = [System.Collections.Generic.List[object]].GetGenericTypeDefinition()
    $isDictionary = $Result -is [System.Collections.IDictionary]
    $names = if ($isDictionary) { @($Result.Keys) } else { @($Result.PSObject.Properties.Name) }

    foreach ($name in $names) {
        # Assigned inside the branch: an if used as an expression enumerates its output, so a
        # list would arrive here as its items and an empty one as nothing at all.
        if ($isDictionary) { $value = $Result[$name] } else { $value = $Result.$name }
        if ($null -eq $value) { continue }

        $type = $value.GetType()
        $isList = ($value -is [System.Collections.ArrayList] -or
            ($type.IsGenericType -and $type.GetGenericTypeDefinition() -eq $listDefinition))
        if ($isList) {
            $completed = $value.ToArray()
        } elseif ($value -is [System.Collections.IDictionary]) {
            $completed = Complete-TestResult -Result $value
        } else {
            continue
        }

        if ($isDictionary) { $Result[$name] = $completed } else { $Result.$name = $completed }
    }

    # A hashtable or an object goes down the pipeline whole; neither is enumerated.
    $Result
}
