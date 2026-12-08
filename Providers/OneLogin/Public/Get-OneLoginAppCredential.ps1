function Get-OneLoginAppCredential {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Returns the saved client id and secret of seeded OneLogin apps as credentials
    #>

    [CmdletBinding()]
    [OutputType([PSCustomObject])]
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
            MissingRecordMessage = 'Seed the app with New-OneLoginApp -SaveAppSecret.'
            # OneLogin returns an app's secret only when it creates the app, so a record that
            # cannot be read is replaced by creating the app again.
            RewriteHint = 'OneLogin returns the secret only when it creates the app: remove the ' +
                'seeded apps with Remove-TestEnvironment, then seed again with -SaveAppSecret.'
            VaultPassword = $VaultPassword
        }
        $stored = Import-TestCredentialRecord @recordArgs
        $secure = ConvertTo-TestSecureString -PlainText $stored.Secret
        $stored = $null

        [PSCustomObject]@{
            Key = $record.AppKey
            Name = $record.AppName
            AppId = $record.AppId
            Subdomain = $record.Subdomain
            Protection = $record.Protection
            Credential = [PSCredential]::new($record.ClientId, $secure)
        }
    }
}
