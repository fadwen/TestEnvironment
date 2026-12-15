function Get-ADTestPasswordFromVault {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Retrieves a stored password from the ADTestEnvironment SecretStore vault
    #>

    [CmdletBinding(DefaultParameterSetName = 'ByServiceAccount')]
    [OutputType([System.Security.SecureString], ParameterSetName = 'ByServiceAccount')]
    [OutputType([System.Security.SecureString], ParameterSetName = 'BySecretName')]
    [OutputType([string], ParameterSetName = 'ByServiceAccount')]
    [OutputType([string], ParameterSetName = 'BySecretName')]
    [OutputType('ADTestSecretInfo', ParameterSetName = 'ListSecrets')]
    param(
        [Parameter(ParameterSetName = 'ByServiceAccount', Mandatory = $true)]
        [string]$ServiceAccountName,

        [Parameter(ParameterSetName = 'BySecretName', Mandatory = $true)]
        [string]$SecretName,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [switch]$AsPlainText,

        [Parameter(ParameterSetName = 'ListSecrets')]
        [switch]$ListSecrets,

        [Parameter()]
        [switch]$IncludeExpired,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    begin {
        # Set-ADTestPasswordSecret writes the dates of the metadata in this culture.
        $culture = [System.Globalization.CultureInfo]::InvariantCulture
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting Get-ADTestPasswordFromVault - CorrelationId: $correlationId"
    }

    process {
        try {
            # Check if SecretManagement module is available
            if (-not (Get-Module -ListAvailable -Name Microsoft.PowerShell.SecretManagement)) {
                throw ('Microsoft.PowerShell.SecretManagement module is not installed. Install it using: ' +
                    'Install-Module Microsoft.PowerShell.SecretManagement')
            }

            # Stop, because a module that is installed and does not load leaves no Get-SecretVault, and
            # the lookup below would then answer that no vault is registered.
            Import-Module Microsoft.PowerShell.SecretManagement -Force -ErrorAction Stop

            # A lookup that failed is said as such, and not as a vault that is missing: the person
            # asking has usually seeded with the switch and has a vault, and "not found" would
            # send them to seed again.
            try {
                $vault = Get-TestSecretVault -VaultName $VaultName
            } catch {
                throw ([System.InvalidOperationException]::new(
                        ("Could not look up SecretStore vault '$VaultName': " + $_.Exception.Message),
                        $_.Exception))
            }
            if (-not $vault) {
                # The vault is filled by the run that creates the service accounts, and by
                # nothing else: a later run skips the accounts that exist and stores nothing. Most
                # people who get here have the accounts already, so the message says what to do then.
                throw ("SecretStore vault '$VaultName' not found. It is created only by the run that creates " +
                    'the service accounts: New-ADTestServiceAccount -UseSecretStore, or ' +
                    'New-TestEnvironment -UseSecretStore after Connect-TestEnvironment -Provider AD. ' +
                    'A run against accounts that already exist stores nothing: remove the seed with ' +
                    'Remove-TestEnvironment and seed again with the switch, or reset the passwords ' +
                    'of the accounts.')
            }

            # A store with a password is locked in a new session, and answers even a listing with an
            # error. It is opened as every other reader of a stored secret opens it.
            $notOpened = $null
            try {
                Unlock-TestSecretStore -VaultPassword $VaultPassword
            } catch {
                # Not a failure by itself: a store without a password declines one that is given and
                # answers every lookup. A lookup that fails below says this as well.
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

            # The one lookup of all three parameter sets. A failed one ends the command, so that it is
            # not read as an account or a name with no secret.
            $findSecret = {
                param([hashtable]$Filter)
                try {
                    Get-SecretInfo @Filter -Vault $VaultName -ErrorAction Stop
                } catch {
                    if (-not $notOpened) { throw }
                    throw ([System.InvalidOperationException]::new(
                            "$notOpened The lookup in vault '$VaultName' failed: $($_.Exception.Message)",
                            $_.Exception))
                }
            }

            if ($ListSecrets) {
                # List all secrets in the vault
                Write-Verbose "Listing all secrets in vault: $VaultName"
                $secrets = & $findSecret @{}
                $secretList = [System.Collections.Generic.List[object]]::new()

                foreach ($secret in $secrets) {
                    $secretInfo = [PSCustomObject]@{
                        PSTypeName = 'ADTestSecretInfo'
                        SecretName = $secret.Name
                        ServiceAccount = $secret.Metadata.ServiceAccount
                        CreatedDate = $secret.Metadata.CreatedDate
                        StoredDate = $secret.Metadata.StoredDate
                        Description = $secret.Metadata.Description
                        Department = $secret.Metadata.Department
                        ExpirationDate = $secret.Metadata.ExpirationDate
                        CorrelationId = $secret.Metadata.CorrelationId
                        Source = $secret.Metadata.Source
                        IsExpired = $false
                    }

                    # Check if secret is expired
                    if ($secret.Metadata.ExpirationDate) {
                        try {
                            $expirationDate = [DateTime]::Parse($secret.Metadata.ExpirationDate, $culture)
                            $secretInfo.IsExpired = $expirationDate -lt (Get-Date)
                        } catch {
                            Write-Verbose "Could not parse expiration date for secret: $($secret.Name)"
                        }
                    }

                    # Filter expired secrets unless specifically included
                    if ($secretInfo.IsExpired -and -not $IncludeExpired) {
                        Write-Verbose "Excluding expired secret: $($secret.Name)"
                        continue
                    }

                    $secretList.Add($secretInfo)
                }

                Write-Verbose "Found $($secretList.Count) secrets in vault"
                return $secretList.ToArray()
            } elseif ($PSCmdlet.ParameterSetName -eq 'ByServiceAccount') {
                # Find secrets for the specified service account
                Write-Verbose "Searching for secrets for service account: $ServiceAccountName"
                $secrets = & $findSecret @{} | Where-Object {
                    $_.Metadata.ServiceAccount -eq $ServiceAccountName
                }

                if (-not $secrets) {
                    throw "No secrets found for service account '$ServiceAccountName' in vault '$VaultName'"
                }

                # Filter out expired secrets unless specifically included
                if (-not $IncludeExpired) {
                    $secrets = $secrets | Where-Object {
                        if ($_.Metadata.ExpirationDate) {
                            try {
                                $expirationDate = [DateTime]::Parse($_.Metadata.ExpirationDate, $culture)
                                return $expirationDate -ge (Get-Date)
                            } catch {
                                # If we can't parse the date, include it
                                return $true
                            }
                        }
                        # No expiration date means it doesn't expire
                        return $true
                    }
                }

                if (-not $secrets) {
                    throw ("No non-expired secrets found for service account '$ServiceAccountName' in vault " +
                        "'$VaultName'. Use -IncludeExpired to include expired secrets.")
                }

                # The most recent one, by the date it was stored. The date in the name cannot decide:
                # it follows a prefix that has changed, and svc-app1-20250805 sorts above
                # ADTestEnvironment-svc-app1-20261214. Set-ADTestPasswordSecret writes StoredDate as
                # yyyy-MM-dd HH:mm:ss in the invariant culture, so its text sorts as the date does, and a
                # secret without one sorts last.
                $latestSecret = $secrets |
                    Sort-Object -Property { [string]$_.Metadata.StoredDate }, Name -Descending |
                    Select-Object -First 1
                $nameToRead = $latestSecret.Name
            } else {
                # Get secret by exact name
                Write-Verbose "Retrieving secret by name: $SecretName"

                # Check if secret exists and is not expired
                # -Name is a filter: no match is answered with nothing and no error, so an error is
                # a store that could not be read, and is not reported as a secret that is missing.
                $secretInfo = & $findSecret @{ Name = $SecretName }
                if (-not $secretInfo) {
                    throw "Secret '$SecretName' not found in vault '$VaultName'"
                }

                # Check expiration if not including expired
                if (-not $IncludeExpired -and $secretInfo.Metadata.ExpirationDate) {
                    try {
                        $expirationDate = [DateTime]::Parse($secretInfo.Metadata.ExpirationDate, $culture)
                        if ($expirationDate -lt (Get-Date)) {
                            throw ("Secret '$SecretName' has expired on " +
                                "$($expirationDate.ToString('yyyy-MM-dd HH:mm:ss', $culture)). " +
                                'Use -IncludeExpired to retrieve expired secrets.')
                        }
                    } catch [System.FormatException] {
                        Write-Verbose "Could not parse expiration date for secret: $SecretName"
                    }
                }

                $nameToRead = $SecretName
            }

            Write-Verbose "Reading secret: $nameToRead"
            try {
                $password = Get-Secret -Name $nameToRead -Vault $VaultName -ErrorAction Stop
            } catch {
                # SecretStore asks for a password for a secret it cannot decrypt as well, such as one
                # kept from before the store was set up again, so the message names the secret.
                throw ([System.InvalidOperationException]::new(
                        ("Could not read secret '$nameToRead' from vault '$VaultName': " +
                            $_.Exception.Message), $_.Exception))
            }

            if ($AsPlainText) {
                Write-Warning "Returning password as plain text - ensure secure handling"
                return ConvertFrom-TestSecureString -SecureString $password
            }
            return $password
        } catch {
            Write-Error "Failed to retrieve password from vault: $($_.Exception.Message)" -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed Get-ADTestPasswordFromVault - CorrelationId: $correlationId"
    }
}
