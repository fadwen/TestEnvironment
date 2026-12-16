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
        removed it, which is the desired end state either way. A vault that is not registered is
        the same. A lookup that failed, of the vault for any other reason or of the secret, as
        with a store that is locked, is an error, because the secret may still be there. So is a
        version of PowerShell that has no SecretManagement: the store is the user's and not the
        version's, and the secret can be in it.

        A store that is locked is unlocked first, with the published default passwords
        Unlock-TestSecretStore tries. A store with a password of its own has to be unlocked by the
        caller before the teardown, and is then left open.

    .PARAMETER VaultName
        The vault to remove the secret from

    .PARAMETER SecretName
        The secret's name within the vault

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
        [Parameter(Mandatory = $true)][string]$SecretName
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

    # Throws when the lookup itself failed, which the calling teardown reports: only a vault that
    # is not registered means there is nothing to remove.
    if (-not (Get-TestSecretVault -VaultName $VaultName)) {
        Write-Verbose "Vault '$VaultName' is not registered; nothing to remove."
        return $false
    }

    try {
        Unlock-TestSecretStore
    } catch {
        # None of the defaults opens it, and the lookup below would ask for the password at a
        # console. The store's own error, because the helper's names -VaultPassword, which a
        # teardown of a stored credential does not have.
        $cause = if ($_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                $cause, 'TestSecretStoreNotOpened',
                [System.Management.Automation.ErrorCategory]::OpenError, $VaultName))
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
