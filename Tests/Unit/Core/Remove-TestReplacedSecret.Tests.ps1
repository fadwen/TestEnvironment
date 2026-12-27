#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'OwnPassword'
    }
}


Describe 'Remove-TestReplacedSecret' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Remove-TestVaultSecret { $true }
            $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
        }
    }

    Context 'Core Functionality' {

        It 'removes <Expected> secret(s) for <Case>' -ForEach @(
            @{ Case = 'Remove'; Action = 'Remove'; Names = @{}; Expected = 1; Warnings = 0 }
            @{ Case = 'Remove with two names'; Action = 'Remove'; Names = @{ SecretName = 'key', 'key-password' }
                Expected = 2; Warnings = 0
            }
            @{ Case = 'Overwrite'; Action = 'Overwrite'; Names = @{}; Expected = 0; Warnings = 0 }
            @{ Case = 'Leave'; Action = 'Leave'; Names = @{}; Expected = 0; Warnings = 1 }
            @{ Case = 'no secret'; Action = $null; Names = @{}; Expected = 0; Warnings = 0 }
        ) {
            $case = @{ Action = $Action; Names = $Names; Expected = $Expected; WarningCount = $Warnings }
            InModuleScope TestEnvironment -Parameters $case {
                param($Action, $Names, $Expected, $WarningCount)
                $replaced = $null
                if ($Action) {
                    $replaced = [PSCustomObject]@{ VaultName = 'Lab'; SecretName = 'key'; Action = $Action }
                }
                $removeArgs = @{
                    ReplacedSecret = $replaced; VaultPassword = $script:OwnPassword; Confirm = $false
                    WarningVariable = 'written'; WarningAction = 'SilentlyContinue'
                }

                Remove-TestReplacedSecret @removeArgs @Names

                Should-Invoke Remove-TestVaultSecret -Times $Expected -Exactly -ExclusiveFilter {
                    $VaultName -eq 'Lab' -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
                @($written) | Should-BeCollection -Count $WarningCount
                if ($WarningCount) { "$($written[0])" | Should-BeLikeString "*vault 'Lab'*remove 'key'*" }
            }
        }

        It 'writes <WarningCount> warning(s) for a secret that is not found in a vault that is <State>' -ForEach @(
            @{ State = 'registered'; IsRegistered = $true; WarningCount = 0 }
            @{ State = 'not registered'; IsRegistered = $false; WarningCount = 1 }
        ) {
            $case = @{ IsRegistered = $IsRegistered; WarningCount = $WarningCount }
            InModuleScope TestEnvironment -Parameters $case {
                param($IsRegistered, $WarningCount)
                if ($IsRegistered) {
                    Mock Remove-TestVaultSecret { $false }
                } else {
                    Mock Remove-TestVaultSecret {
                        Write-Error -Message 'x' -ErrorId 'TestSecretVaultNotRegistered' -ErrorAction Stop
                    }
                }
                $removeArgs = @{
                    ReplacedSecret = [PSCustomObject]@{ VaultName = 'Lab'; SecretName = 'key'; Action = 'Remove' }
                    SecretName = 'key', 'key-password'; Confirm = $false
                    WarningVariable = 'written'; WarningAction = 'SilentlyContinue'
                }

                Remove-TestReplacedSecret @removeArgs

                @($written) | Should-BeCollection -Count $WarningCount
                if ($WarningCount) {
                    "$($written[0])" | Should-BeLikeString (
                        "*vault 'Lab' is not registered*Register*module it had before*'key' and 'key-password'*")
                }
            }
        }

        It 'removes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $replaced = [PSCustomObject]@{ VaultName = 'Lab'; SecretName = 'key'; Action = 'Remove' }

                Remove-TestReplacedSecret -ReplacedSecret $replaced -WhatIf

                Should-NotInvoke Remove-TestVaultSecret
            }
        }
    }
}
