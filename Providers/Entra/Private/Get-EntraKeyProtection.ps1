function Get-EntraKeyProtection {
    <#
    .SYNOPSIS
        Gets where the private key of a stored Entra service app is kept

    .DESCRIPTION
        Reads it from the credential record. A record that was written before the key could go to a
        vault says nothing about it, and its key is in the certificate store.

        Shared by everything that reads the record, so that a record without the field means the
        same to the connect, the status and the warnings.

    .PARAMETER Record
        The credential record, as ConvertFrom-Json gives it.

    .INPUTS
        None.

    .OUTPUTS
        System.String, CertificateStore or SecretStore.

    .EXAMPLE
        Get-EntraKeyProtection -Record $record

        DESCRIPTION: Finds out where to look for the key
        OUTPUT: CertificateStore or SecretStore
        USE CASE: Before the key is loaded

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [PSObject]$Record
    )

    $property = $Record.PSObject.Properties['keyProtection']
    if ($null -ne $property -and $property.Value) { return [string]$property.Value }

    'CertificateStore'
}
