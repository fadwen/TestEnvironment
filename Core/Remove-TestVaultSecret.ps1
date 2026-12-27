function Remove-TestVaultSecret {
    <#
    .SYNOPSIS
        Deletes the service app secret from a SecretStore vault

    .DESCRIPTION
        Removes the named secret and leaves the vault itself alone. The vault may hold secrets
        put there by something else, and this module registering it does not make it this
        module's to delete.

        A missing secret is not an error. Teardown runs this after the app has been deleted, and
        the common reason for the secret being absent is that a previous teardown already
        removed it, which is the desired end state either way. A lookup that failed, of the vault
        or of the secret, as with a store that is locked, is an error, because the secret may
        still be there. So is a vault that is not registered, with the error id
        TestSecretVaultNotRegistered: Unregister-SecretVault drops the registration alone, and the
        secret stays in the store behind it, where only a vault that is registered again reaches
        it. The error does not decide which extension module that takes, because a vault this module
        did not register can have another than SecretStore. Registered with the wrong one, the vault
        would not hold the secret, and it would be taken for one that is gone.

        A version of PowerShell that has no SecretManagement is an error too: the store is the
        user's and not the version's, and the secret can be in it.

        A store that is locked is unlocked first, with -VaultPassword or, without it, with the
        published default passwords Unlock-TestSecretStore tries. It is then left open.

    .PARAMETER VaultName
        The vault to remove the secret from

    .PARAMETER SecretName
        The secret's name within the vault

    .PARAMETER VaultPassword
        The password of a SecretStore that has one of its own, in place of the defaults

    .INPUTS
        None.

    .OUTPUTS
        Boolean indicating whether a secret was actually removed

    .EXAMPLE
        Remove-TestVaultSecret -VaultName 'OktaTestEnvironment' -SecretName $name

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$VaultName,
        [Parameter(Mandatory = $true)][string]$SecretName,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    # Not a secret that is gone. The caller holds a pointer that was written where the module was
    # installed, and Windows PowerShell and PowerShell 7 have separate module folders over the one
    # store the user has, so the secret can be there and out of this session's reach.
    if (-not (Get-Module -ListAvailable -Name Microsoft.PowerShell.SecretManagement)) {
        $message = ("The secret '$SecretName' is in the SecretStore vault '$VaultName', but " +
            'Microsoft.PowerShell.SecretManagement is not installed for this version of PowerShell, so it ' +
            'could not be removed. Install it and Microsoft.PowerShell.SecretStore, or run this from the ' +
            'version of PowerShell that has them.')
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($message), 'TestSecretManagementNotInstalled',
                [System.Management.Automation.ErrorCategory]::NotInstalled, $VaultName))
    }

    Import-Module Microsoft.PowerShell.SecretManagement -ErrorAction Stop -Verbose:$false

    # Throws when the lookup itself failed, which the calling teardown reports.
    if (-not (Get-TestSecretVault -VaultName $VaultName)) {
        # Not a secret that is gone either: the registration is gone, and the store keeps the secret.
        $message = ("The vault '$VaultName' is not registered, and the secret '$SecretName' can still be in " +
            "the store behind it. Register the vault again with Register-SecretVault -Name '$VaultName' and " +
            'the extension module it had before, which is Microsoft.PowerShell.SecretStore for a vault that ' +
            'this module registered. Do that also when the store was reset since.')
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($message), 'TestSecretVaultNotRegistered',
                [System.Management.Automation.ErrorCategory]::ObjectNotFound, $VaultName))
    }

    try {
        Unlock-TestSecretStore -VaultPassword $VaultPassword
    } catch {
        # No password opened it, and the lookup below would ask for the password at a console.
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # -Name is a filter here: a name with no match is answered with nothing and no error, so an
    # error is a store that could not be read, and it is passed on like a failed vault lookup.
    if (-not (Get-SecretInfo -Name $SecretName -Vault $VaultName -ErrorAction Stop)) {
        Write-Verbose "Secret '$SecretName' is not present in '$VaultName'."
        return $false
    }

    if (-not $PSCmdlet.ShouldProcess("$VaultName\$SecretName", 'Delete the service app private key')) {
        return $false
    }

    Remove-Secret -Name $SecretName -Vault $VaultName -ErrorAction Stop
    Write-Verbose "Removed '$SecretName' from vault '$VaultName'."
    return $true
}
