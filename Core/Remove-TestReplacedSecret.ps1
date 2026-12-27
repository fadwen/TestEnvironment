function Remove-TestReplacedSecret {
    <#
    .SYNOPSIS
        Removes the vault secret of a credential record that was replaced

    .DESCRIPTION
        Called last, when the new secret and its record are saved. It removes the secret that
        Get-TestReplacedSecret found when its Action is Remove, and does nothing when the new secret was
        stored in its place. A secret that is left, because its record named no service or another one, or
        because the removal failed, is a warning that names the vault and the secret. So is one in a vault
        that is no longer registered, because it can still be in the store behind it. It is no error: the
        new credential works, and the warning is what says where the old one is.

    .PARAMETER ReplacedSecret
        What Get-TestReplacedSecret returned before the record was written, or $null when it returned nothing

    .PARAMETER SecretName
        The names to remove, where a credential is kept as several secrets. The name in ReplacedSecret by
        default.

    .PARAMETER What
        What the secret is, for the warning

    .PARAMETER VaultPassword
        The password of a SecretStore that has one of its own

    .INPUTS
        None.

    .OUTPUTS
        None.

    .EXAMPLE
        $replaced = Get-TestReplacedSecret -Path $path -ServiceField 'baseUrl' -ServiceValue $url
        # ... write the new record ...
        Remove-TestReplacedSecret -ReplacedSecret $replaced -Confirm:$false

        Removes the secret that only the previous record named.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [PSObject]$ReplacedSecret,

        [Parameter()]
        [string[]]$SecretName,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$What = 'secret of the previous credential record',

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
    )

    if ($null -eq $ReplacedSecret -or $ReplacedSecret.Action -eq 'Overwrite') { return }

    $names = @(if ($SecretName) { $SecretName } else { $ReplacedSecret.SecretName })
    $vault = $ReplacedSecret.VaultName
    $nameText = "'$($names -join "' and '")'"
    if ($ReplacedSecret.Action -eq 'Leave') {
        Write-Warning ("The $What was not removed from vault '$vault', because that record does not name this " +
            "service. No record names it any more. If it is not needed, remove $nameText with Remove-Secret.")
        return
    }

    if (-not $PSCmdlet.ShouldProcess("$vault\$nameText", "Remove the $What")) { return }

    try {
        $isRegistered = $true
        foreach ($name in $names) {
            $removeArgs = @{
                VaultName = $vault
                SecretName = $name
                VaultPassword = $VaultPassword
                Confirm = $false
            }
            if (Remove-TestVaultSecret @removeArgs) {
                Write-Verbose "Removed '$name', the $What, from vault '$vault'"
            } elseif ($null -eq (Get-TestSecretVault -VaultName $vault)) {
                # The answer is the same for a secret that is gone and for a vault that is not registered.
                $isRegistered = $false
                break
            }
        }
        if (-not $isRegistered) {
            Write-Warning ("The $What was not removed, because its vault '$vault' is not registered, and no " +
                "record names it any more. It can still be in the store behind that vault. Register the vault " +
                "again with Register-SecretVault, then remove $nameText with Remove-Secret.")
        }
    } catch {
        Write-Warning ("Could not remove the $What from vault '$vault', and no record names it any more. " +
            "Remove $nameText with Remove-Secret: $(Get-TestErrorMessage -ErrorRecord $_)")
    }
}
