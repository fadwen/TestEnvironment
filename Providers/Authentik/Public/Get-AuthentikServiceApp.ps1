function Get-AuthentikServiceApp {
    <#
    .SYNOPSIS
        Reports the stored service account credential and whether it still works

    .DESCRIPTION
        Reads the credential record for an instance and says what this machine would connect
        as: the account, where its token is kept and how it is protected. Connected, it also
        checks that the account still exists in the instance. With -TestCredential it proves
        the token by calling the API with it, which is the check to run before rotating
        anything when a connect has failed.

        The token itself is never in the output.

    .PARAMETER CredentialPath
        The record to read, when not in the default location.

    .PARAMETER BaseUrl
        The instance whose default record to read, when not connected.

    .PARAMETER VaultPassword
        The SecretStore password, when the token is in a vault whose password is not a default.

    .PARAMETER TestCredential
        Prove the token authenticates.

    .INPUTS
        None.

    .OUTPUTS
        AuthentikServiceAppStatus, with BaseUrl, Username, UserPk, Protection, VaultName, SecretName,
        CredentialPath, CreatedUtc, AccountExists and CredentialWorks. The last two are $false only
        when the instance has said so. They are $null when it did not, which a warning explains, and
        CredentialWorks also without -TestCredential.

    .EXAMPLE
        Get-AuthentikServiceApp -TestCredential

        DESCRIPTION: Reads the record and proves the token
        OUTPUT: The account's identifiers with CredentialWorks true, or false for a refused token
        USE CASE: Diagnosing a failed Connect-TestEnvironment -ServiceAccount

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialPath',
        Justification = 'A file path to a credential record, not a credential.')]
    [CmdletBinding()]
    [OutputType('AuthentikServiceAppStatus')]
    param(
        [Parameter()]
        [string]$CredentialPath,

        [Parameter()]
        [string]$BaseUrl,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$TestCredential
    )

    $connection = Get-AuthentikConnection -AllowNone
    $resolvedUrl = if ($BaseUrl) { $BaseUrl } elseif ($connection) { $connection.BaseUrl } else { $null }
    # A -CredentialPath of only white space counts as not given, as it does in the path helper.
    $hasCredentialPath = -not [string]::IsNullOrWhiteSpace($CredentialPath)
    if (-not $resolvedUrl -and -not $hasCredentialPath) {
        throw 'Not connected. Pass -BaseUrl, or -CredentialPath, or connect first.'
    }

    $existingPath = if ($hasCredentialPath) {
        $CredentialPath
    } elseif ($connection) {
        $connection.CredentialPath
    } else {
        $null
    }
    $urlForPath = if ($resolvedUrl) { $resolvedUrl } else { 'https://unknown' }
    $recordPath = Get-AuthentikCredentialPath -BaseUrl $urlForPath -Path $existingPath

    if (-not (Test-Path -LiteralPath $recordPath)) {
        Write-Warning ("No credential record at $recordPath. Run New-TestServiceApp after connecting with an " +
            'API token.' + (Get-TestSecretStoreHint))
        return
    }

    $credential = Import-AuthentikCredential -Path $recordPath -VaultPassword $VaultPassword

    # $null while the answer is not known: not connected to the instance of the record, or a read that it
    # refused. Another instance would answer about its own account with that number.
    $accountExists = $null
    if ($connection -and (Test-TestSameOrigin -Uri $credential.BaseUrl -Reference $connection.BaseUrl)) {
        try {
            $findArgs = @{ Record = $credential; Connection = $connection; ErrorAction = 'Stop' }
            $accountExists = $null -ne (Get-AuthentikCredentialRecordAccount @findArgs)
        } catch {
            Write-Warning "Could not read the account, so whether it exists is not known: $($_.Exception.Message)"
        }
    } elseif ($connection) {
        Write-Warning ("The record belongs to $($credential.BaseUrl) and this session is connected to " +
            "$($connection.BaseUrl), so whether the account exists is not known.")
    }

    $credentialWorks = $null
    if ($TestCredential) {
        try {
            $probe = @{
                BaseUrl = $credential.BaseUrl
                AuthorizationHeader = "Bearer $($credential.Token)"
                AuthType = 'ServiceAccount'
            }
            $requestArgs = @{
                Method = 'GET'
                Path = '/core/users/me/'
                Connection = $probe
                # A refused token gives no answer. Anything else that fails says nothing about it.
                IgnoreStatus = 401, 403
                ErrorAction = 'Stop'
            }
            $me = Invoke-AuthentikRequest @requestArgs
            $credentialWorks = [bool]($me -and $me.user -and $me.user.username -eq $credential.Username)
        } catch {
            Write-Warning "Could not test the token, so whether it works is not known: $($_.Exception.Message)"
        }
    }

    return [PSCustomObject]@{
        PSTypeName = 'AuthentikServiceAppStatus'
        BaseUrl = $credential.BaseUrl
        Username = $credential.Username
        UserPk = $credential.UserPk
        Protection = $credential.Protection
        VaultName = $credential.VaultName
        SecretName = $credential.SecretName
        CredentialPath = $recordPath
        CreatedUtc = $credential.CreatedUtc
        AccountExists = $accountExists
        CredentialWorks = $credentialWorks
    }
}
