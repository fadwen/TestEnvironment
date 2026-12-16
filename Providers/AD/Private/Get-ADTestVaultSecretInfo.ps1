function Get-ADTestVaultSecretInfo {
    <#
    .SYNOPSIS
        Lists the secrets in a SecretStore vault, opening the store first

    .DESCRIPTION
        A store with a password is locked in a new session, and answers even a listing with an
        error. It is opened first, through Unlock-TestSecretStore, as every other reader of a stored
        secret opens it: with -VaultPassword, or without it with this project's default passwords.

        A store that could not be opened ends the function, so that it is not read as a vault with no
        secrets, and before SecretStore asks for the password at a console.

    .PARAMETER VaultName
        The registered vault to list.

    .PARAMETER VaultPassword
        The password to open the store with, in place of the defaults.

    .PARAMETER Name
        Lists the secret of this name only. Nothing is written when there is none.

    .EXAMPLE
        Get-ADTestVaultSecretInfo -VaultName 'ADTestEnvironment'

        DESCRIPTION: Lists every secret the vault can see
        OUTPUT: One SecretInformation for each secret
        USE CASE: Before the secrets of this module are removed

    .INPUTS
        None.

    .OUTPUTS
        Microsoft.PowerShell.SecretManagement.SecretInformation

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType('Microsoft.PowerShell.SecretManagement.SecretInformation')]
    param(
        [Parameter(Mandatory)]
        [string]$VaultName,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [string]$Name
    )

    try {
        Unlock-TestSecretStore -VaultPassword $VaultPassword
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $lookup = @{ Vault = $VaultName; ErrorAction = 'Stop' }
    if ($Name) { $lookup['Name'] = $Name }
    try {
        $secrets = @(Get-SecretInfo @lookup)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $secrets
}
