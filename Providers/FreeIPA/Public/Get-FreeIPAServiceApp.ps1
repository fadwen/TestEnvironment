function Get-FreeIPAServiceApp {
    <#
    .SYNOPSIS
        Reports the stored service account credential and whether it still works

    .DESCRIPTION
        Reads the credential record for a realm and says what this machine would connect as:
        the account, where its password is kept and how it is protected, and whether the
        record pins a certificate authority. Connected, it also checks that the account still
        exists in the realm. With -TestCredential it proves the password by logging in with
        it, which is the check to run before rotating anything when a connect has failed.

        The password itself is never in the output.

    .PARAMETER CredentialPath
        The record to read, when not in the default location.

    .PARAMETER BaseUrl
        The realm whose default record to read, when not connected.

    .PARAMETER VaultPassword
        The SecretStore password, when the record's password is in a vault whose password is
        not a default.

    .PARAMETER TestCredential
        Prove the password authenticates.

    .INPUTS
        None.

    .OUTPUTS
        FreeIPAServiceAppStatus, with BaseUrl, Username, Protection, VaultName, SecretName, PinnedCa,
        CredentialPath, CreatedUtc, AccountExists and CredentialWorks. The last two are $false only
        when the realm has said so. They are $null when it did not, which a warning explains, and
        CredentialWorks also without -TestCredential.

    .EXAMPLE
        Get-FreeIPAServiceApp -TestCredential

        DESCRIPTION: Reads the record and proves the password
        OUTPUT: The account's identifiers with CredentialWorks true, or false for a refused password
        USE CASE: Diagnosing a failed Connect-TestEnvironment -ServiceAccount

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialPath',
        Justification = 'A file path to a credential record, not a credential.')]
    [CmdletBinding()]
    [OutputType('FreeIPAServiceAppStatus')]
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

    $connection = Get-FreeIPAConnection -AllowNone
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
    $recordPath = Get-FreeIPACredentialPath -BaseUrl $(if ($resolvedUrl) { $resolvedUrl } else { 'https://unknown' }) -Path $existingPath

    if (-not (Test-Path -LiteralPath $recordPath)) {
        Write-Warning ("No credential record at $recordPath. Run New-TestServiceApp after connecting with a " +
            'credential.' + (Get-TestSecretStoreHint))
        return
    }

    $credential = Import-FreeIPACredential -Path $recordPath -VaultPassword $VaultPassword

    # $null while the answer is not known: not connected to the realm of the record, or a read that it
    # refused. Another realm would answer about its own account of that name.
    $accountExists = $null
    if ($connection -and (Test-TestSameOrigin -Uri $credential.BaseUrl -Reference $connection.BaseUrl)) {
        try {
            $findArgs = @{ Record = $credential; Connection = $connection; ErrorAction = 'Stop' }
            $accountExists = $null -ne (Get-FreeIPACredentialRecordAccount @findArgs)
        } catch {
            Write-Warning "Could not read the account, so whether it exists is not known: $($_.Exception.Message)"
        }
    } elseif ($connection) {
        Write-Warning ("The record belongs to $($credential.BaseUrl) and this session is connected to " +
            "$($connection.BaseUrl), so whether the account exists is not known.")
    }

    $credentialWorks = $null
    if ($TestCredential) {
        $probeHttp = $null
        try {
            $probeHttp = New-FreeIPAHttpClient -BaseUrl $credential.BaseUrl -CaCertificate $credential.CaCertificate
            $probe = @{
                BaseUrl = $credential.BaseUrl; Username = $credential.Username; Password = $credential.Password; AuthType = 'ServiceAccount'
                Client = $probeHttp.Client; Cookies = $probeHttp.Cookies
            }
            # A rejected password is an answer. Anything else ends in an error, which says nothing of it.
            $login = Connect-FreeIPASession -Connection $probe
            $credentialWorks = [bool]$login.Success
            if (-not $login.Success) { Write-Verbose "Credential test failed: $($login.Reason)" }
        } catch {
            Write-Warning "Could not test the password, so whether it works is not known: $($_.Exception.Message)"
        } finally {
            if ($probeHttp) { $probeHttp.Client.Dispose() }
        }
    }

    return [PSCustomObject]@{
        PSTypeName = 'FreeIPAServiceAppStatus'
        BaseUrl = $credential.BaseUrl
        Username = $credential.Username
        Protection = $credential.Protection
        VaultName = $credential.VaultName
        SecretName = $credential.SecretName
        PinnedCa = [bool]$credential.CaCertificate
        CredentialPath = $recordPath
        CreatedUtc = $credential.CreatedUtc
        AccountExists = $accountExists
        CredentialWorks = $credentialWorks
    }
}
