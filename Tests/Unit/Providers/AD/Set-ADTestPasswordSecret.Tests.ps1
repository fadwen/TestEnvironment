#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Storing the generated service account passwords in a vault. An entry holds its password as a
    SecureString and the vault takes one, so the plain value is never read here. What is pinned:
    the vault is handed the entry's own SecureString under a namespaced name, and an entry whose
    password is text, or missing, is skipped and not stored.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # SecretManagement is absent on the CI runner, and Pester cannot mock a command that does not
    # exist. See Tests/Stubs/README.md.
    . (Join-Path $moduleRoot 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) { Import-Module (Join-Path $moduleRoot 'TestEnvironment.psd1') }
}


Describe 'Set-ADTestPasswordSecret' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Stored = [System.Collections.Generic.List[object]]::new()
            Mock Import-Module { }
            Mock Get-SecretVault { [PSCustomObject]@{ Name = 'ADTestEnvironment' } }
            Mock Get-SecretInfo { }
            Mock Set-Secret { $script:Stored.Add([PSCustomObject]@{ Name = $Name; Secret = $Secret; Vault = $Vault }) }
        }
    }

    It 'hands the vault the SecureString the entry holds, under a namespaced name' {
        InModuleScope TestEnvironment {
            $password = ConvertTo-TestSecureString -PlainText 'example-value'
            $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

            $result = Set-ADTestPasswordSecret -PasswordData @($entry) -Confirm:$false

            $script:Stored | Should-BeCollection -Count 1
            [object]::ReferenceEquals($script:Stored[0].Secret, $password) | Should-BeTrue
            $script:Stored[0].Name | Should-BeLikeString 'ADTestEnvironment-svc-example-*'
            $script:Stored[0].Vault | Should-Be 'ADTestEnvironment'
            @($result.StoredSecrets) | Should-BeCollection -Count 1
            @($result.SkippedSecrets) | Should-BeCollection -Count 0
        }
    }

    It 'skips an entry whose password is <Case>, and stores the rest' -ForEach @(
        @{ Case = 'text'; Value = 'plain-text-value' }
        @{ Case = 'missing'; Value = $null }
        @{ Case = 'an empty SecureString'; Value = [System.Security.SecureString]::new() }
    ) {
        InModuleScope TestEnvironment -Parameters @{ Value = $Value } {
            $entries = @(
                @{ ServiceAccountName = 'svc-bad'; Password = $Value }
                @{ ServiceAccountName = 'svc-good'; Password = (ConvertTo-TestSecureString -PlainText 'example-value') }
            )

            $result = Set-ADTestPasswordSecret -PasswordData $entries -Confirm:$false -WarningAction SilentlyContinue

            $script:Stored | Should-BeCollection -Count 1
            $script:Stored[0].Name | Should-BeLikeString 'ADTestEnvironment-svc-good-*'
            @($result.SkippedSecrets) | Should-BeCollection -Count 1
            $result.SkippedSecrets[0].ServiceAccount | Should-Be 'svc-bad'
        }
    }
}
