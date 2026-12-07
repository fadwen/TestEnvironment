function Save-ADTestServiceAccountPassword {
    <#
    .SYNOPSIS
        Keeps the generated service account passwords where the caller asked

    .DESCRIPTION
        The service account step generates a password for each account it creates. This is the
        one place that decides what happens to them afterwards, for New-ADTestServiceAccount and
        for New-ADEnvironment alike: they go to a SecretStore vault under -UseSecretStore, to a
        plain-text file under -ExportPasswordFile, and to both when both are given.

        Nothing is written to disk unless -ExportPasswordFile is given. A vault that refuses the
        passwords is reported with a warning and is not replaced by a file the caller did not
        ask for. When the passwords were kept nowhere, a warning says so and names the switches,
        because the passwords then exist only in the result object of the calling command.

    .PARAMETER PasswordData
        The entries New-ADTestPasswordExportEntry built, each holding its password as a
        SecureString. An empty array is accepted and nothing is done with it.

    .PARAMETER UseSecretStore
        Store the passwords in the SecretStore vault named by -VaultName.

    .PARAMETER VaultName
        The vault the passwords go to under -UseSecretStore.

    .PARAMETER VaultPassword
        The password of the SecretStore, as a SecureString. Without it the module's defaults are
        tried.

    .PARAMETER GlobalVault
        Register the vault for the computer and not the current user. Needs administrative
        rights.

    .PARAMETER ExportPasswordFile
        Write the passwords as plain text to a file in the current location, restricted to the
        current user. The file holds every generated password readable by whoever can open it.

    .PARAMETER CorrelationId
        The correlation identifier of the calling command, passed on to the vault step.

    .INPUTS
        None.

    .OUTPUTS
        TestEnvironment.ADServiceAccountPasswordResult. SecretStoreResult, PasswordFile and Kept,
        which is whether the passwords went to the vault or to the file.

    .EXAMPLE
        $kept = Save-ADTestServiceAccountPassword -PasswordData $entries -ExportPasswordFile

        DESCRIPTION: Writes the passwords to a file because the caller asked for one
        OUTPUT: PasswordFile holds the path, Kept is $true
        USE CASE: New-ADTestServiceAccount -ExportPasswordFile

    .EXAMPLE
        $kept = Save-ADTestServiceAccountPassword -PasswordData $entries -UseSecretStore -VaultName 'Lab'

        DESCRIPTION: Stores the passwords in the vault and writes no file
        OUTPUT: SecretStoreResult holds what the vault step returned
        USE CASE: New-TestEnvironment -UseSecretStore on a domain controller

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    [OutputType('TestEnvironment.ADServiceAccountPasswordResult')]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [array]$PasswordData,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = 'ADTestEnvironment',

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$GlobalVault,

        [Parameter()]
        [switch]$ExportPasswordFile,

        [Parameter()]
        [System.Guid]$CorrelationId = [System.Guid]::NewGuid()
    )

    $secretStoreResult = $null
    $passwordFile = $null
    $stored = $false

    if ($PasswordData.Count -gt 0) {
        if ($UseSecretStore -and $PSCmdlet.ShouldProcess($VaultName, 'Store the service account passwords')) {
            try {
                $orchestrationParams = @{
                    PasswordData = $PasswordData
                    VaultName = $VaultName
                    GlobalVault = [bool]$GlobalVault
                    CorrelationId = $CorrelationId
                }
                if ($VaultPassword) {
                    $orchestrationParams['VaultPassword'] = $VaultPassword
                }

                $secretStoreResult = Invoke-ADTestSecretStoreOrchestration @orchestrationParams
                if (@($secretStoreResult.Errors).Count -gt 0) {
                    Write-Warning ('SecretStore orchestration completed with errors: ' +
                        "$(@($secretStoreResult.Errors) -join '; ')")
                } else {
                    $stored = $true
                }
            } catch {
                Write-Warning "SecretStore orchestration failed: $($_.Exception.Message)"
            }
        }

        $fileTarget = "$($PasswordData.Count) service account passwords"
        if ($ExportPasswordFile -and $PSCmdlet.ShouldProcess($fileTarget, 'Write to a plain-text file')) {
            try {
                $exportParams = @{
                    PasswordData = $PasswordData
                    FilePrefix = 'ServiceAccountPW'
                    ErrorAction = 'Stop'
                }
                $passwordFile = Export-ADTestPasswordDocumentation @exportParams
                Write-Warning "The service account passwords were written as plain text to: $passwordFile"
            } catch {
                Write-Warning "The password file was not written: $($_.Exception.Message)"
            }
        }

        if (-not $stored -and -not $passwordFile -and -not $WhatIfPreference) {
            Write-Warning ("The $($PasswordData.Count) generated service account passwords were not kept. " +
                'They are in the PasswordData of the result that -PassThru returns, and nowhere else. ' +
                'Pass -UseSecretStore to store them in a vault, or -ExportPasswordFile to write them ' +
                'as plain text to a file.')
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.ADServiceAccountPasswordResult'
        SecretStoreResult = $secretStoreResult
        PasswordFile = $passwordFile
        Kept = ($stored -or [bool]$passwordFile)
    }
}
