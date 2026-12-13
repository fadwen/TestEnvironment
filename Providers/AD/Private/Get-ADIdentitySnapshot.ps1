function Get-ADIdentitySnapshot {
    <#
    .SYNOPSIS
        Reads the domain's seeded users as identities for Compare-TestEnvironment
    .DESCRIPTION
        The users under the seed OU that carry the tag, the way teardown finds them. The key is
        the SAM account name, which in this data is first name and initial rather than the shared
        login the other providers use, so a comparison against another provider matches most of
        these people by display name; the display name is the one the seed wrote, from the same
        shared file as everywhere else.
    .INPUTS
        None.

    .OUTPUTS
        ADIdentitySnapshot with Provider, Target and Identities
    .EXAMPLE
        (Get-ADIdentitySnapshot).Identities.Count
    #>
    [CmdletBinding()]
    [OutputType('ADIdentitySnapshot')]
    param()

    $domain = Get-ADTestDomain
    $seedRoot = "OU=$($script:ADTestRootName),$($domain.DomainDN)"
    $identities = @()
    # A search base that does not exist is an error to the AD cmdlets rather than an empty result.
    $unitArgs = @{
        Filter = "Name -eq '$($script:ADTestRootName)'"
        SearchBase = $domain.DomainDN
        SearchScope = 'OneLevel'
        ErrorAction = 'Stop'
    }
    $rootExists = @(Get-ADOrganizationalUnit @unitArgs).Count -gt 0
    if ($rootExists) {
        $userArgs = @{
            Filter = '*'
            SearchBase = "OU=Users,$seedRoot"
            Properties = 'adminDescription', 'DisplayName', 'GivenName', 'Surname'
            ErrorAction = 'Stop'
        }
        $identities = foreach ($user in @(Get-ADUser @userArgs |
                    Select-ADTestOwnedObject -Kind user)) {
            $identityArgs = @{
                Provider = 'AD'
                Login = ([string]$user.SamAccountName)
                DisplayName = ([string]$user.DisplayName)
                GivenName = ([string]$user.GivenName)
                Surname = ([string]$user.Surname)
                Enabled = $user.Enabled
            }
            New-TestIdentity @identityArgs
        }
    }
    [PSCustomObject]@{
        PSTypeName = 'ADIdentitySnapshot'
        Provider = 'AD'
        Target = $domain.DNSName
        Identities = @($identities)
    }
}
