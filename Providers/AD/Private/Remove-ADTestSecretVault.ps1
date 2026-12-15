function Remove-ADTestSecretVault {
    <#
    .SYNOPSIS
        Removes a SecretStore vault created for AD test environment

    .DESCRIPTION
        Deletes the secrets this module stored in a SecretStore vault, then unregisters the vault.
        Every vault of the user reads the same store, so a secret without this module's Source tag
        is left alone. A store that is locked is opened first. When a secret could not be removed, or
        the secrets could not be listed, the vault stays registered, because without it the next
        teardown would find nothing to remove and say nothing of what is left. Without -Force the
        command asks before each step. With -ResetSecretStore it also deletes every secret in the
        store, whoever stored it.

    .PARAMETER VaultName
        Name of the secret vault to remove. Defaults to "ADTestEnvironment"

    .PARAMETER VaultPassword
        Opens a SecretStore that is locked with a password of its own, so that the secrets can be
        removed. Without it this module's default password is tried, and those of the modules before
        it.

    .PARAMETER Force
        Removes the vault and resets the store without asking. -WhatIf still wins: under
        -Force -WhatIf nothing is removed or reset, and each step is reported instead.

    .PARAMETER ResetSecretStore
        Also deletes every secret in the user's SecretStore and leaves the store with no
        authentication, so it opens without a password. A locked store is reset as well, also when
        its password is not one that this module knows.
        WARNING: every SecretStore vault of the user shares that store, so this also deletes the
        secrets of other modules and tools.

    .PARAMETER GlobalVault
        The vault was created at AllUsers scope instead of CurrentUser scope.
        This parameter helps ensure proper vault removal.

    .EXAMPLE
        Remove-ADTestSecretVault

        Removes the default ADTestEnvironment vault

    .EXAMPLE
        Remove-ADTestSecretVault -ResetSecretStore

        Removes the default vault, then deletes every secret in the SecretStore and leaves it with
        no authentication

    .EXAMPLE
        Remove-ADTestSecretVault -VaultName "ProdVault" -ResetSecretStore -Force

        Removes a custom vault and empties and resets the SecretStore, without prompts

    .EXAMPLE
        Remove-ADTestSecretVault -GlobalVault -Force

        Removes a global vault (AllUsers scope) without prompts

    .INPUTS
        None.

    .OUTPUTS
        ADTestSecretVaultRemovalResult containing vault removal results

    .NOTES
        Author: Jeffrey Stuhr

        Security Notes:
        - The secrets this module stored in the vault are permanently deleted
        - With -ResetSecretStore, every secret in the store is permanently deleted
        - Vault configuration will be removed from the system
        - This operation cannot be undone
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('ADTestSecretVaultRemovalResult')]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$ResetSecretStore,

        [Parameter()]
        [switch]$GlobalVault
    )

    begin {
        # -Force means no question, not no ShouldProcess. A guard written as
        # "$Force -or ShouldProcess(...)" never consults ShouldProcess under -Force, so
        # -Force -WhatIf deleted the secrets and reset the per-user store that other modules
        # share. Silencing the question leaves ShouldProcess as the only gate, as
        # Remove-ADEnvironment does, so -WhatIf always wins.
        if ($Force) {
            $ConfirmPreference = 'None'
        }

        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting Remove-ADTestSecretVault - CorrelationId: $correlationId"

        $result = @{
            PSTypeName = 'ADTestSecretVaultRemovalResult'
            CorrelationId = $correlationId
            VaultName = $VaultName
            VaultExists = $false
            VaultRemoved = $false
            SecretsRemoved = 0
            SecretStoreReset = $false
            Errors = [System.Collections.Generic.List[string]]::new()
            Warnings = [System.Collections.Generic.List[string]]::new()
        }
    }

    process {
        try {
            # -GlobalVault has to be read here, not merely declared. New-ADTestSecretVault
            # creates an AllUsers scope vault only when elevated, and that registration is
            # machine-wide, so removing it needs the same elevation. The switch was
            # previously declared, documented with its own example, and threaded all the way
            # down from Remove-ADEnvironment - and then never read. An unelevated global
            # teardown therefore failed with whatever error SecretManagement happened to
            # raise, instead of the clear warning the creation path gives.
            if ($GlobalVault) {
                if (Test-ADTestAdministrator) {
                    Write-Verbose 'Removing global vault (AllUsers scope) as administrator'
                } else {
                    $notAdmin = 'GlobalVault requested but not running as administrator - ' +
                    'an AllUsers scope vault cannot be unregistered'
                    Write-Warning $notAdmin
                    $result.Warnings.Add($notAdmin)
                }
            }

            # Check if SecretStore modules are available
            $modulesAvailable = $true
            try {
                Import-Module Microsoft.PowerShell.SecretManagement -Force -ErrorAction Stop
                Import-Module Microsoft.PowerShell.SecretStore -Force -ErrorAction Stop
                Write-Verbose "SecretStore modules imported successfully"
            } catch {
                $modulesAvailable = $false
                $result.Warnings.Add("SecretStore modules not available - vault may not exist")
                Write-Verbose "SecretStore modules not available: $($_.Exception.Message)"
            }

            if ($modulesAvailable) {
                # Check if vault exists. A lookup that failed is recorded as an error and is not
                # read as a vault that was already removed.
                $existingVault = $null
                $lookupFailed = $false
                $vaultApproved = $false
                # What this module stored and could not remove. An error unless the reset below
                # empties the store.
                $notCleared = [System.Collections.Generic.List[string]]::new()
                try {
                    $existingVault = Get-TestSecretVault -VaultName $VaultName
                } catch {
                    $lookupFailed = $true
                    $result.Errors.Add("Could not look for vault '$VaultName': $($_.Exception.Message)")
                }

                if ($existingVault) {
                    $result.VaultExists = $true
                    Write-Verbose "Found vault '$VaultName' - proceeding with removal"

                    try {
                        # Delete the secrets before unregistering the vault.
                        #
                        # Unregister-SecretVault does NOT remove them. It removes the vault
                        # REGISTRATION; the secrets stay in the SecretStore backing store
                        # indefinitely. The previous version counted them, reported that
                        # number as SecretsRemoved, and deleted none - so a teardown claimed
                        # to have cleaned up and left everything behind. Every run since the
                        # module was written has been accumulating them.
                        #
                        # Filtered on the Source metadata that Set-ADTestPasswordSecret
                        # stamps, and NOT on everything the vault can enumerate. SecretStore
                        # is a single store per user: every registered vault name sees the
                        # SAME secrets, so deleting all of them would destroy secrets that
                        # belong to other vaults and other tools.
                        #
                        # Enumeration is attempted whether or not -Force was passed. It was
                        # previously skipped under -Force to avoid a password prompt, which
                        # meant the common unattended path never cleaned anything at all. A
                        # store with a password is locked in every new session, so the helper
                        # opens it first.
                        $ownedSecrets = @()

                        try {
                            $lookup = @{ VaultName = $VaultName; VaultPassword = $VaultPassword }
                            $ownedSecrets = @(Get-ADTestVaultSecretInfo @lookup |
                                    Where-Object {
                                        $_.Metadata -and $_.Metadata['Source'] -eq 'ADTestEnvironment'
                                    })
                            Write-Verbose "Vault reports $($ownedSecrets.Count) secret(s) created by this module"
                        } catch {
                            $notCleared.Add("Could not enumerate secrets in '$VaultName': " +
                                "$($_.Exception.Message)")
                        }

                        $secretCountMsg = if ($ownedSecrets.Count -gt 0) {
                            "$($ownedSecrets.Count) secrets"
                        } else {
                            'contents'
                        }

                        $vaultAction = "Remove vault and $secretCountMsg"
                        if ($PSCmdlet.ShouldProcess("SecretStore Vault: $VaultName", $vaultAction)) {
                            $vaultApproved = $true
                            # SecretsRemoved counts what was actually deleted, not what was
                            # found. The two differing is the whole reason this was wrong.
                            foreach ($secret in $ownedSecrets) {
                                try {
                                    Remove-Secret -Name $secret.Name -Vault $VaultName -ErrorAction Stop
                                    $result.SecretsRemoved++
                                } catch {
                                    $notCleared.Add("Could not remove secret '$($secret.Name)': " +
                                        "$($_.Exception.Message)")
                                }
                            }

                            Write-Verbose "Removed $($result.SecretsRemoved) secret(s) created by this module"
                        } else {
                            Write-Verbose "Vault removal cancelled by ShouldProcess"
                        }

                    } catch {
                        $errorMsg = "Failed to remove vault '$VaultName': $($_.Exception.Message)"
                        $result.Errors.Add($errorMsg)
                        Write-Error $errorMsg
                    }
                } elseif (-not $lookupFailed) {
                    Write-Verbose "Vault '$VaultName' does not exist - nothing to remove"
                    $result.Warnings.Add("Vault '$VaultName' was not found (may have been already removed)")
                }

                # Reset-SecretStore deletes every secret in the store as well as its configuration,
                # so the action says both: it is the line -WhatIf prints. It is not attempted
                # after a lookup that failed, as Remove-ADEnvironment does not attempt it: a
                # store that could not be read is not one to wipe.
                if ($ResetSecretStore -and -not $lookupFailed) {
                    try {
                        Write-Verbose "Resetting SecretStore configuration..."

                        # A locked store is configured, and one that could not be read arrives in
                        # the catch below: neither is a store with nothing to reset.
                        $storeState = Get-TestSecretStoreState

                        if ($storeState.Configured) {
                            $resetTarget = 'SecretStore shared by every vault of this user'
                            $resetAction = 'Delete every secret in the store and reset it to no authentication'
                            if ($PSCmdlet.ShouldProcess($resetTarget, $resetAction)) {
                                # Reset SecretStore using proper parameters
                                try {
                                    # Try to reset with the known default password and set to no authentication
                                    $defaultPassword = Get-ADTestDefaultVaultPassword
                                    $resetArgs = @{
                                        Password = $defaultPassword
                                        Authentication = 'None'
                                        Interaction = 'None'
                                        Force = $true
                                        ErrorAction = 'Stop'
                                    }
                                    Reset-SecretStore @resetArgs
                                    Write-Verbose "SecretStore reset with known password to no authentication"
                                } catch {
                                    # If that fails, try resetting to no authentication
                                    # without specifying the current password
                                    Write-Verbose "Trying alternative reset method: $($_.Exception.Message)"
                                    $fallbackArgs = @{
                                        Authentication = 'None'
                                        Interaction = 'None'
                                        Force = $true
                                        ErrorAction = 'Stop'
                                    }
                                    Reset-SecretStore @fallbackArgs
                                    Write-Verbose "SecretStore reset to no authentication"
                                }

                                $result.SecretStoreReset = $true
                                Write-Verbose ("Successfully reset SecretStore configuration (no authentication " +
                                    "required)")
                            } else {
                                Write-Verbose "SecretStore reset cancelled by ShouldProcess"
                            }
                        } else {
                            Write-Verbose "SecretStore is not configured - nothing to reset"
                        }
                    } catch {
                        $errorMsg = "Failed to reset SecretStore configuration: $($_.Exception.Message)"
                        $result.Errors.Add($errorMsg)
                        Write-Warning $errorMsg
                    }
                }

                # Last, because the registration is what the next teardown finds the secrets by. It
                # goes when every secret is gone: removed above, or with the whole store.
                if ($notCleared.Count -gt 0 -and -not $result.SecretStoreReset) {
                    $result.Errors.AddRange($notCleared)
                    if ($vaultApproved) {
                        $result.Errors.Add("Vault '$VaultName' stays registered, because secrets of this module " +
                            'are left in it. Put the cause right and run the teardown again, with ' +
                            '-VaultPassword when the store is locked. A secret that can no longer be decrypted ' +
                            "cannot be removed that way: Unregister-SecretVault -Name '$VaultName' drops the " +
                            'registration alone, and -ResetSecretStore deletes every secret in the store, ' +
                            'those of other tools too.')
                    }
                } elseif ($vaultApproved) {
                    try {
                        Unregister-SecretVault -Name $VaultName -ErrorAction Stop
                        $result.VaultRemoved = $true
                        Write-Verbose "Successfully removed vault: $VaultName"
                    } catch {
                        $errorMsg = "Failed to remove vault '$VaultName': $($_.Exception.Message)"
                        $result.Errors.Add($errorMsg)
                        Write-Error $errorMsg
                    }
                }
            }

        } catch {
            $errorMsg = "Failed to remove AD test secret vault: $($_.Exception.Message)"
            $result.Errors.Add($errorMsg)
            Write-Error $errorMsg
        }
    }

    end {
        Write-Verbose "Completed Remove-ADTestSecretVault - CorrelationId: $correlationId"
        return [PSCustomObject](Complete-TestResult -Result $result)
    }
}
