function Protect-TestSecret {
    <#
    .SYNOPSIS
        Encrypts a secret for disk with DPAPI, and refuses where it cannot

    .DESCRIPTION
        A provider's durable credential - a service account token, a service account password -
        has to be written somewhere. On Windows it is protected with DPAPI through
        ConvertFrom-SecureString, which ties it to the user and machine that wrote it. Anywhere
        else ConvertFrom-SecureString returns a hex encoding of the plaintext rather than
        anything encrypted, so this ends with an error there that names -UseSecretStore, which
        is the portable path. Windows can fail to encrypt too, for example in a session whose user
        profile is not loaded, and that ends with an error of the same kind. No secret is returned
        that is not encrypted.

        The result is checked rather than trusted. The protected value must differ from the
        input and from the plaintext's UTF-16 bytes written as hex, because that is exactly what
        an unencrypted platform produces.

        Shared by every provider that keeps a credential record, so the check lives once.

        The secret arrives as a SecureString and DPAPI takes it as one, so on Windows the plain
        value exists here only for that check.

    .PARAMETER Secret
        The secret to protect. An empty one is refused.

    .INPUTS
        None.

    .OUTPUTS
        TestProtectedSecret with Method, always DPAPI, and Value.

    .EXAMPLE
        $protected = Protect-TestSecret -Secret $token

        DESCRIPTION: Protects a secret for a credential record
        OUTPUT: Method 'DPAPI' and an opaque value on Windows
        USE CASE: A provider's Export-<Provider>Credential

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('TestProtectedSecret')]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$Secret
    )

    if ((Get-TestRuntime).Platform -ne 'Windows') {
        $message = ('This module can encrypt a secret outside a vault on Windows only, so this one was ' +
            'not saved. Pass -UseSecretStore to keep it in a SecretStore vault, which works on every platform.')
        $errorArgs = @{ ErrorId = 'TestSecretNotEncryptable'; Category = 'NotImplemented' }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }

    try {
        $protected = ConvertFrom-SecureString -SecureString $Secret -ErrorAction Stop
    } catch {
        $message = ("Windows could not encrypt the secret, so it was not saved: $($_.Exception.Message) " +
            'Pass -UseSecretStore to keep it in a SecretStore vault.')
        $errorArgs = @{
            ErrorId = 'TestSecretEncryptionFailed'
            Category = 'SecurityError'
            InnerException = $_.Exception
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }

    try {
        $plainText = ConvertFrom-TestSecureString -SecureString $Secret
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # Without DPAPI the cmdlet returns the UTF-16 bytes of the plaintext as hex and nothing
    # else, so that is what is compared, exactly. Asking whether the decoded value merely
    # contains the plaintext also matched a real DPAPI blob, at random: a 230-byte blob read
    # as UTF-16 held a given character about once in a thousand.
    $unencrypted = [System.BitConverter]::ToString(
        [System.Text.Encoding]::Unicode.GetBytes($plainText)).Replace('-', '')
    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    $isPlain = ([string]::IsNullOrWhiteSpace($protected) -or
        [string]::Equals($protected, $plainText, [System.StringComparison]::Ordinal) -or
        [string]::Equals($protected, $unencrypted, $ignoreCase))
    if ($isPlain) {
        $message = ('ConvertFrom-SecureString did not encrypt the secret, so it was not saved. ' +
            'Pass -UseSecretStore to keep it in a SecretStore vault.')
        $errorArgs = @{ ErrorId = 'TestSecretNotEncrypted'; Category = 'SecurityError' }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
    }

    [PSCustomObject]@{ PSTypeName = 'TestProtectedSecret'; Method = 'DPAPI'; Value = $protected }
}
