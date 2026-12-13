function Get-OktaIdentitySnapshot {
    <#
    .SYNOPSIS
        Reads the org's seeded users as identities for Compare-TestEnvironment
    .DESCRIPTION
        The users teardown would find. The key is the login's local part, jnino from
        jnino@oktalab.example.com, which is the shared login every other provider keeps. Enabled
        is whether the status is ACTIVE; a suspended, staged or deprovisioned user is not.
    .INPUTS
        None.

    .OUTPUTS
        OktaIdentitySnapshot with Provider, Target and Identities
    .EXAMPLE
        (Get-OktaIdentitySnapshot).Identities.Count
    #>
    [CmdletBinding()]
    [OutputType('OktaIdentitySnapshot')]
    param()

    $connection = Get-OktaConnection
    $seededUsers = @(Get-OktaSeededUser -Prefix $connection.Prefix -EmailDomain $connection.EmailDomain)
    $identities = foreach ($user in $seededUsers) {
        $login = [string]$user.profile.login
        $identityArgs = @{
            Provider = 'Okta'
            Login = $login
            Key = (($login -split '@', 2)[0])
            DisplayName = ([string]$user.profile.displayName)
            GivenName = ([string]$user.profile.firstName)
            Surname = ([string]$user.profile.lastName)
            Enabled = ([string]$user.status -eq 'ACTIVE')
        }
        New-TestIdentity @identityArgs
    }
    [PSCustomObject]@{
        PSTypeName = 'OktaIdentitySnapshot'
        Provider = 'Okta'
        Target = $connection.OrgUrl
        Identities = @($identities)
    }
}
