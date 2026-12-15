function Remove-TestCredentialRecord {
    <#
    .SYNOPSIS
    Deletes a credential record and the vault secret it points to, secret first

    .DESCRIPTION
    A credential record whose secret is kept in a SecretStore vault holds only the pointer to it:
    the vault's name and the secret's. The record is the one thing that says where the secret is,
    so it is deleted only once the secret has gone. When the secret cannot be removed, because
    the store could not be read or Remove-Secret failed, the record is kept and the function ends
    with an error that says so, and the next teardown finds the record and tries both again.
    Deleting the record first, or after a failure it had reported only as a warning, left the
    secret in the shared store with nothing that named it.

    A secret that is already gone, or a vault that is not registered, is not a failure:
    Remove-TestVaultSecret answers both with $false, and the record is then deleted. A record that
    keeps its secret in itself, protected with DPAPI, has no pointer: leave VaultName and
    SecretName out and only the file is deleted.

    .PARAMETER Path
    The full path of the credential record file.

    .PARAMETER VaultName
    The vault the record points to. Leave it out for a record with no vault secret.

    .PARAMETER SecretName
    The secret the record points to. Leave it out for a record with no vault secret.

    .EXAMPLE
    Remove-TestCredentialRecord -Path $recordPath -VaultName $record.vaultName -SecretName $record.secretName

    DESCRIPTION: Removes the vault secret and then the record that points to it
    OUTPUT: A TestEnvironment.CredentialRecordRemoval object naming what was removed
    USE CASE: A teardown removing the service account it connected with

    .EXAMPLE
    try { Remove-TestCredentialRecord -Path $path -VaultName $vault -SecretName $name } catch { $errors.Add($_) }

    DESCRIPTION: Records a secret that could not be removed; the record stays for the next teardown
    OUTPUT: Nothing; the error is added to the caller's list
    USE CASE: A teardown that reports every failure in its result

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.CredentialRecordRemoval. Path, the record deleted; SecretRemoved, whether a
    vault secret was there and was removed; VaultName and SecretName, the pointer that was read.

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
        [string]$VaultName,

        [Parameter()]
        [string]$SecretName
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Delete the credential record and the vault secret it points to')) {
        return
    }

    $secretRemoved = $false
    if ($VaultName -and $SecretName) {
        try {
            $secret = @{ VaultName = $VaultName; SecretName = $SecretName; Confirm = $false }
            $secretRemoved = [bool](Remove-TestVaultSecret @secret)
        } catch {
            $message = ("Could not remove the vault secret '$SecretName' from '$VaultName', so the credential " +
                "record '$Path' was kept: it is the only record of where the secret is, and the next " +
                "teardown tries both again. $($_.Exception.Message)")
            $exception = [System.InvalidOperationException]::new($message, $_.Exception)
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                $exception, 'TestCredentialSecretNotRemoved', 'WriteError', $Path)
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
    }

    try {
        Remove-Item -LiteralPath $Path -Force -Confirm:$false -ErrorAction Stop
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.CredentialRecordRemoval'
        Path = $Path
        SecretRemoved = $secretRemoved
        VaultName = $VaultName
        SecretName = $SecretName
    }
}
