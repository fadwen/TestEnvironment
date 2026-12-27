#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Remove-TestVaultSecret is what the Okta, Authentik, FreeIPA and OneLogin teardowns call to
    delete a service credential from a SecretStore vault. A secret that is already gone from its
    vault is the end state a teardown wants and is not an error. A vault lookup that failed, or a
    vault that is not registered, is something else: the secret may still be there, so the caller
    has to hear about it.
#>

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'OwnPassword'
        )
    }
}


Describe 'Remove-TestVaultSecret' -Tag 'Unit', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # Neither the real module list nor the real store is read.
            Mock Get-Module { [PSCustomObject]@{ Name = 'Microsoft.PowerShell.SecretManagement' } } -ParameterFilter {
                $ListAvailable
            }
            Mock Import-Module { }
            Mock Get-TestSecretVault { [PSCustomObject]@{ Name = $VaultName } }
            Mock Get-SecretInfo { [PSCustomObject]@{ Name = $Name } }
            Mock Remove-Secret { }
            Mock Unlock-TestSecretStore { }
        }
    }

    Context 'Core Functionality' {

        It 'removes the secret and says so' {
            InModuleScope TestEnvironment {
                $removed = Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false

                $removed | Should-BeTrue
                Should-Invoke Remove-Secret -Times 1 -Exactly -ParameterFilter { $Name -eq 'key' -and $Vault -eq 'Lab' }
            }
        }

        It 'opens the store with the password it is given' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $removeArgs = @{
                    VaultName = 'Lab'
                    SecretName = 'key'
                    VaultPassword = $script:OwnPassword
                    Confirm = $false
                }

                $null = Remove-TestVaultSecret @removeArgs

                Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'removes nothing when the secret is already gone' {
            InModuleScope TestEnvironment {
                Mock Get-SecretInfo { }

                $removed = Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false

                $removed | Should-BeFalse
                Should-NotInvoke Remove-Secret
            }
        }

        It 'removes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $removed = Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -WhatIf

                $removed | Should-BeFalse
                Should-NotInvoke Remove-Secret
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with an error, and not with nothing to remove, where SecretManagement is not installed' {
            InModuleScope TestEnvironment {
                Mock Get-Module { } -ParameterFilter { $ListAvailable }

                { Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretManagementNotInstalled,*' -ExceptionMessage (
                        "*'key'*'Lab'*SecretManagement is not installed*")
                Should-NotInvoke Remove-Secret
            }
        }

        It 'ends with an error, and not with nothing to remove, when the vault is not registered' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretVault { }

                { Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretVaultNotRegistered,*' -ExceptionMessage (
                        "*'Lab' is not registered*'key' can still be*Register-SecretVault -Name 'Lab' and " +
                        'the extension module it had before*SecretStore for a vault that this module registered*')
                Should-NotInvoke Unlock-TestSecretStore
                Should-NotInvoke Remove-Secret
            }
        }

        It 'passes on a vault lookup that failed, and removes nothing' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretVault {
                    throw [System.IO.IOException]::new('The vault registry file is in use.')
                }

                { Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*registry file is in use*'
                Should-NotInvoke Remove-Secret
            }
        }

        It 'ends before the lookup when the store stays locked, because SecretStore would prompt' {
            InModuleScope TestEnvironment {
                Mock Unlock-TestSecretStore { throw 'A valid password is required.' }

                { Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false } |
                    Should-Throw -ExceptionMessage 'A valid password is required.'

                Should-NotInvoke Get-SecretInfo
                Should-NotInvoke Remove-Secret
            }
        }

        It 'passes on a secret lookup that failed, as a locked store makes it, and removes nothing' {
            InModuleScope TestEnvironment {
                # Written as the cmdlet writes it: non-terminating, which -ErrorAction Stop raises.
                Mock Get-SecretInfo { Write-Error 'A valid password is required to access the vault.' }

                $ErrorActionPreference = 'Continue'
                { Remove-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*valid password is required*'
                Should-NotInvoke Remove-Secret
            }
        }
    }
}
