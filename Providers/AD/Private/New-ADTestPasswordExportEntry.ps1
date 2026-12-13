function New-ADTestPasswordExportEntry {
    <#
    .SYNOPSIS
        Creates a standardized password export entry object

    .DESCRIPTION
        Helper function to create a consistent password export entry object
        that can be used with Export-ADTestPasswordDocumentation.

    .PARAMETER ServiceAccountName
        Name of the service account

    .PARAMETER Password
        Generated password for the account, as a SecureString. The entry holds it as one; the
        documentation writer is what reads the plain value.

    .PARAMETER CreatedDate
        Date when the account/password was created. Defaults to current date.

    .PARAMETER Description
        Optional description for the service account

    .PARAMETER Department
        Optional department information

    .PARAMETER ExpirationDate
        Optional password expiration date

    .EXAMPLE
        $entry = New-ADTestPasswordExportEntry -ServiceAccountName 'svc-app1' -Password $password

        Creates a basic password export entry for a password generated earlier in the run

    .EXAMPLE
        $detail = @{ Description = 'Database service account'; Department = 'IT' }
        $entry = New-ADTestPasswordExportEntry -ServiceAccountName 'svc-db1' -Password $password @detail

        Creates a detailed password export entry

    .INPUTS
        None.

    .OUTPUTS
        ADTestPasswordExportEntry containing standardized password export entry

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType('ADTestPasswordExportEntry')]
    # Builds and returns an object. Nothing is created, written or changed, so there is nothing for
    # ShouldProcess to guard.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds and returns an object; nothing is created, written or changed.')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ServiceAccountName,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_.Length -gt 0 })]
        [System.Security.SecureString]$Password,

        [Parameter()]
        [DateTime]$CreatedDate = (Get-Date),

        [Parameter()]
        [string]$Description,

        [Parameter()]
        [string]$Department,

        [Parameter()]
        [DateTime]$ExpirationDate
    )

    $entry = [PSCustomObject]@{
        PSTypeName = 'ADTestPasswordExportEntry'
        ServiceAccountName = $ServiceAccountName
        Password = $Password
        CreatedDate = $CreatedDate
    }

    # Add optional properties if provided
    if ($Description) {
        $entry | Add-Member -NotePropertyName 'Description' -NotePropertyValue $Description
    }
    if ($Department) {
        $entry | Add-Member -NotePropertyName 'Department' -NotePropertyValue $Department
    }
    if ($ExpirationDate) {
        $entry | Add-Member -NotePropertyName 'ExpirationDate' -NotePropertyValue $ExpirationDate
    }

    return $entry
}
