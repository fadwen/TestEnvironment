function Unprotect-TestSecret {
    <#
    .SYNOPSIS
        Recovers a secret that Protect-TestSecret wrote

    .DESCRIPTION
        The inverse of Protect-TestSecret, switched on the method the record says was used. A
        DPAPI value is bound to the user and machine that created it, so the failure that
        matters is a record copied from elsewhere; the error says that, and says how to write
        the record again on this machine, rather than reporting a cryptographic detail.

    .PARAMETER Method
        How the value was protected: DPAPI or None.

    .PARAMETER Value
        The stored value.

    .PARAMETER RewriteHint
        A sentence that says how the record is written again. The default names
        New-TestServiceApp; a provider whose record is written by its connect passes its own.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The secret.

    .EXAMPLE
        Unprotect-TestSecret -Method DPAPI -Value $record.tokenProtected

        DESCRIPTION: Recovers a secret from a credential record
        OUTPUT: The plaintext
        USE CASE: A provider's Import-<Provider>Credential

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('DPAPI', 'None')]
        [string]$Method,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Value,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$RewriteHint = 'Re-run New-TestServiceApp -Force.'
    )

    if ($Method -eq 'None') { return $Value }

    try {
        $secure = ConvertTo-SecureString -String $Value -ErrorAction Stop
        return ConvertFrom-TestSecureString -SecureString $secure
    } catch {
        throw ('The stored secret could not be decrypted. DPAPI ties it to the user account and ' +
            'machine that created it, so this usually means the record was copied from elsewhere. ' +
            "To store a new one on this machine, write the record again. $RewriteHint " +
            "Underlying error: $($_.Exception.Message)")
    }
}
