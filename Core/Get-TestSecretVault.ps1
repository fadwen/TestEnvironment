function Get-TestSecretVault {
    <#
    .SYNOPSIS
    Gets a registered secret vault, or nothing when none has the name

    .DESCRIPTION
    Get-SecretVault answers a name that is not registered with a non-terminating error, so the
    usual way to ask whether a vault exists is -ErrorAction SilentlyContinue and a test for
    nothing. That hides every other error as well: a lookup that failed reads as a vault that is
    not there, and a teardown then reports that it found nothing to remove while the vault and
    the secrets in it stay behind.

    This returns the vault when it is registered and nothing when it is not. Not registered means
    the error SecretManagement raises for exactly that, GetSecretVaultNotFound, an
    ItemNotFoundException, or that the SecretManagement commands are not installed, in which
    case no vault can be. Any other failure ends the function with the original error, so the
    caller has to decide what a lookup it could not make means.

    .PARAMETER VaultName
    The name the vault is registered under.

    .EXAMPLE
    Get-TestSecretVault -VaultName 'ADTestEnvironment'

    DESCRIPTION: Looks for the vault the AD provider stores service account passwords in
    OUTPUT: The vault's SecretVaultInfo, or nothing when no vault has that name
    USE CASE: A teardown deciding whether there is a vault to remove

    .EXAMPLE
    try { $vault = Get-TestSecretVault -VaultName $name } catch { $errors.Add($_.Exception.Message) }

    DESCRIPTION: Records a lookup that failed for a reason other than the vault being absent
    OUTPUT: Nothing; the error is added to the caller's list
    USE CASE: A teardown that must not report a clean result for a store it could not read

    .INPUTS
    None.

    .OUTPUTS
    Microsoft.PowerShell.SecretManagement.SecretVaultInfo. The vault, when it is registered.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType('Microsoft.PowerShell.SecretManagement.SecretVaultInfo')]
    param(
        [Parameter(Mandatory)]
        [string]$VaultName
    )

    if (-not (Get-Command -Name Get-SecretVault -ErrorAction SilentlyContinue)) {
        Write-Verbose 'SecretManagement is not installed, so no vault is registered.'
        return
    }

    $vault = $null
    try {
        $vault = Get-SecretVault -Name $VaultName -ErrorAction Stop
    } catch {
        $notRegistered = ($_.FullyQualifiedErrorId -like 'GetSecretVaultNotFound*' -or
            $_.Exception -is [System.Management.Automation.ItemNotFoundException])
        if (-not $notRegistered) {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        Write-Verbose "Vault '$VaultName' is not registered."
    }

    # Nothing, and not $null, for a vault that is not there: a caller counting the output gets 0.
    if ($null -ne $vault) {
        $vault
    }
}
