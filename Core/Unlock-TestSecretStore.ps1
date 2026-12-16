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

    The defaults are tried only on a store that is locked. Offering one is not harmless:
    SecretStore keeps a wrong one after declining it, so a store its user had opened with a
    password of their own would be locked by the attempt, and opening it again by hand would not
    help, because the next attempt would lock it again. When the state of the store cannot be
    read, the function ends and offers none.

    A store that has no password, or was never set up, is offered none, the caller's included: the
    first declines every one, and SecretStore would create the second with it. Neither is locked,
    so the function returns.

    Reading, writing and removing a secret all need the store open, and a locked store answers
    each with a prompt at a console, or an error about the secret. So every path that touches one
    calls this first. When the store is not opened, the function ends with an error that says why
    and names -VaultPassword, which SecretStore's own words do not. The caller ends there too, adds
    only its own context, and does not go on to the call that would prompt.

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

    $newFailure = {
        param([System.Management.Automation.ErrorRecord]$Cause)
        $reason = Get-TestErrorMessage -ErrorRecord $Cause
        $message = if ($VaultPassword) {
            "The SecretStore could not be opened with the password given as -VaultPassword: $reason."
        } else {
            # Said of both failures: the default passwords were declined, or none was offered
            # because the state of the store could not be read.
            "The SecretStore could not be opened: $reason. If it is locked with a password of its " +
            'own, pass it with -VaultPassword.'
        }
        [System.Management.Automation.ErrorRecord]::new(
            [System.InvalidOperationException]::new($message, $Cause.Exception), 'TestSecretStoreNotOpened',
            [System.Management.Automation.ErrorCategory]::OpenError, $null)
    }

    try {
        $storeState = Get-TestSecretStoreState
    } catch {
        $PSCmdlet.ThrowTerminatingError((& $newFailure $_))
    }
    if ($storeState.Authentication -ne 'Password') {
        Write-Verbose 'The store has no password, so none is offered to it.'
        return
    }
    if (-not $VaultPassword -and -not $storeState.Locked) {
        Write-Verbose 'The store is not locked, so no default password is offered to it.'
        return
    }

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

    $PSCmdlet.ThrowTerminatingError((& $newFailure $declined))
}
