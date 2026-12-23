function Set-ADTestPasswordSecret {
    <#
    .SYNOPSIS
        Stores AD test environment passwords in a SecretStore vault

    .DESCRIPTION
        Takes password data and stores it securely in a specified SecretStore vault.
        Each password is stored as a SecureString with associated metadata.

    .PARAMETER PasswordData
        Array of objects containing password information to store.
        Each object should have: ServiceAccountName, Password (a SecureString), CreatedDate

    .PARAMETER VaultName
        Name of the secret vault to store passwords in. Defaults to "ADTestEnvironment"

    .PARAMETER CorrelationId
        Correlation ID for tracking related operations

    .PARAMETER OverwriteExisting
        Overwrite existing secrets with the same name

    .PARAMETER SecretNamePrefix
        Prefix for secret names. Defaults to service account name

    .EXAMPLE
        $passwordData = @(
            @{ ServiceAccountName = 'svc-app1'; Password = $appPassword; CreatedDate = Get-Date }
        )
        Set-ADTestPasswordSecret -PasswordData $passwordData

        Stores passwords in the default ADTestEnvironment vault

    .EXAMPLE
        Set-ADTestPasswordSecret -PasswordData $passwords -VaultName "ProdVault" -OverwriteExisting

        Stores passwords in a custom vault, overwriting any existing secrets

    .INPUTS
        None.

    .OUTPUTS
        ADTestPasswordSecretResult containing storage operation results. TotalStored is how many of the
        TotalPasswords the vault now holds; StoredSecrets, SkippedSecrets and FailedSecrets
        hold one entry for each password, and a skipped entry carries its SkipReason.

    .NOTES
        Author: Jeffrey Stuhr

        Secret Naming Convention:
        - Format: {ServiceAccountName}-{Timestamp}
        - Timestamp: yyyyMMdd-HHmmss
        - Ensures unique secret names and version tracking
    #>

    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType('ADTestPasswordSecretResult')]
    # Declared so -WhatIf and -Confirm bind and forward. Set-TestVaultSecret calls ShouldProcess
    # once per secret, which is the granularity worth confirming; prompting here as well would ask
    # twice for one write.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Forwards -WhatIf and -Confirm; Set-TestVaultSecret asks ShouldProcess per secret.')]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [array]$PasswordData,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [System.Guid]$CorrelationId = [System.Guid]::NewGuid(),

        [Parameter()]
        [switch]$OverwriteExisting,

        [Parameter()]
        [string]$SecretNamePrefix
    )

    begin {
        Write-Verbose "Starting Set-ADTestPasswordSecret - CorrelationId: $CorrelationId"

        # The dates are text in the metadata, and Get-ADTestPasswordFromVault picks the newest secret
        # by the text of StoredDate. The culture of the session would write other years under th-TH
        # and ar-SA, so the format and the culture are fixed.
        $culture = [System.Globalization.CultureInfo]::InvariantCulture
        $dateFormat = 'yyyy-MM-dd HH:mm:ss'

        $result = @{
            PSTypeName = 'ADTestPasswordSecretResult'
            CorrelationId = $CorrelationId
            VaultName = $VaultName
            TotalPasswords = $PasswordData.Count
            # The one count the callers read: how many of the passwords the vault now holds.
            TotalStored = 0
            StoredSecrets = [System.Collections.Generic.List[object]]::new()
            SkippedSecrets = [System.Collections.Generic.List[object]]::new()
            FailedSecrets = [System.Collections.Generic.List[object]]::new()
            Timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss', $culture)
            Errors = [System.Collections.Generic.List[string]]::new()
            Warnings = [System.Collections.Generic.List[string]]::new()
        }

        # Ensure SecretManagement module is available
        try {
            Import-Module Microsoft.PowerShell.SecretManagement -Force -ErrorAction Stop
            Write-Verbose "SecretManagement module imported successfully"
        } catch {
            throw ('The Microsoft.PowerShell.SecretManagement module could not be imported. Install it ' +
                'with Install-Module Microsoft.PowerShell.SecretManagement -Scope CurrentUser and run ' +
                "the command again. Error: $($_.Exception.Message)")
        }

        # A lookup that failed is said as such: "not found" would send the reader to look for a
        # vault that may well be there, rather than at the store that could not be read.
        try {
            $vault = Get-TestSecretVault -VaultName $VaultName
        } catch {
            $message = ("Could not look up SecretStore vault '$VaultName', so no password was stored: " +
                $_.Exception.Message)
            throw ([System.InvalidOperationException]::new($message, $_.Exception))
        }
        if (-not $vault) {
            # The orchestration runs the step that creates the vault before it calls this
            # function. All that is known here is that the vault is not registered now and that
            # nothing was stored, so that is all the message says, with the exported commands
            # that create the vault and store the passwords. Where the passwords of this run
            # are, and what to do about it, depends on -PassThru and -ExportPasswordFile, which
            # Save-ADTestServiceAccountPassword knows and says in its own warning.
            throw ("SecretStore vault '$VaultName' was not found after the step that creates it, so " +
                'no password was stored. New-ADTestServiceAccount -UseSecretStore, or ' +
                'New-TestEnvironment -UseSecretStore after Connect-TestEnvironment -Provider AD, ' +
                'creates the vault and stores the passwords on the run that creates the accounts.')
        }

        Write-Verbose "Using vault: $VaultName"
    }

    process {
        try {
            Write-Verbose "Processing $($PasswordData.Count) password entries"

            foreach ($entry in $PasswordData) {
                $secretResult = @{
                    ServiceAccount = $null
                    SecretName = $null
                    Success = $false
                    Error = $null
                    Skipped = $false
                    SkipReason = $null
                }

                try {
                    # Validate required properties
                    if (-not $entry.ServiceAccountName) {
                        $secretResult.SkipReason = "Missing ServiceAccountName"
                        $secretResult.Skipped = $true
                        $result.SkippedSecrets.Add([PSCustomObject]$secretResult)
                        $result.Warnings.Add("Skipping entry with missing ServiceAccountName")
                        Write-Warning "Skipping entry with missing ServiceAccountName"
                        continue
                    }

                    if ($entry.Password -isnot [System.Security.SecureString] -or $entry.Password.Length -eq 0) {
                        $secretResult.ServiceAccount = $entry.ServiceAccountName
                        # One wording for an absent password, an empty one and one that is text,
                        # the same as Export-ADTestPasswordDocumentation gives: a caller that
                        # still passes text should not be sent looking for a missing value.
                        $skipMessage = ('Skipping entry whose Password is not a non-empty SecureString ' +
                            "for account: $($entry.ServiceAccountName)")
                        $secretResult.SkipReason = 'Password is not a non-empty SecureString'
                        $secretResult.Skipped = $true
                        $result.SkippedSecrets.Add([PSCustomObject]$secretResult)
                        $result.Warnings.Add($skipMessage)
                        Write-Warning $skipMessage
                        continue
                    }

                    $secretResult.ServiceAccount = $entry.ServiceAccountName

                    # Create secret name.
                    #
                    # Always namespaced, because SecretStore vault registrations are aliases
                    # onto ONE per-user store rather than isolated containers - a secret
                    # written to one vault is readable from every other. Verified: a probe
                    # written to a vault named EntraTestEnvironment read back unchanged from a
                    # vault named OktaTestEnvironment. So a bare "<account>-<timestamp>" sits
                    # in the same namespace as every other module's secrets, and the vault name
                    # protects nothing.
                    if ($SecretNamePrefix) {
                        $secretName = "$SecretNamePrefix-$($entry.ServiceAccountName)-$($result.Timestamp)"
                    } else {
                        $secretName = "ADTestEnvironment-$($entry.ServiceAccountName)-$($result.Timestamp)"
                    }
                    $secretResult.SecretName = $secretName

                    # -Name is a filter: a name with no match is answered with nothing and no
                    # error, so an error is a store that could not be read. It fails this entry
                    # rather than letting the write replace a secret that may exist.
                    $secretInfoArgs = @{ Name = $secretName; Vault = $VaultName; ErrorAction = 'Stop' }
                    $existingSecret = Get-SecretInfo @secretInfoArgs
                    if ($existingSecret -and -not $OverwriteExisting) {
                        $secretResult.SkipReason = "Secret already exists (use -OverwriteExisting to replace)"
                        $secretResult.Skipped = $true
                        $result.SkippedSecrets.Add([PSCustomObject]$secretResult)
                        $result.Warnings.Add(("Secret '$secretName' already exists - skipping (use " +
                                '-OverwriteExisting to replace)'))
                        Write-Warning "Secret '$secretName' already exists - skipping"
                        continue
                    }

                    # Create metadata object
                    $metadata = @{
                        ServiceAccount = $entry.ServiceAccountName
                        CreatedDate = if ($entry.CreatedDate) {
                            $entry.CreatedDate.ToString($dateFormat, $culture)
                        } else {
                            (Get-Date).ToString($dateFormat, $culture)
                        }
                        StoredDate = (Get-Date).ToString($dateFormat, $culture)
                        CorrelationId = $CorrelationId.ToString()
                        Source = "ADTestEnvironment"
                    }

                    # Add optional metadata
                    if ($entry.Description) { $metadata.Description = $entry.Description }
                    if ($entry.Department) { $metadata.Department = $entry.Department }
                    if ($entry.ExpirationDate) {
                        $metadata.ExpirationDate = $entry.ExpirationDate.ToString($dateFormat, $culture)
                    }

                    # Store the secret
                    Write-Verbose "Storing secret: $secretName"
                    $storeArgs = @{
                        VaultName = $VaultName
                        SecretName = $secretName
                        Secret = $entry.Password
                        Metadata = $metadata
                    }
                    if (-not (Set-TestVaultSecret @storeArgs)) {
                        # -WhatIf, or a confirmation that was refused: nothing was stored, so
                        # the entry is not reported as stored.
                        $secretResult.SkipReason = 'The write was not confirmed'
                        $secretResult.Skipped = $true
                        $result.SkippedSecrets.Add([PSCustomObject]$secretResult)
                        $skipMessage = "Secret '$secretName' was not stored: the write was not confirmed"
                        $result.Warnings.Add($skipMessage)
                        # Under -WhatIf the what-if line has already said nothing was written.
                        if (-not $WhatIfPreference) { Write-Warning $skipMessage }
                        continue
                    }

                    $secretResult.Success = $true
                    $storedSecret = [PSCustomObject]@{
                        SecretName = $secretName
                        ServiceAccount = $entry.ServiceAccountName
                        StoredDate = Get-Date
                        Metadata = $metadata
                    }
                    $result.StoredSecrets.Add($storedSecret)

                    Write-Verbose "Successfully stored secret for: $($entry.ServiceAccountName)"

                } catch {
                    $errorMsg = ("Failed to store secret for '$($entry.ServiceAccountName)': " +
                        "$($_.Exception.Message)")
                    $secretResult.Error = $errorMsg
                    $result.FailedSecrets.Add([PSCustomObject]$secretResult)
                    $result.Errors.Add($errorMsg)
                    # A warning, as for a skipped entry. An error here ends the loop when the
                    # caller's error preference is Stop: the entries after this one are never
                    # tried and the result, with the count of what the vault did take, is
                    # lost. The failure is in Errors, which the caller turns into its error.
                    Write-Warning $errorMsg
                    continue
                }
            }

            # Summary
            $storedCount = $result.StoredSecrets.Count
            $result.TotalStored = $storedCount
            $skippedCount = $result.SkippedSecrets.Count
            $failedCount = $result.FailedSecrets.Count

            Write-Verbose ("Password storage complete - Stored: $storedCount, Skipped: $skippedCount, Failed: " +
                "$failedCount")

            if ($storedCount -eq 0 -and $failedCount -gt 0) {
                throw "No passwords were successfully stored. See errors for details."
            }

        } catch {
            $errorMsg = "Failed to store AD test passwords: $($_.Exception.Message)"
            $result.Errors.Add($errorMsg)
            Write-Error $errorMsg -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed Set-ADTestPasswordSecret - CorrelationId: $CorrelationId"
        return [PSCustomObject](Complete-TestResult -Result $result)
    }
}
