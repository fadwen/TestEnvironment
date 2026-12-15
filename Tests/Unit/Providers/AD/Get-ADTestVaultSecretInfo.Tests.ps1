#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Listing the secrets of a vault for the password reader and the teardown. What each does with a
    failed listing is in its own suite, through this function and not a mock of it; this one pins
    what the two share.
#>

BeforeAll {
    $providerTests = Split-Path -Path $PSScriptRoot -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $providerTests -Parent) -Parent) -Parent
    # SecretManagement is absent on the CI runner, which leaves Pester with no command to mock.
    # See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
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

        It 'lists the secrets of a store that declined a password it does not need' {
            InModuleScope TestEnvironment {
                Mock Unlock-TestSecretStore { throw 'The store takes no password.' }

                @(Get-ADTestVaultSecretInfo -VaultName 'Lab' -ErrorAction Stop) | Should-BeCollection -Count 2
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

        It 'says as well why the store was not opened when it was not' {
            InModuleScope TestEnvironment {
                Mock Unlock-TestSecretStore { throw 'The password is declined.' }
                Mock Get-SecretInfo { throw 'A valid password is required.' }

                $expected = @{
                    ExceptionMessage = ('*could not be opened: The password is declined*-VaultPassword*' +
                        'A valid password is required.')
                    FullyQualifiedErrorId = 'ADTestSecretStoreNotOpened*'
                }
                { Get-ADTestVaultSecretInfo -VaultName 'Lab' } | Should-Throw @expected
            }
        }
    }
}
