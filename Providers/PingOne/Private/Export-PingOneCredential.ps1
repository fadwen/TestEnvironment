function Export-PingOneCredential {
    <#
    .SYNOPSIS
        Writes an environment's worker credential record, the client secret protected
    .DESCRIPTION
        The record names the environment and the worker application's client id, and holds the
        secret. Writing it - the protected secret or the vault pointer, the UTF-8 bytes without a
        byte order mark, the folder and file restricted to the current user, the check that the
        secret really was protected - is Export-TestCredentialRecord's job. This names the fields
        PingOne's record carries.

        The client id is not secret: it identifies the worker application and grants nothing
        without the secret beside it. It is kept so that a record can be told from one written
        for another worker application of the same environment.
    .PARAMETER Path
        Where to write the record.
    .PARAMETER EnvironmentId
        The environment the credential manages.
    .PARAMETER ClientId
        The worker application's client id.
    .PARAMETER ClientSecret
        The worker application's client secret, as a SecureString.
    .PARAMETER UseSecretStore
        Keep the secret in a SecretStore vault rather than in the record.
    .PARAMETER VaultName
        The vault to use with -UseSecretStore.
    .PARAMETER VaultPassword
        The vault's password, when it is not the module default.
    .INPUTS
        None.

    .OUTPUTS
        PSCustomObject with Path, Protection, VaultName and SecretName.
    .EXAMPLE
        $client = @{ ClientId = $id; ClientSecret = $secret }
        Export-PingOneCredential -Path $path -EnvironmentId $environmentId @client -Confirm:$false

        DESCRIPTION: Writes the record with the secret DPAPI-protected
        OUTPUT: Path and Protection 'DPAPI'
        USE CASE: Connect-PingOneEnvironment -SaveSecret, once the connection is proved
    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$EnvironmentId,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ClientId,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$ClientSecret,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = 'PingOneEnvironment',

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Write the PingOne credential record')) {
        return $null
    }

    $record = [ordered]@{
        schemaVersion = 1
        environmentId = $EnvironmentId
        clientId = $ClientId
        createdUtc = [DateTime]::UtcNow.ToString('o')
    }

    $recordArgs = @{
        Path = $Path
        Record = $record
        Secret = $ClientSecret
        SecretField = 'clientSecretProtected'
        SecretName = ('PingOneEnvironment-{0}' -f $EnvironmentId)
        UseSecretStore = $UseSecretStore
        VaultName = $VaultName
        VaultPassword = $VaultPassword
        Confirm = $false
    }
    Export-TestCredentialRecord @recordArgs
}
