function Export-AuthentikCredential {
    <#
    .SYNOPSIS
        Writes the service account credential record, with the token protected

    .DESCRIPTION
        The record names the instance, the account and where its token is. Writing it - the
        protected secret or the vault pointer, the UTF-8 bytes without a byte order mark, the
        folder and file restricted to the current user - is Export-TestCredentialRecord's job.
        This names the fields Authentik's record carries.

    .PARAMETER Path
        Where to write the record.

    .PARAMETER BaseUrl
        The instance the account belongs to.

    .PARAMETER Username
        The service account's username.

    .PARAMETER UserPk
        The service account's primary key.

    .PARAMETER Token
        The API token to store, as a SecureString.

    .PARAMETER UseSecretStore
        Keep the token in a SecretStore vault rather than in the record.

    .PARAMETER VaultName
        The vault to use with -UseSecretStore.

    .PARAMETER VaultPassword
        The vault's password, when it is not the module default.

    .INPUTS
        None.

    .OUTPUTS
        TestCredentialRecordFile with Path, Protection, VaultName and SecretName, from
        Export-TestCredentialRecord.

    .EXAMPLE
        $record = @{ Path = $path; BaseUrl = $url; Username = $name; UserPk = $pk; Token = $token }
        Export-AuthentikCredential @record -Confirm:$false

        DESCRIPTION: Writes the record with the token DPAPI-protected
        OUTPUT: Path and Protection 'DPAPI'
        USE CASE: The end of New-AuthentikServiceApp

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('TestCredentialRecordFile')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter(Mandatory = $true)]
        [string]$Username,

        [Parameter(Mandatory = $true)]
        [int]$UserPk,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$Token,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = 'AuthentikEnvironment',

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Write the service account credential record')) {
        return $null
    }

    $record = [ordered]@{
        schemaVersion = 1
        baseUrl = $BaseUrl
        username = $Username
        userPk = $UserPk
        createdUtc = [DateTime]::UtcNow.ToString('o')
    }

    $recordArgs = @{
        Path = $Path
        Record = $record
        ServiceField = 'baseUrl'
        Secret = $Token
        SecretField = 'tokenProtected'
        SecretName = Get-TestVaultSecretName -Provider Authentik -BaseUrl $BaseUrl -Account $Username
        UseSecretStore = $UseSecretStore
        VaultName = $VaultName
        VaultPassword = $VaultPassword
        Confirm = $false
    }
    Export-TestCredentialRecord @recordArgs
}
