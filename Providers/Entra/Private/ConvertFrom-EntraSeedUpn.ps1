function ConvertFrom-EntraSeedUpn {
    <#
    .SYNOPSIS
        Gives the seed data key that a seeded user's UPN was made from

    .DESCRIPTION
        The seed names a user by the prefix, the key of the row and the domain. Entra names an invited
        guest itself: it takes the address that was invited, writes an underscore in place of the at sign,
        and adds #EXT# and the domain of the tenant. This reads the key out of both forms.

        A UPN without the prefix is not the seed's. Its local part is given back as it is, and matches no
        key.

    .PARAMETER UserPrincipalName
        The UPN as Graph gives it

    .PARAMETER Prefix
        The prefix of the seed, for example ZZ-TEST-

    .INPUTS
        None.

    .OUTPUTS
        System.String.

    .EXAMPLE
        ConvertFrom-EntraSeedUpn -UserPrincipalName 'ZZ-TEST-jnino@contoso.com' -Prefix 'ZZ-TEST-'

        DESCRIPTION: Reads the key of a user the seed named
        OUTPUT: jnino
        USE CASE: Matching the users of a tenant with the rows of EntraUsers.csv

    .EXAMPLE
        $upn = 'zz-test-gmember_example.com#EXT#@contoso.com'
        ConvertFrom-EntraSeedUpn -UserPrincipalName $upn -Prefix 'ZZ-TEST-'

        DESCRIPTION: Reads the key of a guest whose UPN Entra made
        OUTPUT: gmember
        USE CASE: Matching the guests of a tenant with the rows of EntraGuestUsers.csv

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$UserPrincipalName,

        [Parameter(Mandatory)]
        [string]$Prefix
    )

    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    $name = $UserPrincipalName
    $marker = $name.IndexOf('#EXT#', $ignoreCase)
    if ($marker -ge 0) {
        # The last underscore is the at sign of the address, because a domain name has none.
        $name = $name.Substring(0, $marker)
        $at = $name.LastIndexOf('_')
    } else {
        $at = $name.IndexOf('@')
    }
    if ($at -ge 0) { $name = $name.Substring(0, $at) }
    if ($name.StartsWith($Prefix, $ignoreCase)) { $name = $name.Substring($Prefix.Length) }
    $name
}
