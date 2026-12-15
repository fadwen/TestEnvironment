function Invoke-ADTestSecretStoreOrchestration {
    <#
    .SYNOPSIS
        Creates the SecretStore vault and stores the passwords for the AD seed

    .DESCRIPTION
        Handles all SecretStore operations including:
        - Prerequisites verification
        - Vault creation and configuration
        - Password storage in SecretStore

        This function separates SecretStore orchestration from service account creation
        to maintain single responsibility principle.

    .PARAMETER PasswordData
        Array of password objects to store in the vault.
        Expected format: @{ AccountName = "name"; Password = "password" }

    .PARAMETER VaultName
        Name of the secret vault to create/use. Defaults to "ADTestEnvironment"

    .PARAMETER VaultPassword
        The password of the SecretStore: it opens a locked store, and a store that was never set up
        gets it. Without it the module's defaults are tried, and a new store has no password.

    .PARAMETER GlobalVault
        Create vault at AllUsers scope instead of CurrentUser scope.
        Requires administrative privileges.

    .PARAMETER CorrelationId
        Correlation ID for tracking related operations

    .EXAMPLE
        Invoke-ADTestSecretStoreOrchestration -PasswordData $passwords -VaultName "TestVault"

        Creates vault and stores passwords

    .EXAMPLE
        Invoke-ADTestSecretStoreOrchestration -PasswordData $passwords -GlobalVault

        Creates global vault and stores passwords

    .INPUTS
        None.

    .OUTPUTS
        ADTestSecretStoreResult containing orchestration results. PasswordsStored is how many of the
        TotalPasswords the vault now holds, and SecretResult is what Set-ADTestPasswordSecret
        returned, with the skipped entries and their reasons.

    .NOTES
        Author: Jeffrey Stuhr

        Security Notes:
        - Validates SecretStore prerequisites before proceeding
        - Creates vault with appropriate scope and security
        - Stores passwords securely using SecretStore APIs
    #>

    [CmdletBinding()]
    [OutputType('ADTestSecretStoreResult')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNull()]
        [array]$PasswordData,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$GlobalVault,

        [Parameter()]
        [ValidateNotNull()]
        [System.Guid]$CorrelationId = [System.Guid]::NewGuid()
    )

    begin {
        Write-Verbose "Starting Invoke-ADTestSecretStoreOrchestration - CorrelationId: $CorrelationId"

        $result = @{
            PSTypeName = 'ADTestSecretStoreResult'
            CorrelationId = $CorrelationId
            VaultName = $VaultName
            VaultCreated = $false
            VaultConfigured = $false
            PasswordsStored = 0
            TotalPasswords = $PasswordData.Count
            Errors = [System.Collections.Generic.List[string]]::new()
            Warnings = [System.Collections.Generic.List[string]]::new()
            VaultResult = $null
            SecretResult = $null
        }
    }

    process {
        try {
            # Step 1: Verify SecretStore prerequisites
            Write-Verbose "Verifying SecretStore prerequisites..."
            $prereqResult = Test-ADTestSecretStorePrerequisite
            if (-not $prereqResult.AllModulesAvailable) {
                throw "SecretStore prerequisites not satisfied: $($prereqResult.Errors -join '; ')"
            }
            Write-Verbose "SecretStore prerequisites verified successfully"

            # Step 2: Create/configure vault
            Write-Verbose "Creating/configuring SecretStore vault: $VaultName"
            $vaultParams = @{
                VaultName = $VaultName
                GlobalVault = $GlobalVault
            }

            # Without a password the vault falls back to the module's documented default.
            if ($VaultPassword) {
                $vaultParams.VaultPassword = $VaultPassword
            }

            $vaultResult = New-ADTestSecretVault @vaultParams
            $result.VaultResult = $vaultResult

            if ($vaultResult.Errors.Count -gt 0) {
                throw "Failed to create/configure vault: $($vaultResult.Errors -join '; ')"
            }

            $result.VaultCreated = $vaultResult.VaultCreated
            $result.VaultConfigured = $vaultResult.VaultConfigured
            Write-Verbose "Vault operation completed successfully"

            # Step 3: Store passwords in vault
            Write-Verbose "Storing $($PasswordData.Count) passwords in SecretStore vault..."
            $adTestPasswordSecretArgs = @{
                PasswordData = $PasswordData
                VaultName = $VaultName
                CorrelationId = $CorrelationId
            }
            $secretResult = Set-ADTestPasswordSecret @adTestPasswordSecretArgs
            $result.SecretResult = $secretResult
            # Before the error check, so a run that stored some and failed others still says
            # how many the vault holds.
            $result.PasswordsStored = [int]$secretResult.TotalStored

            if ($secretResult.Errors.Count -gt 0) {
                throw "Failed to store passwords in vault: $($secretResult.Errors -join '; ')"
            }

            Write-Verbose "Stored $($result.PasswordsStored) of $($PasswordData.Count) passwords in vault"

            # Collect any warnings from sub-operations
            if ($vaultResult.Warnings.Count -gt 0) {
                $result.Warnings.AddRange([string[]]@($vaultResult.Warnings))
            }
            if ($secretResult.Warnings.Count -gt 0) {
                $result.Warnings.AddRange([string[]]@($secretResult.Warnings))
            }

        } catch {
            $errorMsg = "SecretStore orchestration failed: $($_.Exception.Message)"
            # Returned in Errors and not written as an error: under Stop an error would end the
            # function and lose the result, whose count says how many passwords the vault
            # holds. Save-ADTestServiceAccountPassword, the one caller, warns with these.
            $result.Errors.Add($errorMsg)
            Write-Verbose $errorMsg
        }
    }

    end {
        Write-Verbose "Completed Invoke-ADTestSecretStoreOrchestration - CorrelationId: $CorrelationId"
        return [PSCustomObject](Complete-TestResult -Result $result)
    }
}
