function Set-TestVaultSecret {
    <#
    .SYNOPSIS
        Stores a secret in a SecretStore vault

    .DESCRIPTION
        The one place the module writes to a vault. Every provider's credential record sends
        its token, password or client secret here through Export-TestCredentialRecord,
        New-EntraServiceApp sends two secrets of its own: the certificate's PFX, base64
        encoded, which is the private key that signs every client assertion, and the password
        that unwraps it, and the AD provider sends each service account password it generates,
        with metadata that says which account it belongs to.

        Stored as a SecureString rather than a plain secret. On Windows that means SecretStore
        encrypts it with the vault key rather than holding it as recoverable text, and it keeps
        the value out of any accidental Get-Secret output that renders objects.

    .PARAMETER VaultName
        Vault to store it in

    .PARAMETER SecretName
        Name of the secret, which is derived from the tenant so several tenants can coexist

    .PARAMETER Secret
        The secret to store, such as the base64-encoded PFX. An empty one is refused.

    .PARAMETER Metadata
        Values to record beside the secret, such as the account it belongs to. Each value has
        to be a string, an integer or a DateTime, which is what SecretManagement accepts, and
        the vault has to support metadata. Nothing is recorded when it is left out.

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean, true when the secret was written.

    .EXAMPLE
        Set-TestVaultSecret -VaultName TestEnvironment -SecretName $name -Secret $pfx

        DESCRIPTION: Stores the base64-encoded PFX under the given name
        OUTPUT: True
        USE CASE: Called by New-TestServiceApp -UseSecretStore

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$SecretName,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$Secret,

        [Parameter()]
        [hashtable]$Metadata
    )

    if (-not $PSCmdlet.ShouldProcess("$VaultName\$SecretName", 'Store a secret')) {
        return $false
    }

    $secretArgs = @{
        Name = $SecretName
        SecureStringSecret = $Secret
        Vault = $VaultName
        ErrorAction = 'Stop'
    }
    if ($Metadata -and $Metadata.Count -gt 0) { $secretArgs['Metadata'] = $Metadata }
    Set-Secret @secretArgs

    Write-Verbose "Stored '$SecretName' in vault '$VaultName'"
    return $true
}
