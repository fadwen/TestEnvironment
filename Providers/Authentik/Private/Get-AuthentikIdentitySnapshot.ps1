function Get-AuthentikIdentitySnapshot {
    <#
    .SYNOPSIS
        Reads the instance's seeded users as identities for Compare-TestEnvironment
    .DESCRIPTION
        The users teardown would find, the module's own service account left out. The key is the
        username as stored, which the seed never prefixes, so it is the shared login. Authentik
        keeps one name field, so the display name is compared and there is no given name or
        surname to fall back to.
    .INPUTS
        None.

    .OUTPUTS
        AuthentikIdentitySnapshot with Provider, Target and Identities
    .EXAMPLE
        (Get-AuthentikIdentitySnapshot).Identities.Count
    #>
    [CmdletBinding()]
    [OutputType('AuthentikIdentitySnapshot')]
    param()

    $connection = Get-AuthentikConnection
    $identities = foreach ($user in @(Get-AuthentikSeededObject -Type Users -Connection $connection)) {
        $identity = @{
            Provider = 'Authentik'
            Login = [string]$user.username
            DisplayName = [string]$user.name
            Enabled = $user.is_active
        }
        New-TestIdentity @identity
    }
    [PSCustomObject]@{
        PSTypeName = 'AuthentikIdentitySnapshot'
        Provider = 'Authentik'
        Target = $connection.BaseUrl
        Identities = @($identities)
    }
}
