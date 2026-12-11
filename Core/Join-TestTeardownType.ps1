function Join-TestTeardownType {
    <#
    .SYNOPSIS
        Says, in one sentence, which object types a teardown run will delete
    .DESCRIPTION
        A teardown asks one question before it deletes anything, and after a yes no object is
        asked about again, so the question is the only place the operator learns what the run
        removes. This builds the sentence that opens it from the provider's map of -Keep type
        names to what they delete, leaving out the types the run was told to keep, so the
        question and the steps read the same names and cannot drift apart.

        The phrases are joined with commas and a final "and", in the map's order, and put in
        place of {0} in the sentence. When every type is kept, the list would be empty, so the
        sentence says instead that the run deletes none of the seeded object types; a caller
        then adds whatever else the run removes, such as a service account.
    .PARAMETER Type
        An ordered dictionary from each -Keep type name to the words for what that type's step
        deletes, such as 'group rules' or 'roles, privileges and permissions'.
    .PARAMETER Keep
        The type names the run keeps. Their phrases are left out.
    .PARAMETER Sentence
        The provider's sentence, with {0} where the list goes. It is replaced as text, not
        formatted, so braces in an address or a tag in the sentence are left as they are.
    .INPUTS
        None.

    .OUTPUTS
        System.String. The sentence with the list in it, or the sentence for a run that keeps
        every type.
    .EXAMPLE
        Join-TestTeardownType -Type $script:OktaTeardownType -Keep 'Apps' -Sentence 'This deletes the {0}.'

        Names every Okta type the run deletes except the lab apps.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.Specialized.OrderedDictionary]$Type,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$Keep = @(),

        [Parameter(Mandatory)]
        [ValidateScript({ $_.Contains('{0}') })]
        [string]$Sentence
    )

    $phrases = @(foreach ($name in $Type.Keys) {
            if ($Keep -notcontains $name) { $Type[$name] }
        })

    if ($phrases.Count -eq 0) {
        return 'Every type of seeded object is kept, so this run deletes none of them.'
    }
    $list = $phrases[0]
    if ($phrases.Count -gt 1) {
        $list = '{0} and {1}' -f ($phrases[0..($phrases.Count - 2)] -join ', '), $phrases[-1]
    }
    $Sentence.Replace('{0}', $list)
}
