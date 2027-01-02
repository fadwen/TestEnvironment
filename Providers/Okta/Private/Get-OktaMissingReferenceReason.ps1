function Get-OktaMissingReferenceReason {
    <#
    .SYNOPSIS
    Says why a group or zone that a seed row names cannot be used.

    .DESCRIPTION
    Returns the end of a sentence about a key that Get-OktaSeedReference found no proved object for, and
    what to do. Either no object of the name is there, or one is and is not proved to be the seed's. The
    two need different work from a person: the first is made by the step that owns it, and the second
    keeps that step from making one.

    One that is the seed's is to be made provable again and not deleted. A new one has another id, and a
    policy that exists keeps the id of the old one in its scope. The step that says so has to run again in
    both cases, because it left something out.

    .PARAMETER Reference
    What Get-OktaSeedReference returned.

    .PARAMETER Key
    The key of the object in the seed data.

    .PARAMETER Step
    The command that needs the object, and has to run again once it is there.

    .EXAMPLE
    $reason = Get-OktaMissingReferenceReason -Reference $groups -Key 'App-Admins' -Step 'New-OktaPolicy'
    "The policy scopes to group 'App-Admins', $reason. Skipped."

    Says that the group does not exist and which step makes it, or that it is there and not proved.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The rest of the sentence and the advice, without a period at the end.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('OktaSeedReference')]
        [object]$Reference,

        [Parameter(Mandatory)]
        [string]$Key,

        [Parameter(Mandatory)]
        [string]$Step
    )

    $owner = @{ Groups = 'New-OktaGroup'; NetworkZones = 'New-OktaNetworkZone' }[$Reference.Type]
    if (-not $Reference.Unproved.ContainsKey($Key)) {
        return "which does not exist. Run $owner and then $Step"
    }

    # What Test-OktaSeededObject judges the type by.
    $proof = if ($Reference.Type -eq 'Groups') {
        "put '$($Reference.SeedMarker)' back at the end of its description"
    } else {
        $row = $Reference.RowByKey[$Key]
        $ranges = @($row.Gateways -split ';' | Where-Object { $_ }) -join ' and '
        "give it back the usage $($row.Usage), the gateways $ranges and no proxies"
    }
    return ("which is there as '$($Reference.Unproved[$Key])' but is not proved to be the seed's. " +
        "If it is, $proof. If it is somebody else's, rename it. Then run $owner and $Step")
}
