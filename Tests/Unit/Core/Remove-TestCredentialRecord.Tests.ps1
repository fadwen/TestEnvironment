#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Remove-TestCredentialRecord is what the Okta, Authentik, FreeIPA and OneLogin teardowns call
    to delete a credential record and the vault secret it points to. The record is the only
    pointer to the secret, so the order is the point: the secret goes first, and a secret that
    could not be removed keeps its record for the next teardown. The records are written to
    TestDrive and deleted for real; the vault is mocked.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Remove-TestCredentialRecord' -Tag 'Unit', 'Destructive', 'Safety' {

    BeforeEach {
        $script:recordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText($script:recordPath, '{"vaultName":"Lab","secretName":"key"}')
        InModuleScope TestEnvironment {
            Mock Remove-TestVaultSecret { $true }
        }
    }

    Context 'Core Functionality' {

        It 'removes the secret and then the record, and says what it removed' {
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:recordPath } {
                param($RecordPath)

                $pointer = @{ Path = $RecordPath; VaultName = 'Lab'; SecretName = 'key'; Confirm = $false }
                $removal = Remove-TestCredentialRecord @pointer

                $removal | Should-HaveType 'TestEnvironment.CredentialRecordRemoval'
                $removal.Path | Should-Be $RecordPath
                $removal.SecretRemoved | Should-BeTrue
                [System.IO.File]::Exists($RecordPath) | Should-BeFalse
                Should-Invoke Remove-TestVaultSecret -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'Lab' -and $SecretName -eq 'key'
                }
            }
        }

        It 'removes the record when the secret is already gone' {
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:recordPath } {
                param($RecordPath)
                # Remove-TestVaultSecret answers a secret or a vault that is not there with $false.
                Mock Remove-TestVaultSecret { $false }

                $pointer = @{ Path = $RecordPath; VaultName = 'Lab'; SecretName = 'key'; Confirm = $false }
                $removal = Remove-TestCredentialRecord @pointer

                $removal.SecretRemoved | Should-BeFalse
                [System.IO.File]::Exists($RecordPath) | Should-BeFalse
            }
        }

        It 'removes only the record when it points to no vault secret' {
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:recordPath } {
                param($RecordPath)

                $removal = Remove-TestCredentialRecord -Path $RecordPath -Confirm:$false

                $removal.SecretRemoved | Should-BeFalse
                [System.IO.File]::Exists($RecordPath) | Should-BeFalse
                Should-NotInvoke Remove-TestVaultSecret
            }
        }

        It 'removes nothing under -WhatIf' {
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:recordPath } {
                param($RecordPath)

                $removal = Remove-TestCredentialRecord -Path $RecordPath -VaultName 'Lab' -SecretName 'key' -WhatIf

                $removal | Should-BeNull
                [System.IO.File]::Exists($RecordPath) | Should-BeTrue
                Should-NotInvoke Remove-TestVaultSecret
            }
        }
    }

    Context 'Error Handling' {

        It 'keeps the record, and ends with an error naming it, when the secret could not be removed' {
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:recordPath } {
                param($RecordPath)
                Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                $caught = $null
                try {
                    $removeArgs = @{
                        Path = $RecordPath
                        VaultName = 'Lab'
                        SecretName = 'key'
                        Confirm = $false
                        ErrorAction = 'Continue'
                    }
                    $null = Remove-TestCredentialRecord @removeArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialSecretNotRemoved*'
                $caught.Exception.Message | Should-BeLikeString "*'key'*'Lab'*was kept*could not be read*"
                $caught.Exception.Message | Should-BeLikeString "*$RecordPath*"
                $caught.Exception.InnerException.Message | Should-Be 'The SecretStore vault could not be read.'
                [System.IO.File]::Exists($RecordPath) | Should-BeTrue
            }
        }

        It 'ends with the error of a record that could not be deleted' {
            InModuleScope TestEnvironment {
                $missing = Join-Path -Path $TestDrive -ChildPath 'absent.json'

                $caught = $null
                try {
                    $null = Remove-TestCredentialRecord -Path $missing -Confirm:$false -ErrorAction Continue
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception | Should-HaveType ([System.Management.Automation.ItemNotFoundException])
            }
        }
    }
}
