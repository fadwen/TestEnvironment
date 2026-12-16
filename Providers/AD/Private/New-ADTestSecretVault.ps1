function New-ADTestSecretVault {
    <#
    .SYNOPSIS
        Creates or configures a SecretStore vault for AD test environment passwords

    .DESCRIPTION
        Registers a SecretStore vault for the AD test environment passwords. A vault is a name for the
        one SecretStore of the user: it has no password of its own, and every vault of the user reads
        the same secrets.

        Only a store that was never set up is configured: with -VaultPassword when one is given, and
        with no authentication otherwise, so that an unattended run can read it. A store that exists
        keeps its configuration, because other modules share it. When the store cannot be set up the
        command ends with the error and registers no vault, because no secret could be written to it.

    .PARAMETER VaultName
        Name of the secret vault to create. Defaults to "ADTestEnvironment"

    .PARAMETER VaultPassword
        The password of the SecretStore. It opens a store that is locked, and a store that was never
        set up gets it as its password. Without it the defaults of this module and the ones before it
        are tried on a locked store, and a new store has no password. A store that exists without a
        password does not get one.

    .PARAMETER NoDefaultPassword
        Does not try the default passwords on a locked store. Without -VaultPassword the call then
        fails on one.

    .PARAMETER Force
        Force recreation of the vault if it already exists

    .PARAMETER GlobalVault
        Create vault at AllUsers scope instead of CurrentUser scope.
        Requires administrative privileges for optimal security.

    .EXAMPLE
        New-ADTestSecretVault

        Registers the ADTestEnvironment vault. A new store is set up without a password.

    .EXAMPLE
        New-ADTestSecretVault -VaultName "ProdVault" -VaultPassword $securePass

        Registers a vault with a name of its own, in a store that has, or is given, that password

    .EXAMPLE
        New-ADTestSecretVault -Force

        Recreates the vault even if it already exists

    .EXAMPLE
        New-ADTestSecretVault -GlobalVault

        Creates a global vault (AllUsers scope) - requires admin privileges

    .INPUTS
        None.

    .OUTPUTS
        ADTestSecretVaultResult containing vault creation results

    .NOTES
        Author: Jeffrey Stuhr

        Security Notes:
        - A new store has no password unless -VaultPassword is given. SecretStore encrypts its file
          in both cases.
        - Vault is created at computer level for shared access when running as admin
        - Requires administrative privileges for optimal security
    #>

    # Exception to FUN-30: the one caller, Save-ADTestServiceAccountPassword, asks ShouldProcess
    # before it stores anything, through Invoke-ADTestSecretStoreOrchestration. A second question
    # here would ask -Confirm twice for one vault.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Its one caller asks ShouldProcess first; see the FUN-30 exception above.')]
    [CmdletBinding()]
    [OutputType('ADTestSecretVaultResult')]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$NoDefaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$GlobalVault
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestSecretVault - CorrelationId: $correlationId"

        $result = @{
            PSTypeName = 'ADTestSecretVaultResult'
            CorrelationId = $correlationId
            VaultName = $VaultName
            VaultCreated = $false
            VaultExists = $false
            VaultConfigured = $false
            IsDefault = $false
            Errors = [System.Collections.Generic.List[string]]::new()
            Warnings = [System.Collections.Generic.List[string]]::new()
        }

        # The error this command ends with. ThrowTerminatingError and not throw, which a caller's
        # -ErrorAction SilentlyContinue switches off outside a try: the next statement would then run,
        # and one of them resets the store.
        $newFailure = {
            param(
                [string]$Message,
                [string]$Id,
                [System.Management.Automation.ErrorCategory]$Category,
                [System.Management.Automation.ErrorRecord]$Cause
            )
            $inner = if ($null -ne $Cause) { $Cause.Exception } else { $null }
            [System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($Message, $inner), $Id, $Category, $VaultName)
        }

        # Ensure SecretStore modules are available
        try {
            Import-Module Microsoft.PowerShell.SecretManagement -Force -ErrorAction Stop
            Import-Module Microsoft.PowerShell.SecretStore -Force -ErrorAction Stop
            Write-Verbose "SecretStore modules imported successfully"
        } catch {
            $message = ('The Microsoft.PowerShell.SecretManagement and Microsoft.PowerShell.SecretStore ' +
                'modules could not be imported. Install both with Install-Module <name> -Scope CurrentUser ' +
                "and run the command again. Error: $($_.Exception.Message)")
            $PSCmdlet.ThrowTerminatingError(
                (& $newFailure $message 'ADTestSecretStoreModuleMissing' 'NotInstalled' $_))
        }

        # SecretStore configuration is per USER, not per vault, and it is shared with every
        # other module that registers a vault against it - OktaTestEnvironment and
        # EntraTestEnvironment both do, and both need Authentication = Password.
        #
        # This module prefers a passwordless store, but it must NOT impose that on a store it
        # did not configure: doing so re-encrypts the shared store and breaks the credentials
        # those modules keep in it. So the preference applies only when nothing has configured
        # the store yet, and otherwise whatever is found is adapted to.
        #
        # The store's own configuration is what decides that, and not whether the vaults can be
        # listed: a registry that could not be read says nothing about the store.
        try {
            $storeState = Get-TestSecretStoreState
        } catch {
            $message = ('Could not read the SecretStore configuration, so nothing was configured or ' +
                "registered: $(Get-TestErrorMessage -ErrorRecord $_)")
            $PSCmdlet.ThrowTerminatingError((& $newFailure $message 'ADTestSecretStoreUnreadable' 'ReadError' $_))
        }
        $storeAuthentication = $storeState.Authentication

        if ($storeState.Configured) {
            Write-Verbose ("SecretStore is already configured (Authentication: $storeAuthentication); " +
                'leaving it as it is, because the store is shared per user.')
        } elseif (Test-TestSecretStoreFile) {
            # A reset deletes every secret of a store that exists, so the file decides as well as the
            # state, and the reset is in the other branch.
            $message = ('SecretStore reports that it was never set up, and its file exists. Nothing was ' +
                'configured or registered, because setting it up would delete the secrets in it.')
            $PSCmdlet.ThrowTerminatingError(
                (& $newFailure $message 'ADTestSecretStoreFileExists' 'ResourceExists'))
        } else {
            # Reset-SecretStore and not Set-SecretStoreConfiguration, which first creates a new store
            # with a password and asks for it, and so fails where nobody can be asked. A reset sets a
            # new store up without a question.
            try {
                $storeAuthentication = if ($VaultPassword) { 'Password' } else { 'None' }
                Write-Verbose "Setting up SecretStore (Authentication: $storeAuthentication)..."
                $newStoreArgs = @{
                    Authentication = $storeAuthentication
                    Interaction = 'None'
                    Scope = 'CurrentUser'
                    Force = $true
                    Confirm = $false
                    WarningAction = 'SilentlyContinue'
                    ErrorAction = 'Stop'
                }
                if ($VaultPassword) {
                    $newStoreArgs['Password'] = $VaultPassword
                }
                Reset-SecretStore @newStoreArgs
                Write-Verbose 'Set up SecretStore.'
            } catch {
                # Ends the step, like a store that could not be unlocked below: a vault registered over
                # a store that was not set up takes no secret, and would be reported as ready.
                $message = ('Could not set up SecretStore, so no vault was registered: ' +
                    "$(Get-TestErrorMessage -ErrorRecord $_)")
                $PSCmdlet.ThrowTerminatingError(
                    (& $newFailure $message 'ADTestSecretStoreNotSetUp' 'InvalidOperation' $_))
            }
        }

        # A store this module did not configure may require a password, in which case it has to
        # be unlocked before any secret can be written. Failing here is fatal rather than a
        # warning: every Set-Secret afterwards would otherwise fail one at a time with a message
        # about the secret rather than about the locked store.
        if ($storeAuthentication -eq 'Password') {
            if (-not $VaultPassword -and $NoDefaultPassword -and $storeState.Locked) {
                $message = ('SecretStore on this machine requires a password and none was supplied. The store ' +
                    'is shared per user with OktaTestEnvironment and EntraTestEnvironment; if one of those ' +
                    'configured it, pass -VaultPassword with that password.')
                $PSCmdlet.ThrowTerminatingError(
                    (& $newFailure $message 'ADTestSecretStoreLocked' 'AuthenticationError'))
            }

            try {
                # Tries the defaults of this module and the ones before it, and none of them on a
                # store that is open: a wrong password locks it.
                Unlock-TestSecretStore -VaultPassword $VaultPassword
                Write-Verbose 'The shared SecretStore is open.'
            } catch {
                $message = ("Could not unlock SecretStore: $(Get-TestErrorMessage -ErrorRecord $_). " +
                    'The store is per user and shared, and its password is not the one given or, when none ' +
                    'was given, not a default of this module or of ADTestEnvironment, OktaTestEnvironment ' +
                    'and EntraTestEnvironment before it. Pass -VaultPassword with the existing password.')
                $PSCmdlet.ThrowTerminatingError(
                    (& $newFailure $message 'ADTestSecretStoreNotUnlocked' 'AuthenticationError' $_))
            }
        }
    }

    process {
        # Set when a lookup failed, so that the catch below passes it on as that and not as a vault
        # that could not be created.
        $lookupFailure = $null
        $newLookupFailure = {
            param([string]$Message, [System.Management.Automation.ErrorRecord]$Cause)
            $fullMessage = "${Message}: $($Cause.Exception.Message)"
            & $newFailure $fullMessage 'ADTestSecretVaultLookupFailed' 'ReadError' $Cause
        }

        try {
            # A lookup that failed ends the step, rather than going on to create a vault that may
            # well exist.
            try {
                $existingVault = Get-TestSecretVault -VaultName $VaultName
            } catch {
                $lookupFailure = & $newLookupFailure (
                    "Could not look up SecretStore vault '$VaultName', so nothing was created") $_
                throw $lookupFailure
            }

            if ($existingVault) {
                $result.VaultExists = $true
                Write-Verbose "Vault '$VaultName' already exists"

                if (-not $Force) {
                    Write-Verbose "Vault exists and Force not specified - skipping creation"
                    $result.VaultConfigured = $true
                    $result.Warnings.Add("Vault '$VaultName' already exists. Use -Force to recreate.")
                    return [PSCustomObject](Complete-TestResult -Result $result)
                } else {
                    Write-Verbose "Force specified - removing existing vault"
                    try {
                        Unregister-SecretVault -Name $VaultName -ErrorAction Stop
                        Write-Verbose "Successfully removed existing vault: $VaultName"
                    } catch {
                        $errorMsg = "Failed to remove existing vault '$VaultName': $($_.Exception.Message)"
                        $result.Errors.Add($errorMsg)
                        throw $errorMsg
                    }
                }
            }

            # No password here: SecretStore reads none from the parameters of a vault, and a password is
            # the store's, set or used above.
            $vaultParams = @{}

            # Configure vault scope based on GlobalVault parameter
            if ($GlobalVault) {
                # Shared with Remove-ADTestSecretVault. This check used to be inlined here
                # and absent there, which is how the remove side's -GlobalVault ended up
                # declared but never read.
                if (Test-ADTestAdministrator) {
                    Write-Verbose "Creating global vault (AllUsers scope) - running as administrator"
                    $vaultParams.Scope = 'AllUsers'
                } else {
                    Write-Warning ("GlobalVault requested but not running as administrator - using CurrentUser " +
                        "scope instead")
                    $vaultParams.Scope = 'CurrentUser'
                    $result.Warnings.Add("GlobalVault requested but not running as administrator - vault " +
                        "created for current user only")
                }
            } else {
                Write-Verbose "Creating user-specific vault (CurrentUser scope)"
                $vaultParams.Scope = 'CurrentUser'
            }

            # Create the vault
            Write-Verbose "Creating SecretStore vault: $VaultName"
            try {
                $registerSecretVaultArgs = @{
                    Name = $VaultName
                    ModuleName = 'Microsoft.PowerShell.SecretStore'
                    VaultParameters = $vaultParams
                    ErrorAction = 'Stop'
                }
                Register-SecretVault @registerSecretVaultArgs

                $result.VaultCreated = $true
                $result.VaultConfigured = $true
                Write-Verbose "Successfully created SecretStore vault: $VaultName"
            } catch {
                $errorMsg = "Failed to create SecretStore vault '$VaultName': $($_.Exception.Message)"
                $result.Errors.Add($errorMsg)
                throw $errorMsg
            }

            # Verify vault creation. The vault is registered by now, so a lookup that failed says
            # that, and not that the vault was not created.
            try {
                $newVault = Get-TestSecretVault -VaultName $VaultName
            } catch {
                $lookupFailure = & $newLookupFailure (
                    "SecretStore vault '$VaultName' was registered, but could not be looked up afterwards") $_
                throw $lookupFailure
            }
            if ($newVault) {
                Write-Verbose "Vault creation verified successfully"

                # The default vault is shared with every other module of this user. A listing that
                # failed is no reason to take the default from whichever vault holds it, so the
                # default is then left as it is.
                $defaultKnown = $true
                $defaultVault = $null
                try {
                    $defaultVault = Get-SecretVault -ErrorAction Stop | Where-Object { $_.IsDefault -eq $true }
                } catch {
                    $defaultKnown = $false
                    $listingMessage = ('Could not list the registered vaults, so the default vault was left ' +
                        "as it is: $($_.Exception.Message)")
                    $result.Warnings.Add($listingMessage)
                    Write-Warning $listingMessage
                }
                if ($defaultKnown -and (-not $defaultVault -or $defaultVault.Name -eq $VaultName)) {
                    try {
                        Set-SecretVaultDefault -Name $VaultName -ErrorAction Stop
                        $result.IsDefault = $true
                        Write-Verbose "Set '$VaultName' as default secret vault"
                    } catch {
                        $result.Warnings.Add("Failed to set as default vault: $($_.Exception.Message)")
                        Write-Warning "Failed to set '$VaultName' as default vault: $($_.Exception.Message)"
                    }
                }
            } else {
                $errorMsg = "Vault creation succeeded but vault verification failed"
                $result.Errors.Add($errorMsg)
                throw $errorMsg
            }

        } catch {
            if ($null -ne $lookupFailure) {
                $PSCmdlet.ThrowTerminatingError($lookupFailure)
            }
            $errorMsg = "Failed to create AD test secret vault: $($_.Exception.Message)"
            $result.Errors.Add($errorMsg)
            Write-Error $errorMsg -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed New-ADTestSecretVault - CorrelationId: $correlationId"
        return [PSCustomObject](Complete-TestResult -Result $result)
    }
}
