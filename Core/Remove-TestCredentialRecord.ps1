function Remove-TestCredentialRecord {
    <#
    .SYNOPSIS
    Deletes a credential record and the vault secret it points to, secret first

    .DESCRIPTION
    A credential record whose secret is kept in a SecretStore vault holds only the pointer to it:
    the vault's name and the secret's. The record is the one thing that says where the secret is,
    so it is deleted only once the secret has gone. Deleting the record first, or after a failure
    reported only as a warning, left the secret in the shared store with nothing that named it.

    The pointer is read from the record's own text. The secret is not read, so a store that cannot
    be opened does not hide where the secret is. Three kinds of record are told apart:

    - One that keeps its secret in itself, protected or not, has no pointer. Only the file is
      deleted.
    - One that names a vault and a secret. The secret is removed, then the file. A secret that is
      already gone is not a failure. A secret that could not be removed keeps the record: the
      store could not be read, SecretManagement is not installed, Remove-Secret failed, or the
      vault is not registered, which leaves the secret in the store behind it. When that store was
      reset, the secret went with it: register the vault again and run the teardown, or delete the
      file by hand.
    - One that cannot be interpreted: not JSON, marked SecretStore without naming both the vault
      and the secret, or protected in a way this module does not know. It is kept, because it may
      be all that is left to find a secret by.

    An account that is still there keeps its record too: it is the only copy of a credential that the
    service does not show again. With -FindAccount the record is deleted only when the account that
    the record itself names is known to be gone. That can be another account than the one the caller
    deleted, because a record is kept for each host and an account is named by its prefix or label. A
    record that names no account is kept, because nothing says whose credential it holds.

    Every failure ends the function with an error. Its TargetObject is the same object a success
    returns, so a caller can record what was removed before the failure.

    .PARAMETER Path
    The full path of the credential record file.

    .PARAMETER VaultPassword
    The password of the SecretStore, when the secret is in one that has a password of its own.
    Without it the default passwords are tried. A record that names no vault needs none.

    .PARAMETER FindAccount
    Looks for the account the record belongs to. The script block is given the record, as the object
    its JSON holds. It writes the name of the account when that still exists and nothing when it is
    known to be gone, and ends with an error when it cannot tell or the record names no account. Only
    the second lets the record go. Without this parameter no account is looked for.

    .PARAMETER FindAccountParameter
    Named arguments for -FindAccount, after the record: the connection, and the accounts that this run
    deleted and that are therefore not asked for. Passed this way, the block reads nothing from the
    scope that calls it.

    .EXAMPLE
    Remove-TestCredentialRecord -Path $recordPath

    DESCRIPTION: Removes the vault secret the record points to, if it points to one, and then the record
    OUTPUT: A TestEnvironment.CredentialRecordRemoval object naming what was removed
    USE CASE: A saved client secret, whose app the caller has already proved to be gone

    .EXAMPLE
    Remove-TestCredentialRecord -Path $recordPath -FindAccount ${function:Get-OktaCredentialRecordAccount}

    DESCRIPTION: Removes the same only when the account in the record no longer exists
    OUTPUT: The same object, or an error that says why the record was kept
    USE CASE: A teardown removing the service account it connected with

    .EXAMPLE
    try { $removal = Remove-TestCredentialRecord -Path $path } catch { $removal = $_.TargetObject }

    DESCRIPTION: Keeps what was removed before a failure
    OUTPUT: Nothing; $removal.Removed lists what is gone
    USE CASE: A teardown that reports every failure, and everything it removed, in its result

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.CredentialRecordRemoval. Path, the record; RecordRemoved and SecretRemoved;
    VaultName and SecretName, the pointer that was read; Removed, the names of what is gone.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType('TestEnvironment.CredentialRecordRemoval')]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [scriptblock]$FindAccount,

        [Parameter()]
        [hashtable]$FindAccountParameter = @{}
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Delete the credential record and the vault secret it points to')) {
        return
    }

    $removal = [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.CredentialRecordRemoval'
        Path = $Path
        RecordRemoved = $false
        SecretRemoved = $false
        VaultName = $null
        SecretName = $null
        Removed = [string[]]@()
    }
    $newFailure = {
        param([string]$Message, [string]$ErrorId, [string]$Category, [System.Exception]$Cause)
        $exception = [System.InvalidOperationException]::new($Message, $Cause)
        [System.Management.Automation.ErrorRecord]::new($exception, $ErrorId, $Category, $removal)
    }

    try {
        $null = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    } catch {
        $message = "The credential record '$Path' could not be found: $($_.Exception.Message)"
        $PSCmdlet.ThrowTerminatingError(
            (& $newFailure $message 'TestCredentialRecordNotFound' 'ObjectNotFound' $_.Exception))
    }

    $problem = $null
    $cause = $null
    try {
        # A UTF-8 byte order mark is legal in a file and not in JSON, as Import-TestCredentialRecord says.
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        $record = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    } catch {
        $problem = "it could not be read: $($_.Exception.Message)"
        $cause = $_.Exception
    }

    if ($null -eq $problem -and $record -isnot [System.Management.Automation.PSCustomObject]) {
        $problem = 'it does not hold a JSON object.'
    }
    if ($null -eq $problem) {
        $field = @{}
        foreach ($name in 'protection', 'vaultName', 'secretName') {
            $property = $record.PSObject.Properties[$name]
            $field[$name] = if ($null -ne $property) { [string]$property.Value } else { '' }
        }
        $removal.VaultName = if ($field.vaultName) { $field.vaultName } else { $null }
        $removal.SecretName = if ($field.secretName) { $field.secretName } else { $null }

        # No protection field is an Okta version 1 record, which holds its key in plain text.
        if ($field.protection -notin '', 'None', 'DPAPI', 'SecretStore') {
            $problem = "it is protected as '$($field.protection)', which this module does not know."
        } elseif ($field.protection -eq 'SecretStore' -or $field.vaultName -or $field.secretName) {
            if (-not ($field.vaultName -and $field.secretName)) {
                $problem = 'it points to a vault secret but does not name both the vault and the secret.'
            }
        }
    }
    if ($null -ne $problem) {
        $message = ("The credential record '$Path' was kept: $problem It may be all that says where a vault " +
            'secret is. Open it, remove a secret it names with Remove-Secret, then delete the file.')
        $PSCmdlet.ThrowTerminatingError(
            (& $newFailure $message 'TestCredentialRecordUnreadable' 'InvalidData' $cause))
    }

    if ($FindAccount) {
        $accountLeft = $null
        $lookupFailure = $null
        try {
            $accountLeft = [string](& $FindAccount $record @FindAccountParameter)
        } catch {
            $lookupFailure = $_.Exception
        }
        if ($null -ne $lookupFailure) {
            $message = ("The credential record '$Path' was kept, because it is not known whether its account " +
                "still exists: $($lookupFailure.Message) It may be the only copy of a credential that works. " +
                'Run the teardown again with the same switches, or delete the record by hand once the account ' +
                'is gone, after removing a vault secret it names with Remove-Secret.')
            $PSCmdlet.ThrowTerminatingError(
                (& $newFailure $message 'TestCredentialAccountUnknown' 'InvalidResult' $lookupFailure))
        }
        if ($accountLeft) {
            $message = ("The credential record '$Path' was kept, because it belongs to '$accountLeft', which " +
                'still exists, and this is the only copy of its credential. Delete that account first, with the ' +
                'teardown of the prefix it was made under or by hand, and run the teardown again with the same ' +
                'switches.')
            $PSCmdlet.ThrowTerminatingError(
                (& $newFailure $message 'TestCredentialAccountNotDeleted' 'ResourceExists' $null))
        }
    }

    $secretLabel = "'$($removal.SecretName)' in '$($removal.VaultName)'"
    if ($removal.SecretName) {
        try {
            $secret = @{
                VaultName = $removal.VaultName
                SecretName = $removal.SecretName
                VaultPassword = $VaultPassword
                Confirm = $false
            }
            $removal.SecretRemoved = [bool](Remove-TestVaultSecret @secret)
        } catch {
            $message = ("Could not remove the vault secret $secretLabel, so the credential record '$Path' was " +
                "kept: $($_.Exception.Message) The record is the only thing that says where the secret is. " +
                'Put that right and run the teardown again with the same switches. A teardown looks only in ' +
                'the default credential folder: for a record kept anywhere else, remove the secret with ' +
                'Remove-Secret and then delete the file.')
            $PSCmdlet.ThrowTerminatingError(
                (& $newFailure $message 'TestCredentialSecretNotRemoved' 'WriteError' $_.Exception))
        }
        if ($removal.SecretRemoved) {
            $removal.Removed = [string[]]@("$($removal.VaultName)\$($removal.SecretName)")
        }
    }

    try {
        Remove-Item -LiteralPath $Path -Force -Confirm:$false -ErrorAction Stop
    } catch {
        $message = "Could not delete the credential record '${Path}': $($_.Exception.Message)"
        if ($removal.SecretRemoved) {
            $message += " The vault secret $secretLabel it points to was removed."
        }
        $PSCmdlet.ThrowTerminatingError(
            (& $newFailure $message 'TestCredentialRecordNotDeleted' 'WriteError' $_.Exception))
    }

    $removal.RecordRemoved = $true
    $removal.Removed = [string[]]@($removal.Removed) + $Path
    $removal
}
