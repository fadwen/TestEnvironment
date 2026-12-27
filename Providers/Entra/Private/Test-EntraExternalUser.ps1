function Test-EntraExternalUser {
    <#
    .SYNOPSIS
        Tests whether a seeded user is one of the external identities

    .DESCRIPTION
        The seed makes four external identities in the forms a tenant collects, and no one property finds
        them all. The one that was converted to a member has the userType of an employee and still the
        #EXT# of an invited UPN. The one created in the tenant as a guest has an ordinary UPN. A user is
        therefore external when either says so.

        It is for users that Get-EntraSeededObject has proved to be the seed's.

    .PARAMETER User
        The user as Graph returned it, with userType and userPrincipalName

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean.

    .EXAMPLE
        $members = @($users | Where-Object { -not (Test-EntraExternalUser -User $_) })

        Leaves out the external identities.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [PSObject]$User
    )

    $User.userType -eq 'Guest' -or
    ([string]$User.userPrincipalName).IndexOf('#EXT#', [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}
