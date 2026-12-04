function Get-OktaLinkedObjectName {
    <#
    .SYNOPSIS
    Builds the Okta API name of a seeded linked-object relationship.

    .DESCRIPTION
    The seed data names a relationship without the prefix, as 'labMentor', and this puts the
    prefix in front: 'ZZ-TEST-' and 'labMentor' give 'zztestLabMentor'. A relationship name is an
    API name that takes letters and digits, so the prefix is reduced the way a user type's is, by
    Get-OktaUserTypeName, and the first letter of the key is raised so the two words stay
    readable.

    A definition is deleted together with every link made with it, on every user, so the name the
    seed writes must not be one that an org can already hold for itself. The prefix is what makes
    that so, and the seed step, teardown and the report all build the name here so that they agree.

    .PARAMETER Prefix
    The connection's prefix, bare or with a trailing separator.

    .PARAMETER Name
    The relationship's name in the seed data, for example 'labMentor'.

    .EXAMPLE
    Get-OktaLinkedObjectName -Prefix 'ZZ-TEST-' -Name 'labMentor'

    Returns 'zztestLabMentor', the name the seed creates the mentor relationship under.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The API name.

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
        [string]$Prefix,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $sanitisedPrefix = Get-OktaUserTypeName -Prefix $Prefix -UserTypeKey ''
    '{0}{1}{2}' -f $sanitisedPrefix, $Name.Substring(0, 1).ToUpperInvariant(), $Name.Substring(1)
}
