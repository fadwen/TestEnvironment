function Get-EntraIdentitySnapshot {
    <#
    .SYNOPSIS
        Reads the tenant's seeded members as identities for Compare-TestEnvironment
    .DESCRIPTION
        The seeded users of the tenant, found as Test-EntraEnvironment finds them: one that was deleted
        and that Entra still lists is left out. The external identities are left out as well, because the
        login of an invited one is minted by Entra, and none of them is in another provider.

        The key is the UPN's local part with the seed prefix stripped, so
        ZZ-TEST-jnino@lab.example.com is jnino, which is what every other provider that keeps the
        shared logins calls the same person.
    .INPUTS
        None.

    .OUTPUTS
        EntraIdentitySnapshot with Provider, Target and Identities
    .EXAMPLE
        (Get-EntraIdentitySnapshot).Identities.Count
    #>
    [CmdletBinding()]
    [OutputType('EntraIdentitySnapshot')]
    param()

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection
    $identities = foreach ($user in @(Get-EntraSeededObject -Type Users -SkipDeleted -Connection $connection)) {
        if (Test-EntraExternalUser -User $user) { continue }
        $login = [string]$user.userPrincipalName
        $identityArgs = @{
            Provider = 'Entra'
            Login = $login
            Key = ConvertFrom-EntraSeedUpn -UserPrincipalName $login -Prefix $marker.Prefix
            DisplayName = ([string]$user.displayName)
            GivenName = ([string]$user.givenName)
            Surname = ([string]$user.surname)
            Enabled = $user.accountEnabled
        }
        New-TestIdentity @identityArgs
    }
    [PSCustomObject]@{
        PSTypeName = 'EntraIdentitySnapshot'
        Provider = 'Entra'
        Target = $connection.TenantId
        Identities = @($identities)
    }
}
