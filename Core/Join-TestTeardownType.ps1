function Join-TestTeardownType {
    <#
    .SYNOPSIS
        Names, as one phrase, the object types a teardown run will delete
    .DESCRIPTION
        A teardown asks one question before it deletes anything, and after a yes no object is
        asked about again, so the question is the only place the operator learns what the run
        removes. This builds the list in it from the provider's map of -Keep type names to
        what they delete, leaving out the types the run was told to keep, so the question and
        the steps read the same names and cannot drift apart.

        The phrases are joined with commas and a final "and", in the map's order.
    .PARAMETER Type
        An ordered dictionary from each -Keep type name to the words for what that type's step
        deletes, such as 'group rules' or 'roles, privileges and permissions'.
    .PARAMETER Keep
        The type names the run keeps. Their phrases are left out.
    .INPUTS
        None.

    .OUTPUTS
        System.String. The phrases joined, or an empty string when every type is kept.
    .EXAMPLE
        Join-TestTeardownType -Type $script:OktaTeardownType -Keep 'Apps'

        Names every Okta type the run deletes except the lab apps.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.Specialized.OrderedDictionary]$Type,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$Keep = @()
    )

    $phrases = @(foreach ($name in $Type.Keys) {
            if ($Keep -notcontains $name) { $Type[$name] }
        })

    if ($phrases.Count -le 1) {
        return (-join $phrases)
    }
    '{0} and {1}' -f ($phrases[0..($phrases.Count - 2)] -join ', '), $phrases[-1]
}
