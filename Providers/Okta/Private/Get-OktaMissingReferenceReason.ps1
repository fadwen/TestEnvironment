function Get-OktaMissingReferenceReason {
    <#
    .SYNOPSIS
    Says why a group or zone that a seed row names cannot be used.

    .DESCRIPTION
    Returns the end of a sentence about a key that Get-OktaSeedReference found no proved object for, and
    what to do. Either no object of the name is there, or one is and is not proved to be the seed's. The
    two need different work from a person: the first is made by the step that owns it, and the second
    keeps that step from making one.

    .PARAMETER Reference
    What Get-OktaSeedReference returned.

    .PARAMETER Key
    The key of the object in the seed data.

    .EXAMPLE
    $reason = Get-OktaMissingReferenceReason -Reference $groups -Key 'App-Admins'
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
        [string]$Key
    )

    $step = @{ Groups = 'New-OktaGroup'; NetworkZones = 'New-OktaNetworkZone' }[$Reference.Type]
    if ($Reference.Unproved.ContainsKey($Key)) {
        # The step refuses a name that is taken, so it comes after the deletion.
        return ("which is there as '$($Reference.Unproved[$Key])' but is not proved to be the seed's. " +
            "Delete it by hand if it is, and run $step")
    }

    "which does not exist. Run $step first"
}
