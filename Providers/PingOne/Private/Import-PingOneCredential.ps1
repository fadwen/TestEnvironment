function Import-PingOneCredential {
    <#
    .SYNOPSIS
        Reads an environment's worker credential record and recovers its client secret
    .DESCRIPTION
        The inverse of Export-PingOneCredential. Import-TestCredentialRecord reads the record,
        checks the fields PingOne's record has to carry, and follows the record to wherever the
        secret is; this shapes the result for the connect command.

        Before the record existed, -SaveSecret wrote the protected secret alone to a
        .pingone.secret file. When there is no record and that file is there, the secret is read
        from it, so a secret stored by an earlier version keeps working, and a warning says how
        to replace it: that file was never restricted to the current user, and off Windows its
        content is the secret encoded, not encrypted. This function only reads the file. The
        next -SaveSecret writes the record, and the connect command then removes the file.

        The secret comes back as a SecureString, because that is how the connection holds it and
        a plaintext copy would outlive the call that needed it.
    .PARAMETER Path
        The record to read.
    .PARAMETER LegacyPath
        The .pingone.secret file an earlier version wrote, read when there is no record.
    .PARAMETER VaultPassword
        The vault's password, when the secret is in a vault whose password is not a default.
    .INPUTS
        None.

    .OUTPUTS
        PingOneCredential with EnvironmentId, ClientId, ClientSecret, Protection and Path. EnvironmentId
        and ClientId are empty and Protection is 'Legacy' when the secret came from the older file.
    .EXAMPLE
        $path = Get-PingOneCredentialPath -EnvironmentId $environmentId
        $credential = Import-PingOneCredential -Path $path

        DESCRIPTION: Reads the record and recovers the secret
        OUTPUT: The credential with the secret as a SecureString
        USE CASE: Connect-PingOneEnvironment -UseStoredSecret
    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType('PingOneCredential')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter()]
        [string]$LegacyPath,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    $hasRecord = Test-Path -LiteralPath $Path -PathType Leaf
    if (-not $hasRecord -and $LegacyPath -and (Test-Path -LiteralPath $LegacyPath -PathType Leaf)) {
        try {
            $protected = (Get-Content -LiteralPath $LegacyPath -Raw -ErrorAction Stop).Trim()
            $secret = ConvertTo-SecureString -String $protected -ErrorAction Stop
        } catch {
            throw [System.InvalidOperationException]::new(
                "The stored secret at $LegacyPath could not be read by this user on this machine: " +
                "$($_.Exception.Message) Connect once with -ClientSecret and -SaveSecret to store it again." +
                (Get-TestSecretStoreHint),
                $_.Exception)
        }

        # After the read, so a file that could not be read gets the error alone.
        Write-Warning ("The worker secret was read from $LegacyPath, a file an earlier version wrote. " +
            'It is not restricted to the current user, and off Windows it holds the secret encoded, ' +
            'not encrypted. Connect once with -ClientSecret and -SaveSecret to replace it with the ' +
            'credential record; that removes this file.' + (Get-TestSecretStoreHint))

        return [PSCustomObject]@{
            PSTypeName = 'PingOneCredential'
            EnvironmentId = ''
            ClientId = ''
            ClientSecret = $secret
            Protection = 'Legacy'
            Path = $LegacyPath
        }
    }

    $recordArgs = @{
        Path = $Path
        Required = 'environmentId', 'clientId'
        SecretField = 'clientSecretProtected'
        SecretLabel = 'client secret'
        MissingRecordMessage = 'Connect once with -ClientSecret and -SaveSecret first.'
        # The connect writes this record. No service app does.
        RewriteHint = ('Connect again with Connect-TestEnvironment -Provider PingOne, giving ' +
            '-ClientSecret and -SaveSecret.')
        VaultPassword = $VaultPassword
    }
    $read = Import-TestCredentialRecord @recordArgs

    return [PSCustomObject]@{
        PSTypeName = 'PingOneCredential'
        EnvironmentId = [string]$read.Record.environmentId
        ClientId = [string]$read.Record.clientId
        ClientSecret = ConvertTo-TestSecureString -PlainText $read.Secret
        Protection = $read.Protection
        Path = $Path
    }
}
