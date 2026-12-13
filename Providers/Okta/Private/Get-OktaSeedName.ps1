function Get-OktaSeedName {
    <#
    .SYNOPSIS
    Builds the name the seed gives an object of a type.

    .DESCRIPTION
    A user type's API name takes letters and digits only, so it carries the prefix the way
    Get-OktaUserTypeName writes it. A group rule has -Rule- between the prefix and its key. The
    other types have the prefix, a hyphen and the key.

    .PARAMETER Type
    The kind of object.

    .PARAMETER Key
    The Name column of the object's row in the seed data.

    .PARAMETER Connection
    The connection, for its Prefix.

    .EXAMPLE
    Get-OktaSeedName -Type GroupRules -Key 'Contractors' -Connection $connection

    Returns ZZ-TEST-Rule-Contractors for a connection with the default prefix.

    .INPUTS
    None.

    .OUTPUTS
    System.String.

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
        [ValidateSet('EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones', 'GroupRules', 'UserTypes')]
        [string]$Type,

        [Parameter(Mandatory)]
        [string]$Key,

        [Parameter(Mandatory)]
        [hashtable]$Connection
    )

    switch ($Type) {
        'UserTypes' { Get-OktaUserTypeName -Prefix $Connection.Prefix -UserTypeKey $Key }
        'GroupRules' { '{0}-Rule-{1}' -f $Connection.Prefix, $Key }
        default { '{0}-{1}' -f $Connection.Prefix, $Key }
    }
}
