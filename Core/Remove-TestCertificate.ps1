function Remove-TestCertificate {
    <#
    .SYNOPSIS
        Removes a certificate and its private key from the user's store

    .DESCRIPTION
        The counterpart of Save-TestCertificate, for the key of a service app that no longer exists.
        A function of its own for the same reason: it touches the machine, and a unit test has to be
        able to stop it.

        On Windows the key is deleted with the certificate. Removing only the certificate would
        leave the key in its container. Elsewhere the store keeps both in one place, so removing
        the certificate removes both.

        It searches the current user's personal store only, which is where Save-TestCertificate
        writes. The caller passes a thumbprint that the module recorded, never one that it searched
        for.

    .PARAMETER Thumbprint
        The thumbprint of the certificate to remove, 40 hexadecimal digits

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean, true when a certificate was removed and false when none had the thumbprint.

    .EXAMPLE
        Remove-TestCertificate -Thumbprint $record.certificateThumbprint

        DESCRIPTION: Removes the certificate of a service app that was replaced
        OUTPUT: True
        USE CASE: Called by New-TestServiceApp -Force once the new key is stored

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param(
        # It comes from a file and becomes part of the path that is deleted, where '.' would name the
        # whole store.
        [Parameter(Mandatory = $true)]
        [ValidatePattern('^[0-9A-Fa-f]{40}\z')]
        [string]$Thumbprint
    )

    $action = "Remove certificate $Thumbprint and its private key"
    if (-not $PSCmdlet.ShouldProcess('Cert:\CurrentUser\My', $action)) {
        return $false
    }

    $removed = $false
    $store = $null
    try {
        if ((Get-TestRuntime).Platform -eq 'Windows') {
            $certificatePath = "Cert:\CurrentUser\My\$Thumbprint"
            if (Test-Path -LiteralPath $certificatePath -ErrorAction Stop) {
                Remove-Item -LiteralPath $certificatePath -DeleteKey -ErrorAction Stop
                $removed = $true
            }
        } else {
            $store = [System.Security.Cryptography.X509Certificates.X509Store]::new('My', 'CurrentUser')
            $store.Open('ReadWrite')
            foreach ($found in $store.Certificates.Find('FindByThumbprint', $Thumbprint, $false)) {
                $store.Remove($found)
                $removed = $true
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    } finally {
        if ($null -ne $store) { $store.Dispose() }
    }

    $removed
}
