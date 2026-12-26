function Test-TestSameVaultSecret {
    <#
    .SYNOPSIS
    Tests whether two vault entries are one and the same stored secret.

    .DESCRIPTION
    SecretStore keeps one store for each user, and its extension does not look at the name of the
    vault when it reads, writes or deletes. Two vaults registered to it are two names for one store,
    so a secret stored through one is found, written over and deleted through the other. Code that
    removes an old secret after it has stored a new one therefore has to ask this first: told apart by
    the vault's name, the new secret is taken for another one and deleted.

    Two entries are the same secret when their secret names match and either the vault names match or
    both vaults are SecretStore's. A vault that is not registered counts as SecretStore's, because that
    is what this module registers a vault to, and because the answer "the same" removes nothing. Names
    are compared without regard to case, as SecretManagement and SecretStore take them. A vault lookup
    that failed ends the function, so that the caller does not act on an answer nobody gave.

    .PARAMETER VaultName
    The vault of the first entry.

    .PARAMETER SecretName
    The name of the first entry.

    .PARAMETER OtherVaultName
    The vault of the second entry.

    .PARAMETER OtherSecretName
    The name of the second entry.

    .EXAMPLE
    $new = @{ VaultName = 'NewVault'; SecretName = 'key' }
    Test-TestSameVaultSecret @new -OtherVaultName 'OldVault' -OtherSecretName 'key'

    Returns $true when both vaults are registered to SecretStore: they are two names for one store.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean. $true when both entries are one secret.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$VaultName,

        [Parameter(Mandatory)]
        [string]$SecretName,

        [Parameter(Mandatory)]
        [string]$OtherVaultName,

        [Parameter(Mandatory)]
        [string]$OtherSecretName
    )

    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    if (-not [string]::Equals($SecretName, $OtherSecretName, $ignoreCase)) {
        return $false
    }
    if ([string]::Equals($VaultName, $OtherVaultName, $ignoreCase)) {
        return $true
    }

    foreach ($name in $VaultName, $OtherVaultName) {
        try {
            $vault = Get-TestSecretVault -VaultName $name
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        if ($null -ne $vault -and
            -not [string]::Equals([string]$vault.ModuleName, 'Microsoft.PowerShell.SecretStore', $ignoreCase)) {
            return $false
        }
    }
    return $true
}
