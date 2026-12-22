function Get-OneLoginAppCredential {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Returns the saved client id and secret of seeded OneLogin apps as credentials
    #>

    [CmdletBinding()]
    [OutputType('OneLoginAppCredential')]
    param(
        [Parameter()]
        [string[]]$Key,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$Subdomain,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    $account = if ($Subdomain) { $Subdomain } else { (Get-OneLoginConnection).Subdomain }

    foreach ($record in @(Get-OneLoginAppSecretRecord -Subdomain $account)) {
        if ($Key -and $Key -notcontains $record.AppKey) { continue }

        $recordArgs = @{
            Path = $record.Path
            Required = 'appId', 'clientId'
            SecretField = 'clientSecretProtected'
            SecretLabel = 'client secret'
            MissingRecordMessage = 'Seed the app with New-TestEnvironment -SaveAppSecret.'
            # A record that cannot be read is replaced by creating the app again, which is the
            # advice New-OneLoginApp gives for an app whose secret it could not save.
            RewriteHint = ('Remove the app and seed again with New-TestEnvironment -SaveAppSecret; ' +
                'Remove-TestEnvironment removes it with the rest of the seed. OneLogin returns a ' +
                'secret only when it creates the app.')
            VaultPassword = $VaultPassword
        }
        $stored = Import-TestCredentialRecord @recordArgs
        $secure = ConvertTo-TestSecureString -PlainText $stored.Secret
        $stored = $null

        [PSCustomObject]@{
            PSTypeName = 'OneLoginAppCredential'
            Key = $record.AppKey
            Name = $record.AppName
            AppId = $record.AppId
            Subdomain = $record.Subdomain
            Protection = $record.Protection
            Credential = [PSCredential]::new($record.ClientId, $secure)
        }
    }
}
