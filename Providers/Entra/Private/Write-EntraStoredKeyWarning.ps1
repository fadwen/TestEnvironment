function Write-EntraStoredKeyWarning {
    <#
    .SYNOPSIS
        Warns when the service app's key is in a store that may not encrypt it

    .DESCRIPTION
        New-EntraServiceApp puts a key in the certificate store on Windows only, where it is
        encrypted for the user. Earlier versions did so on every platform, and on Linux that store
        is a folder of files that hold their keys unencrypted. A key they stored still works. This
        says where it is and which command replaces it.

        Only a certificate that the tenant's credential record names is judged. A certificate that a
        person put in the store is theirs to protect. A record that cannot be read gives no warning
        and no error, because the connection it would be about has been made without it.

    .PARAMETER TenantId
        The tenant whose credential record is read

    .PARAMETER Thumbprint
        The thumbprint of the certificate in use

    .INPUTS
        None.

    .OUTPUTS
        None. Writes a warning, or nothing.

    .EXAMPLE
        Write-EntraStoredKeyWarning -TenantId $tenantId -Thumbprint $certificate.Thumbprint

        DESCRIPTION: Checks the key that a connection was made with
        OUTPUT: A warning off Windows when the bootstrap stored that key in the certificate store
        USE CASE: The end of Connect-EntraEnvironment

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantId,

        [Parameter(Mandatory = $true)]
        [string]$Thumbprint
    )

    if ((Get-TestRuntime).Platform -eq 'Windows') { return }

    try {
        $recordPath = Get-TestCredentialPath -TenantId $TenantId
        if (-not (Test-Path -LiteralPath $recordPath)) { return }
        $record = Get-Content -LiteralPath $recordPath -Raw -Encoding UTF8 -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop
        $stored = [string]$record.certificateThumbprint
        $protection = Get-EntraKeyProtection -Record $record
    } catch {
        Write-Verbose "The credential record was not read for the key check: $($_.Exception.Message)"
        return
    }

    $isStoredKey = [string]::Equals($stored, $Thumbprint, [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $isStoredKey -or $protection -eq 'SecretStore') { return }

    Write-Warning ('The private key of this service app is in the certificate store, where an earlier ' +
        'version of the module put it. Outside Windows the module cannot rely on that store to encrypt a ' +
        'key, and on Linux it does not. To replace the key, connect with -Interactive and run ' +
        'New-TestServiceApp -Force -UseSecretStore.')
}
