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
        ask for, and a vault that took only some of them, because entries were skipped, is
        reported with the accounts it did not take and why. When passwords were kept nowhere,
        a warning says so and says where they
        still are: in the result of the calling command under -ResultReturned, and nowhere
        without it. It also says what to do about it, because passing a switch on a second run
        does nothing: the accounts exist by then, so no password is generated.

    .PARAMETER PasswordData
        The entries New-ADTestPasswordExportEntry built, each holding its password as a
        SecureString. An empty array is accepted and nothing is done with it.

    .PARAMETER UseSecretStore
        Store the passwords in the SecretStore vault named by -VaultName.

    .PARAMETER VaultName
        The vault the passwords go to under -UseSecretStore.

    .PARAMETER VaultPassword
        The password of the SecretStore, as a SecureString: it opens a locked store, and a store that
        was never set up gets it. Without it the module's defaults are tried, and a new store has no
        password.

    .PARAMETER ExportPasswordFile
        Write the passwords as plain text to a file in the current location, restricted to the
        current user. The file holds every generated password readable by whoever can open it.

    .PARAMETER ExportFilePath
        The file to write to under -ExportPasswordFile, or to add to when the file is there. The
        seed chooses one path for its user step and this one. Without it a new file is created.

    .PARAMETER ResultReturned
        The calling command returns its result, which holds the passwords in PasswordData, to
        its own caller. New-ADTestServiceAccount passes its -PassThru. Only the wording of the
        warning about passwords that were kept nowhere depends on it.

    .PARAMETER CorrelationId
        The correlation identifier of the calling command, passed on to the vault step.

    .INPUTS
        None.

    .OUTPUTS
        TestEnvironment.ADServiceAccountPasswordResult. SecretStoreResult is what the vault
        step returned, also when it returned errors. Stored is whether the vault took every
        password and StoredCount is how many it took, PasswordFile is the path of the file
        that was written, and Kept is whether every password went to the vault or to the file.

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
        [switch]$ExportPasswordFile,

        [Parameter()]
        [string]$ExportFilePath,

        [Parameter()]
        [switch]$ResultReturned,

        [Parameter()]
        [System.Guid]$CorrelationId = [System.Guid]::NewGuid()
    )

    $secretStoreResult = $null
    $passwordFile = $null
    $stored = $false
    $storedCount = 0

    if ($PasswordData.Count -gt 0) {
        if ($UseSecretStore -and $PSCmdlet.ShouldProcess($VaultName, 'Store the service account passwords')) {
            try {
                $orchestrationParams = @{
                    PasswordData = $PasswordData
                    VaultName = $VaultName
                    CorrelationId = $CorrelationId
                }
                if ($VaultPassword) {
                    $orchestrationParams['VaultPassword'] = $VaultPassword
                }

                $secretStoreResult = Invoke-ADTestSecretStoreOrchestration @orchestrationParams
                $countProperty = $secretStoreResult.PSObject.Properties['PasswordsStored']
                if ($null -ne $countProperty) { $storedCount = [int]$countProperty.Value }

                if (@($secretStoreResult.Errors).Count -gt 0) {
                    Write-Warning ('SecretStore orchestration completed with errors: ' +
                        "$(@($secretStoreResult.Errors) -join '; ')")
                } elseif ($storedCount -eq $PasswordData.Count) {
                    $stored = $true
                } else {
                    # No error, and not every password in the vault: entries were skipped. A
                    # secret of that name was there already, the password was not a
                    # SecureString, or the write was declined.
                    $skipped = @()
                    $detailProperty = $secretStoreResult.PSObject.Properties['SecretResult']
                    if ($null -ne $detailProperty -and $null -ne $detailProperty.Value) {
                        $skipped = @($detailProperty.Value.SkippedSecrets | ForEach-Object {
                                $account = $_.ServiceAccount
                                if ([string]::IsNullOrWhiteSpace($account)) { $account = 'an entry with no name' }
                                '{0} ({1})' -f $account, $_.SkipReason
                            })
                    }
                    $skipText = ''
                    if ($skipped.Count -gt 0) { $skipText = " Not stored: $($skipped -join '; ')." }
                    Write-Warning ("The vault '$VaultName' holds $storedCount of the " +
                        "$($PasswordData.Count) service account passwords.$skipText")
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
                    NameProperty = 'ServiceAccountName'
                    ErrorAction = 'Stop'
                }
                if ($ExportFilePath) { $exportParams['FilePath'] = $ExportFilePath }
                $passwordFile = Export-TestPasswordDocumentation @exportParams
                Write-Warning "The service account passwords were written as plain text to: $passwordFile"
            } catch {
                Write-Warning "The password file was not written: $($_.Exception.Message)"
            }
        }

        if (-not $stored -and -not $passwordFile -and -not $WhatIfPreference) {
            # Two wordings, because the caller that was not given the result has lost the
            # passwords and must not be told they can still be picked up. Both end with the way
            # out, since the obvious one, running again with a switch, skips every account
            # that now exists and generates nothing.
            $where = ('They were not returned either, because -PassThru was not given, so they cannot ' +
                'be recovered. ')
            if ($ResultReturned) {
                $where = ('They are in the PasswordData of the result this command returned, and nowhere ' +
                    'else; if that result was not kept in a variable they cannot be recovered. ')
            }
            $howMany = "The $($PasswordData.Count) generated service account passwords were"
            if ($storedCount -gt 0) {
                $howMany = ("$($PasswordData.Count - $storedCount) of the $($PasswordData.Count) generated " +
                    'service account passwords were')
            }
            Write-Warning ("$howMany not kept " +
                "in a vault or a file. $where" +
                '-UseSecretStore and -ExportPasswordFile work only on the run that creates the accounts: ' +
                'a later run skips the accounts that exist and generates no password. To have the ' +
                'passwords kept, remove the seed with Remove-TestEnvironment and seed again with one ' +
                'of the two switches, or reset the passwords of the accounts.')
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.ADServiceAccountPasswordResult'
        SecretStoreResult = $secretStoreResult
        PasswordFile = $passwordFile
        Stored = $stored
        StoredCount = $storedCount
        Kept = ($stored -or [bool]$passwordFile)
    }
}
