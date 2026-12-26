function Export-TestCredentialRecord {
    <#
    .SYNOPSIS
        Writes a provider's credential record, with its secret protected

    .DESCRIPTION
        Every provider that bootstraps a durable identity writes the same kind of record: a few
        public fields naming what the credential is for, and one secret that must never sit on
        disk readable. This is the one place that record is written.

        The secret goes to one of two places, and the record is the authority on which: into a
        SecretStore vault under -UseSecretStore, which is encrypted and portable, or into the
        record itself encrypted with DPAPI, which only Windows has. Off Windows a call without
        -UseSecretStore ends with an error before anything is written. A record written before the
        vault was proven usable would name a secret that was never stored, so the vault is
        initialised first and the record last.

        The record is written as UTF-8 bytes rather than through Set-Content, which on Windows
        PowerShell prepends a byte order mark that a strict JSON reader rejects. The folder is
        restricted to the current user before the file exists in it, and the file again
        afterwards.

        A record that is written over can be the only thing that names a secret in a vault. That secret
        is removed once the new record stands, unless the new one was stored in its place. A removal
        that fails is a warning that names the vault and the secret.

    .PARAMETER Path
        Where to write the record.

    .PARAMETER Record
        The public fields, in the order they should appear. schemaVersion and createdUtc belong
        to the caller; the protection fields are added here.

    .PARAMETER ServiceField
        The field of Record that names the service. The secret of a record that is replaced is removed
        only when it names the same one there.

    .PARAMETER Secret
        The secret to protect, as a SecureString. It is handed on as one to the vault or to the
        platform's protection, and this function never reads its plain value.

    .PARAMETER SecretField
        The record field the protected secret is written to when it stays in the record, such as
        tokenProtected or passwordProtected. Import-TestCredentialRecord reads the same field.

    .PARAMETER SecretName
        The name the secret is stored under in the vault, under -UseSecretStore.

    .PARAMETER UseSecretStore
        Keep the secret in a SecretStore vault rather than in the record.

    .PARAMETER VaultName
        The vault to use with -UseSecretStore.

    .PARAMETER VaultPassword
        The vault's password, when it is not the module default.

    .INPUTS
        None.

    .OUTPUTS
        TestCredentialRecordFile with Path, Protection, VaultName and SecretName.

    .EXAMPLE
        $export = @{
            Path = $path
            Record = [ordered]@{ schemaVersion = 1; baseUrl = $url; username = $name }
            ServiceField = 'baseUrl'
            Secret = $secureToken
            SecretField = 'tokenProtected'
            SecretName = "Lab-$hostName"
            VaultName = 'AuthentikEnvironment'
        }
        Export-TestCredentialRecord @export -Confirm:$false

        DESCRIPTION: Writes a record with the token DPAPI-protected
        OUTPUT: Path and Protection 'DPAPI'
        USE CASE: Every Export-<Provider>Credential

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
        [ValidateNotNull()]
        [System.Collections.IDictionary]$Record,

        [Parameter(Mandatory = $true)]
        [string]$ServiceField,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$Secret,

        [Parameter(Mandatory = $true)]
        [string]$SecretField,

        [Parameter(Mandatory = $true)]
        [string]$SecretName,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Write the credential record')) {
        return $null
    }

    # Encrypted before the folder is made, so a refusal leaves nothing behind.
    $protected = $null
    if (-not $UseSecretStore) {
        try {
            $protected = Protect-TestSecret -Secret $Secret
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    # Read before anything is stored: a vault that cannot be looked up ends the function here.
    $replacedArgs = @{
        Path = $Path
        ServiceField = $ServiceField
        ServiceValue = [string]$Record[$ServiceField]
    }
    if ($UseSecretStore -and $VaultName) {
        $replacedArgs['VaultName'] = $VaultName
        $replacedArgs['SecretName'] = $SecretName
    }
    try {
        $replaced = Get-TestReplacedSecret @replacedArgs
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $folder = Split-Path -Path $Path -Parent
    if ($folder -and -not (Test-Path -LiteralPath $folder)) {
        $null = New-Item -ItemType Directory -Path $folder -Force
        $null = Protect-TestFile -Path $folder -Confirm:$false
    }

    $payload = [ordered]@{}
    foreach ($key in $Record.Keys) { $payload[$key] = $Record[$key] }

    if ($UseSecretStore) {
        if ([string]::IsNullOrWhiteSpace($VaultName)) { throw '-UseSecretStore needs -VaultName.' }
        $vaultArguments = @{
            VaultName = $VaultName
            VaultPassword = $VaultPassword
            Install = $true
            Confirm = $false
        }
        $vault = Initialize-TestSecretVault @vaultArguments
        if (-not $vault -or -not $vault.Available) {
            throw "Vault '$VaultName' is not usable, so the secret was not stored."
        }
        $null = Set-TestVaultSecret -VaultName $VaultName -SecretName $SecretName -Secret $Secret -Confirm:$false
        $payload['protection'] = 'SecretStore'
        $payload['vaultName'] = $VaultName
        $payload['secretName'] = $SecretName
    } else {
        $payload['protection'] = $protected.Method
        $payload[$SecretField] = $protected.Value
    }

    $json = $payload | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllBytes($Path, [System.Text.Encoding]::UTF8.GetBytes($json))
    $null = Protect-TestFile -Path $Path -Confirm:$false
    Remove-TestReplacedSecret -ReplacedSecret $replaced -VaultPassword $VaultPassword -Confirm:$false

    return [PSCustomObject]@{
        PSTypeName = 'TestCredentialRecordFile'
        Path = $Path
        Protection = $payload['protection']
        VaultName = $(if ($UseSecretStore) { $VaultName } else { $null })
        SecretName = $(if ($UseSecretStore) { $SecretName } else { $null })
    }
}
