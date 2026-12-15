function Get-ADTestVaultSecretInfo {
    <#
    .SYNOPSIS
        Lists the secrets in a SecretStore vault, opening the store first

    .DESCRIPTION
        A store with a password is locked in a new session, and answers even a listing with an
        error. It is opened first, through Unlock-TestSecretStore, as every other reader of a stored
        secret opens it: with -VaultPassword, or without it with this project's default passwords.

        A store that could not be opened is not a failure by itself, because a store without a
        password declines one that is given and answers every lookup. Only a lookup that fails ends
        the function, so that it is not read as a vault with no secrets. The error then also gives
        the reason the store was not opened, because SecretStore's own words ask for a valid password
        and name no parameter to pass it with.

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

    $notOpened = $null
    try {
        Unlock-TestSecretStore -VaultPassword $VaultPassword
    } catch {
        $reason = Get-TestErrorMessage -ErrorRecord $_
        $notOpened = if ($VaultPassword) {
            "The SecretStore could not be opened with the password given as -VaultPassword: $reason."
        } else {
            # Said of both failures: the default passwords were declined, or none was offered
            # because the state of the store could not be read.
            "The SecretStore could not be opened: $reason. If it is locked with a password of its " +
            'own, pass it with -VaultPassword.'
        }
        Write-Verbose $notOpened
    }

    $lookup = @{ Vault = $VaultName; ErrorAction = 'Stop' }
    if ($Name) { $lookup['Name'] = $Name }
    try {
        $secrets = @(Get-SecretInfo @lookup)
    } catch {
        if (-not $notOpened) { $PSCmdlet.ThrowTerminatingError($_) }
        $message = "$notOpened The lookup in vault '$VaultName' failed: $($_.Exception.Message)"
        $exception = [System.InvalidOperationException]::new($message, $_.Exception)
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                $exception, 'ADTestSecretStoreNotOpened',
                [System.Management.Automation.ErrorCategory]::OpenError, $VaultName))
    }

    $secrets
}
