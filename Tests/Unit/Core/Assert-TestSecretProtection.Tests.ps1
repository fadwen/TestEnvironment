#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The check a command makes before it creates an account whose secret it has to save. That each
    command makes it before its first change is in ServiceAppGuard.Tests.ps1.
#>

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Assert-TestSecretProtection' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'returns nothing on <Platform> with -UseSecretStore:$<UseSecretStore>' -ForEach @(
            @{ Platform = 'Windows'; UseSecretStore = $false }
            @{ Platform = 'Windows'; UseSecretStore = $true }
            @{ Platform = 'Linux'; UseSecretStore = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Platform = $Platform; UseSecretStore = $UseSecretStore } {
                param($Platform, $UseSecretStore)
                $runtime = [PSCustomObject]@{ Platform = $Platform }
                Mock Get-TestRuntime { $runtime }
                # The real cmdlet encrypts on Windows only, and Protect-TestSecret sees that it did not.
                Mock ConvertFrom-SecureString { 'encrypted' }

                Assert-TestSecretProtection -UseSecretStore:$UseSecretStore -ErrorAction Stop | Should-BeNull
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the refusal of Protect-TestSecret when Windows cannot encrypt' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
                Mock ConvertFrom-SecureString { throw 'The system cannot find the file specified.' }

                { Assert-TestSecretProtection } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretEncryptionFailed,*' -ExceptionMessage '*-UseSecretStore*'
                Assert-TestSecretProtection -UseSecretStore -ErrorAction Stop | Should-BeNull
            }
        }

        It 'ends with an error that names -UseSecretStore on <Platform>' -ForEach @(
            @{ Platform = 'Linux' }
            @{ Platform = 'macOS' }
            @{ Platform = 'Unknown' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Platform = $Platform } {
                param($Platform)
                $runtime = [PSCustomObject]@{ Platform = $Platform }
                Mock Get-TestRuntime { $runtime }

                { Assert-TestSecretProtection } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretNotEncryptable,*' -ExceptionMessage '*-UseSecretStore*'
            }
        }
    }
}
