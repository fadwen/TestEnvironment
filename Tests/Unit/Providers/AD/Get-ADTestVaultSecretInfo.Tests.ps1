#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Listing the secrets of a vault for the password reader and the teardown. What each does with a
    failed listing is in its own suite, through this function and not a mock of it; this one pins
    what the two share.
#>

BeforeAll {
    $providerTests = Split-Path -Path $PSScriptRoot -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $providerTests -Parent) -Parent) -Parent
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'CallOrder', 'OwnPassword'
        )
    }
}


Describe 'Get-ADTestVaultSecretInfo' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:CallOrder = [System.Collections.Generic.List[string]]::new()
            Mock Unlock-TestSecretStore { $script:CallOrder.Add('unlock') }
            Mock Get-SecretInfo {
                $script:CallOrder.Add('list')
                [PSCustomObject]@{ Name = 'one' }
                [PSCustomObject]@{ Name = 'two' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'opens the store with the password of the caller, and then lists every secret' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                $secrets = @(Get-ADTestVaultSecretInfo -VaultName 'Lab' -VaultPassword $script:OwnPassword)

                $secrets.Name -join ',' | Should-Be 'one,two'
                $script:CallOrder -join ',' | Should-Be 'unlock,list'
                Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
                Should-Invoke Get-SecretInfo -Times 1 -Exactly -ParameterFilter {
                    $Vault -eq 'Lab' -and $null -eq $Name
                }
            }
        }

        It 'asks for one name when it is given one' {
            InModuleScope TestEnvironment {
                $null = Get-ADTestVaultSecretInfo -VaultName 'Lab' -Name 'one'

                Should-Invoke Get-SecretInfo -Times 1 -Exactly -ParameterFilter { $Name -eq 'one' }
            }
        }
    }

    Context 'Error Handling' {

        It 'passes on the error of the lookup when the store was open' {
            InModuleScope TestEnvironment {
                Mock Get-SecretInfo { Write-Error -Message 'The file is damaged.' -ErrorId 'Damaged' }

                { Get-ADTestVaultSecretInfo -VaultName 'Lab' } |
                    Should-Throw -ExceptionMessage 'The file is damaged.' -FullyQualifiedErrorId 'Damaged*'
            }
        }

        It 'passes on why the store was not opened, and ends before the lookup that would prompt' {
            InModuleScope TestEnvironment {
                Mock Unlock-TestSecretStore { throw 'The password is declined.' }

                { Get-ADTestVaultSecretInfo -VaultName 'Lab' -ErrorAction Continue } |
                    Should-Throw -ExceptionMessage 'The password is declined.'
                Should-NotInvoke Get-SecretInfo
            }
        }
    }
}
