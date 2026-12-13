function Test-OktaSeedName {
    <#
    .SYNOPSIS
    Tests whether a name is one the Okta seed could have given an object of a type.

    .DESCRIPTION
    Says which objects are worth proving, and which unproved ones are worth reporting. It proves
    nothing by itself: Test-OktaSeededObject does that.

    A group rule's name starts with the prefix and -Rule-. A user type's API name cannot hold a
    hyphen, so only the exact names the seed data gives count. Everything else starts with the
    prefix and a hyphen.

    .PARAMETER Type
    The kind of object.

    .PARAMETER Name
    The name the object has in Okta.

    .PARAMETER Connection
    The connection, for its Prefix.

    .EXAMPLE
    Test-OktaSeedName -Type GroupRules -Name 'ZZ-TEST-Rule-Contractors' -Connection $connection

    Returns $true for a connection with the default prefix.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Type,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Name,

        [Parameter(Mandatory)]
        [hashtable]$Connection
    )

    if ($Type -eq 'UserTypes') {
        return ($null -ne (Get-OktaSeedRow -Type $Type -Name $Name -Connection $Connection))
    }

    $start = if ($Type -eq 'GroupRules') { '{0}-Rule-' } else { '{0}-' }
    $Name.StartsWith(($start -f $Connection.Prefix), [System.StringComparison]::OrdinalIgnoreCase)
}
