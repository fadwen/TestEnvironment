function Protect-TestSecret {
    <#
    .SYNOPSIS
        Encrypts a secret for disk where the platform can, and says so where it cannot

    .DESCRIPTION
        A provider's durable credential - a service account token, a service account password -
        has to be written somewhere. On Windows it is protected with DPAPI through
        ConvertFrom-SecureString, which ties it to the user and machine that wrote it. Anywhere
        else ConvertFrom-SecureString returns a hex encoding of the plaintext rather than
        anything encrypted, so this refuses to call the result protected: it warns, returns the
        value with Method None, and points at -UseSecretStore, which is the portable path.

        The result is checked rather than trusted. The protected value must differ from the
        input and from the plaintext's UTF-16 bytes written as hex, because that is exactly what
        an unencrypted platform produces.

        Shared by every provider that keeps a credential record, so the check lives once.

        The secret arrives as a SecureString and DPAPI takes it as one, so on Windows the plain
        value exists here only for that check. Where there is no DPAPI the plain value is what
        the record holds, and it is read out for the return value alone.

    .PARAMETER Secret
        The secret to protect. An empty one is refused.

    .INPUTS
        None.

    .OUTPUTS
        TestProtectedSecret with Method (DPAPI or None) and Value.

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

    try {
        $onWindows = (Get-TestRuntime).Platform -eq 'Windows'
        if (-not $onWindows) {
            throw 'DPAPI is only available on Windows.'
        }

        $protected = ConvertFrom-SecureString -SecureString $Secret -ErrorAction Stop
        $plainText = ConvertFrom-TestSecureString -SecureString $Secret

        if ([string]::IsNullOrWhiteSpace($protected) -or $protected -eq $plainText) {
            throw 'ConvertFrom-SecureString did not return a protected value.'
        }

        # Without DPAPI the cmdlet returns the UTF-16 bytes of the plaintext as hex and nothing
        # else, so that is what is compared, exactly. Asking whether the decoded value merely
        # contains the plaintext also matched a real DPAPI blob, at random: a 230-byte blob read
        # as UTF-16 held a given character about once in a thousand, and a one-character secret
        # was then written unprotected.
        $unencrypted = [System.BitConverter]::ToString(
            [System.Text.Encoding]::Unicode.GetBytes($plainText)).Replace('-', '')
        if ([string]::Equals($protected, $unencrypted, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'the protected value is the plaintext encoded as hex.'
        }

        return [PSCustomObject]@{ PSTypeName = 'TestProtectedSecret'; Method = 'DPAPI'; Value = $protected }
    } catch {
        Write-Warning ("This platform cannot encrypt the credential at rest with DPAPI " +
            "($($_.Exception.Message)). The secret will be written UNPROTECTED, guarded only by " +
            'file permissions. Pass -UseSecretStore for encrypted storage here.')
        return [PSCustomObject]@{
            PSTypeName = 'TestProtectedSecret'
            Method = 'None'
            Value = (ConvertFrom-TestSecureString -SecureString $Secret)
        }
    }
}
