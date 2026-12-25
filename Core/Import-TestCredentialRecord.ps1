function Import-TestCredentialRecord {
    <#
    .SYNOPSIS
        Reads a provider's credential record and recovers its secret

    .DESCRIPTION
        The inverse of Export-TestCredentialRecord. The record says where the secret is, and this
        follows it: a SecretStore pointer is resolved through the vault it names, a
        platform-protected value is decrypted, and a value stored unprotected is returned with a
        warning that says how to fix that.

        A record that names a vault but not the secret, or claims platform protection and carries
        no protected value, is refused rather than guessed at. So is a record missing any field
        the caller says it needs, and a record that yields an empty secret.

    .PARAMETER Path
        The record to read.

    .PARAMETER Required
        Fields the record must carry, beyond the protection fields.

    .PARAMETER SecretField
        The field the protected secret is in when it stays in the record.

    .PARAMETER SecretLabel
        What the secret is called in messages: token, password, key.

    .PARAMETER MissingRecordMessage
        The message to throw when there is no record at Path; it should say what to run.

    .PARAMETER RewriteHint
        A sentence that says how the record is written again, which is the fix for a record
        that is incomplete, cannot be decrypted, points to a secret that is gone or is stored
        unprotected. Mandatory, like MissingRecordMessage, because only the caller knows what
        writes its record: a service app for most providers, the connect for OneLogin and
        PingOne, the seed for a OneLogin app's secret. A default once named New-TestServiceApp
        for all of them.

    .PARAMETER VaultPassword
        The vault's password, when the secret is in a vault whose password is not a default.

    .INPUTS
        None.

    .OUTPUTS
        TestCredentialRecord with Record (the parsed JSON), Secret, Protection, VaultName, SecretName,
        CreatedUtc and Path.

    .EXAMPLE
        $import = @{
            Path = $path
            Required = 'baseUrl', 'username'
            SecretField = 'tokenProtected'
            SecretLabel = 'token'
            MissingRecordMessage = 'Run New-TestServiceApp first.'
            RewriteHint = 'Re-run New-TestServiceApp -Force.'
        }
        $read = Import-TestCredentialRecord @import

        DESCRIPTION: Reads a record and recovers its token
        OUTPUT: The record's fields and the plaintext token
        USE CASE: Every Import-<Provider>Credential

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('TestCredentialRecord')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter()]
        [string[]]$Required = @(),

        [Parameter(Mandatory = $true)]
        [string]$SecretField,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$SecretLabel = 'secret',

        [Parameter(Mandatory = $true)]
        [string]$MissingRecordMessage,

        [Parameter(Mandatory = $true)]
        [string]$RewriteHint,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    $storeHint = Get-TestSecretStoreHint
    $rewriteAdvice = "$RewriteHint$storeHint"

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "No credential record at $Path. $MissingRecordMessage$storeHint"
    }

    # A UTF-8 BOM is legal in a file and illegal in JSON, and something else may have written
    # this file. Strip it rather than failing on it.
    $text = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($Path)).TrimStart([char]0xFEFF)
    $record = $null
    try { $record = $text | ConvertFrom-Json } catch { throw "'$Path' is not valid JSON: $($_.Exception.Message)" }

    foreach ($field in $Required) {
        if (-not $record.PSObject.Properties[$field] -or [string]::IsNullOrWhiteSpace([string]$record.$field)) {
            throw "The credential record at $Path has no '$field'. $rewriteAdvice"
        }
    }

    $protection = if ($record.PSObject.Properties['protection'] -and $record.protection) {
        [string]$record.protection
    } else {
        'None'
    }

    $secret = switch ($protection) {
        'SecretStore' {
            if (-not $record.PSObject.Properties['vaultName'] -or -not $record.vaultName -or
                -not $record.PSObject.Properties['secretName'] -or -not $record.secretName) {
                throw ("'$Path' says the $SecretLabel is in a vault but does not name the vault or " +
                    "secret. $rewriteAdvice")
            }
            $vaultArgs = @{
                VaultName = $record.vaultName
                SecretName = $record.secretName
                VaultPassword = $VaultPassword
                RewriteHint = $rewriteAdvice
            }
            Get-TestVaultSecret @vaultArgs
        }
        'DPAPI' {
            if (-not $record.PSObject.Properties[$SecretField] -or -not $record.$SecretField) {
                throw "'$Path' is marked DPAPI-protected but carries no protected $SecretLabel. $rewriteAdvice"
            }
            Unprotect-TestSecret -Method DPAPI -Value $record.$SecretField -RewriteHint $rewriteAdvice
        }
        default {
            # The warning below names -UseSecretStore on every platform, so it takes the plain hint.
            if (-not $record.PSObject.Properties[$SecretField]) {
                throw "'$Path' carries no $SecretLabel in any recognised form. $rewriteAdvice"
            }
            Write-Warning ("The $SecretLabel in $Path is stored unprotected. To encrypt it, write the " +
                "record again with -UseSecretStore. $RewriteHint")
            [string]$record.$SecretField
        }
    }

    if ([string]::IsNullOrWhiteSpace($secret)) {
        throw "The credential record at $Path yielded no $SecretLabel. $rewriteAdvice"
    }

    return [PSCustomObject]@{
        PSTypeName = 'TestCredentialRecord'
        Record = $record
        Secret = $secret
        Protection = $protection
        VaultName = $(if ($record.PSObject.Properties['vaultName']) { $record.vaultName } else { $null })
        SecretName = $(if ($record.PSObject.Properties['secretName']) { $record.secretName } else { $null })
        CreatedUtc = $(if ($record.PSObject.Properties['createdUtc']) { $record.createdUtc } else { $null })
        Path = $Path
    }
}
