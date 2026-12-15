function Unlock-TestSecretStore {
    <#
    .SYNOPSIS
    Opens the shared SecretStore with a given password or a published default

    .DESCRIPTION
    The store is per user and shared with everything that has ever configured it. Each of the
    three modules that preceded this one had its own default password, so a store one of them set
    up is one this module's default cannot open. Without a password these are tried in order: this
    module's default, then each of theirs. They are this project's own published lab defaults, so
    trying them weakens nothing, and the alternative is a credential that works and cannot be
    reached. A caller who names a password gets that password alone.

    Reading, writing and removing a secret all need the store open, and a locked store answers
    each with a prompt or an error about the secret. So every path that touches one calls this
    first. When no password opens the store, the function ends with SecretStore's own error. A
    store that needs no password declines every one of them the same way, so a caller that does
    not know which it has goes on, and takes the answer of the operation that follows.

    Where SecretStore is not installed there is nothing to unlock, and the function returns.

    .PARAMETER VaultPassword
    The password to open the store with, in place of the defaults.

    .EXAMPLE
    Unlock-TestSecretStore

    DESCRIPTION: Opens a store that one of the published defaults opens
    OUTPUT: None
    USE CASE: Before a secret is read or removed in a new session

    .EXAMPLE
    Unlock-TestSecretStore -VaultPassword $password

    DESCRIPTION: Opens the store with the caller's password and no other
    OUTPUT: None
    USE CASE: A store whose password is not one of the defaults

    .INPUTS
    None.

    .OUTPUTS
    None.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
        Justification = 'Published lab defaults, the ones Initialize-TestSecretVault configures a store with.')]
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    if (-not (Get-Module -ListAvailable -Name Microsoft.PowerShell.SecretStore)) {
        Write-Verbose 'SecretStore is not installed, so there is no store to unlock.'
        return
    }
    Import-Module Microsoft.PowerShell.SecretStore -ErrorAction SilentlyContinue -Verbose:$false

    $attempts = if ($VaultPassword) {
        @($VaultPassword)
    } else {
        foreach ($default in 'TestEnvironmentPassword', 'OktaTestEnvironmentPassword',
            'ADTestEnvironmentPassword', 'EntraTestEnvironmentPassword') {
            ConvertTo-SecureString -String $default -AsPlainText -Force
        }
    }

    $declined = $null
    foreach ($attempt in $attempts) {
        try {
            Unlock-SecretStore -Password $attempt -ErrorAction Stop
            return
        } catch {
            $declined = $_
            Write-Verbose "Unlock-SecretStore declined this password: $($_.Exception.Message)"
        }
    }

    $PSCmdlet.ThrowTerminatingError($declined)
}
