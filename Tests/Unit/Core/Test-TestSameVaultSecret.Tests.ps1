#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Two vault names registered to SecretStore are two names for one store. Whether an old secret is
    another one than the secret just stored therefore depends on the extension behind the vaults, and
    a wrong "no" here deletes the new secret.
#>

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Test-TestSameVaultSecret' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # Every vault is SecretStore's, apart from one of another extension and one not registered.
            Mock Get-TestSecretVault {
                if ($VaultName -eq 'Unregistered') { return }
                $extension = 'Microsoft.PowerShell.SecretStore'
                if ($VaultName -eq 'Cloud') { $extension = 'Example.CloudVault' }
                [PSCustomObject]@{ Name = $VaultName; ModuleName = $extension }
            }
        }
    }

    Context 'Core Functionality' {

        It 'answers <Expected> for <Case>' -ForEach @(
            @{ Case = 'one vault and one name in another case'; Vault = 'Lab', 'LAB'; Secret = 'key', 'KEY'
                Expected = $true
            }
            @{ Case = 'one vault and two names'; Vault = 'Lab', 'Lab'; Secret = 'key', 'other'
                Expected = $false
            }
            @{ Case = 'two SecretStore vaults and one name'; Vault = 'Lab', 'Old'; Secret = 'key', 'key'
                Expected = $true
            }
            @{ Case = 'two SecretStore vaults and two names'; Vault = 'Lab', 'Old'; Secret = 'key', 'other'
                Expected = $false
            }
            @{ Case = 'a new vault that is not registered yet'; Vault = 'Unregistered', 'Old'; Secret = 'key', 'key'
                Expected = $true
            }
            @{ Case = 'an old vault that is not registered'; Vault = 'Lab', 'Unregistered'; Secret = 'key', 'key'
                Expected = $true
            }
            @{ Case = 'an old vault of another extension'; Vault = 'Lab', 'Cloud'; Secret = 'key', 'key'
                Expected = $false
            }
            @{ Case = 'a new vault of another extension'; Vault = 'Cloud', 'Old'; Secret = 'key', 'key'
                Expected = $false
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Vault = $Vault; Secret = $Secret; Expected = $Expected } {
                param($Vault, $Secret, $Expected)
                $entries = @{
                    VaultName = $Vault[0]; SecretName = $Secret[0]
                    OtherVaultName = $Vault[1]; OtherSecretName = $Secret[1]
                }

                Test-TestSameVaultSecret @entries | Should-Be $Expected
            }
        }
    }

    Context 'Error Handling' {

        It 'ends when a vault cannot be looked up, under <Preference>, rather than answering' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-TestSecretVault { throw 'The registry cannot be read.' }
                $entries = @{
                    VaultName = 'Lab'; SecretName = 'key'; OtherVaultName = 'Old'; OtherSecretName = 'key'
                    ErrorAction = $Preference
                }

                { Test-TestSameVaultSecret @entries } |
                    Should-Throw -ExceptionMessage 'The registry cannot be read.'
            }
        }
    }
}
