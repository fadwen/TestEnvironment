#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Regression tests for the secret cleanup defect.

    Remove-ADTestSecretVault counted the secrets in a vault, reported that number as
    SecretsRemoved, and then called only Unregister-SecretVault - which removes the vault
    REGISTRATION and leaves every secret in the SecretStore backing store. A comment on the
    line even claimed "this also removes all secrets". Teardown reported success and cleaned
    nothing, and the leftovers accumulated silently across every run.

    The fix has a sharp edge that these tests pin down. SecretStore is a single store per
    user: every registered vault name enumerates the SAME secrets. Deleting everything a
    vault can see would destroy secrets belonging to other vaults and other tools, so the
    removal is filtered on the Source metadata that Set-ADTestPasswordSecret stamps.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # RSAT and SecretManagement are absent on the CI runner, which blocks the import
    # outright and leaves Pester with no command to mock. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Remove-ADTestSecretVault' -Tag 'Unit', 'Private', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # Two secrets this module created and one it did not. Only the first two may go.
            $script:MockSecrets = @(
                [PSCustomObject]@{
                    Name = 'svc-a-20260101-000000'; VaultName = 'V'; Metadata = @{ Source = 'ADTestEnvironment' }
                }
                [PSCustomObject]@{
                    Name = 'svc-b-20260101-000000'; VaultName = 'V'; Metadata = @{ Source = 'ADTestEnvironment' }
                }
                [PSCustomObject]@{
                    Name = 'SomeoneElsesSecret'; VaultName = 'V'; Metadata = @{ Source = 'AnotherTool' }
                }
            )

            Mock Get-SecretVault {
                # No vault until -Force has silenced the question, so a missing reset fails a check
                # instead of stopping at a prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return $null }
                [PSCustomObject]@{ Name = 'V'; ModuleName = 'Microsoft.PowerShell.SecretStore' }
            }
            Mock Get-SecretInfo { $script:MockSecrets }
            Mock Remove-Secret { }
            Mock Unregister-SecretVault { }
            Mock Unlock-TestSecretStore { }
            Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $false } }
        }
    }

    Context 'Core Functionality' {

        Context 'Secrets are actually deleted' {

            It 'calls Remove-Secret rather than relying on Unregister-SecretVault' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force
                    Should-Invoke Remove-Secret -Times 2 -Exactly
                }
            }

            It 'still unregisters the vault afterwards' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force
                    Should-Invoke Unregister-SecretVault -Times 1 -Exactly
                }
            }

            It 'reports the number actually removed, not the number found' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force
                    $result | Should-HaveType 'ADTestSecretVaultRemovalResult'
                    $result.SecretsRemoved | Should-Be 2
                }
            }
        }

        Context 'Other tools are not collateral damage' {

            It 'removes only secrets carrying this module Source tag' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force
                    Should-NotInvoke Remove-Secret -ParameterFilter { $Name -eq 'SomeoneElsesSecret' }
                }
            }

            It 'removes both of its own' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force
                    Should-Invoke Remove-Secret -ParameterFilter {
                        $Name -eq 'svc-a-20260101-000000'
                    } -Times 1 -Exactly
                    Should-Invoke Remove-Secret -ParameterFilter {
                        $Name -eq 'svc-b-20260101-000000'
                    } -Times 1 -Exactly
                }
            }

            It 'removes nothing when no secret carries the tag' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretInfo {
                        @([PSCustomObject]@{
                                Name = 'Foreign'; VaultName = 'V'
                                Metadata = @{ Source = 'AnotherTool' }
                            })
                    }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force

                    Should-NotInvoke Remove-Secret
                    $result.SecretsRemoved | Should-Be 0
                }
            }

            It 'ignores secrets with no metadata at all' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretInfo {
                        @([PSCustomObject]@{ Name = 'Untagged'; VaultName = 'V'; Metadata = $null })
                    }

                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force
                    Should-NotInvoke Remove-Secret
                }
            }
        }

        Context 'Force still enumerates' {

            It 'cleans up under -Force, which is the unattended teardown path' {
                # Enumeration used to be skipped under -Force to avoid a password prompt, so the
                # path teardown actually uses never removed anything.
                InModuleScope TestEnvironment {
                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force
                    Should-Invoke Get-SecretInfo -Times 1 -Exactly
                }
            }
        }

        # The helper used to guard both steps with "$Force -or ShouldProcess(...)", so -Force
        # skipped ShouldProcess and -WhatIf could not stop it. Its only caller masks that today by
        # asking first, so these call the helper directly.
        Context 'WhatIf beats Force' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreState {
                        # As Get-SecretVault above: nothing to reset until the question is silenced.
                        $silenced = $ConfirmPreference -eq 'None' -or $WhatIfPreference
                        [PSCustomObject]@{ Configured = $silenced; Authentication = 'Password' }
                    }
                    Mock Reset-SecretStore { }
                }
            }

            It 'removes no secret and unregisters no vault under -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force -WhatIf

                    $result.SecretsRemoved | Should-Be 0
                    $result.VaultRemoved | Should-BeFalse
                    Should-Invoke Remove-Secret -Times 0 -Exactly
                    Should-Invoke Unregister-SecretVault -Times 0 -Exactly
                }
            }

            It 'resets no store under -ResetSecretStore -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore -Force -WhatIf

                    $result.SecretStoreReset | Should-BeFalse
                    Should-Invoke Reset-SecretStore -Times 0 -Exactly
                }
            }

            It 'removes, unregisters and resets under -ResetSecretStore -Force without -WhatIf' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore -Force

                    $result.SecretsRemoved | Should-Be 2
                    $result.VaultRemoved | Should-BeTrue
                    $result.SecretStoreReset | Should-BeTrue
                    Should-Invoke Reset-SecretStore -Times 1 -Exactly
                    # SecretStore refuses a password together with no authentication.
                    Should-Invoke Reset-SecretStore -Times 1 -Exactly -ParameterFilter {
                        $Authentication -eq 'None' -and $null -eq $Password
                    }
                }
            }

            It 'asks nothing under -Force when the caller asks for every confirmation' {
                InModuleScope TestEnvironment {
                    # With ConfirmPreference Low every ShouldProcess asks. A -Force that did not
                    # silence the question finds no vault and no store through the mocks above.
                    $ConfirmPreference = 'Low'

                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore -Force

                    $result.VaultRemoved | Should-BeTrue
                    $result.SecretStoreReset | Should-BeTrue
                }
            }

            It 'leaves a configured store alone without -ResetSecretStore' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force

                    $result.VaultRemoved | Should-BeTrue
                    $result.SecretStoreReset | Should-BeFalse
                    Should-Invoke Reset-SecretStore -Times 0 -Exactly
                }
            }

            It 'declares a high impact, so a call without -Force asks' {
                InModuleScope TestEnvironment {
                    $binding = (Get-Command -Name Remove-ADTestSecretVault).ScriptBlock.Attributes |
                        Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

                    $binding.ConfirmImpact | Should-Be ([System.Management.Automation.ConfirmImpact]::High)
                }
            }

            It 'asks nothing without -Force when the caller has already asked' {
                InModuleScope TestEnvironment {
                    # Remove-ADEnvironment asks once and sets this before it calls the helper.
                    $ConfirmPreference = 'None'

                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore

                    $result.VaultRemoved | Should-BeTrue
                    $result.SecretStoreReset | Should-BeTrue
                }
            }
        }

        Context 'A vault that does not exist' {

            It 'reports it and removes nothing' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretVault { $null }

                    $result = Remove-ADTestSecretVault -VaultName 'Missing' -Force

                    $result.VaultExists | Should-BeFalse
                    Should-NotInvoke Remove-Secret
                }
            }
        }

        Context 'A vault lookup that fails' {

            It 'records the failure as an error, not as a vault that was already removed' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretVault {
                        throw [System.IO.IOException]::new('The vault registry file is in use.')
                    }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force

                    $result.VaultExists | Should-BeFalse
                    $result.VaultRemoved | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 1
                    $result.Errors[0] | Should-BeLikeString "Could not look for vault 'V':*registry file is in use*"
                    @($result.Warnings | Where-Object { $_ -like '*was not found*' }) | Should-BeCollection -Count 0
                    Should-NotInvoke Remove-Secret
                    Should-NotInvoke Unregister-SecretVault
                }
            }

            It 'does not reset the store under -ResetSecretStore either' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretVault {
                        throw [System.IO.IOException]::new('The vault registry file is in use.')
                    }
                    Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true } }
                    Mock Reset-SecretStore { }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore -Force

                    @($result.Errors) | Should-BeCollection -Count 1
                    Should-NotInvoke Reset-SecretStore
                }
            }
        }

        Context 'A store whose state decides the reset' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Reset-SecretStore { }
                }
            }

            It 'resets a store that is locked' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Locked = $true } }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore -Force

                    $result.SecretStoreReset | Should-BeTrue
                    Should-Invoke Reset-SecretStore -Times 1 -Exactly
                }
            }

            It 'records a store that could not be read as an error, and does not reset it' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreState { throw [System.IO.IOException]::new('The file is in use.') }

                    $removeArgs = @{
                        VaultName = 'V'
                        ResetSecretStore = $true
                        Force = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-ADTestSecretVault @removeArgs

                    $result.SecretStoreReset | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 1
                    $result.Errors[0] | Should-BeLikeString 'Failed to reset SecretStore*The file is in use*'
                    Should-NotInvoke Reset-SecretStore
                }
            }
        }

        # The context above replaces Get-TestSecretStoreState. This one runs it, so that an error it
        # reads as a locked store is seen to reach the reset.
        Context 'A store whose file is in use' {

            It 'is not reset, and its error is recorded' {
                InModuleScope TestEnvironment {
                    $script:RealState = ${function:Get-TestSecretStoreState}
                    Mock Get-TestSecretStoreState { & $script:RealState }
                    $script:StoreError = [System.Management.Automation.PSInvalidOperationException]::new(
                        'Unable to read from local store file.')
                    $script:StoreError.Source = 'Microsoft.PowerShell.SecretStore'
                    Mock Get-TestSecretStoreConfiguration { throw $script:StoreError }
                    Mock Test-TestSecretStoreFile { $true }
                    Mock Reset-SecretStore { }

                    $removeArgs = @{
                        VaultName = 'V'
                        ResetSecretStore = $true
                        Force = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-ADTestSecretVault @removeArgs

                    $result.SecretStoreReset | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 1
                    $result.Errors[0] | Should-BeLikeString 'Failed to reset SecretStore*Unable to read*'
                    Should-NotInvoke Reset-SecretStore
                }
            }
        }

        # -GlobalVault was declared, documented with its own example, and threaded down from
        # Remove-ADEnvironment, but never read. These pin it to actually being consulted:
        # the switch is meaningless again the moment nothing asserts on it.
        Context 'GlobalVault is honoured rather than merely declared' {

            It 'warns when a global vault is removed without elevation' {
                InModuleScope TestEnvironment {
                    Mock Test-ADTestAdministrator { $false }

                    $removeArgs = @{
                        VaultName = 'V'
                        Force = $true
                        GlobalVault = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-ADTestSecretVault @removeArgs

                    @($result.Warnings) -join ' ' | Should-MatchString 'not running as administrator'
                }
            }

            It 'does not warn when elevated' {
                InModuleScope TestEnvironment {
                    Mock Test-ADTestAdministrator { $true }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force -GlobalVault

                    @($result.Warnings) -join ' ' | Should-NotMatchString 'not running as administrator'
                }
            }

            It 'does not consult elevation at all without the switch' {
                InModuleScope TestEnvironment {
                    Mock Test-ADTestAdministrator { $true }

                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force

                    Should-NotInvoke Test-ADTestAdministrator
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'A locked store' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # As the store behaves: every listing fails until a password has opened it.
                    $script:StoreOpen = $false
                    Mock Get-SecretInfo {
                        if (-not $script:StoreOpen) { throw 'A valid password is required to access the vault.' }
                        $script:MockSecrets
                    }
                }
            }

            It 'is opened with the password of the caller, and its secrets are removed' {
                InModuleScope TestEnvironment {
                    Mock Unlock-TestSecretStore { $script:StoreOpen = $true }
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                    $result = Remove-ADTestSecretVault -VaultName 'V' -VaultPassword $script:OwnPassword -Force

                    Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                    $result.SecretsRemoved | Should-Be 2
                    $result.VaultRemoved | Should-BeTrue
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'leaves the vault registered, with the reason, when nothing opens the store' {
                InModuleScope TestEnvironment {
                    Mock Unlock-TestSecretStore { throw 'The password is declined. Pass it with -VaultPassword.' }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force

                    $result.SecretsRemoved | Should-Be 0
                    $result.VaultRemoved | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 2
                    $result.Errors[0] | Should-BeLikeString '*is declined*pass it with -VaultPassword*'
                    $result.Errors[1] | Should-BeLikeString "Vault 'V' stays registered*"
                    Should-NotInvoke Unregister-SecretVault
                }
            }

            It 'finishes on the next run, once the store opens' {
                InModuleScope TestEnvironment {
                    $script:Registered = $true
                    Mock Get-TestSecretVault { if ($script:Registered) { [PSCustomObject]@{ Name = 'V' } } }
                    Mock Unregister-SecretVault { $script:Registered = $false }
                    Mock Unlock-TestSecretStore {
                        if ($null -eq $VaultPassword) { throw 'The password is declined.' }
                        $script:StoreOpen = $true
                    }
                    $null = Remove-ADTestSecretVault -VaultName 'V' -Force

                    $ownPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    $second = Remove-ADTestSecretVault -VaultName 'V' -VaultPassword $ownPassword -Force

                    $second.SecretsRemoved | Should-Be 2
                    $script:Registered | Should-BeFalse
                }
            }

            It 'is no error, and the vault goes, when -ResetSecretStore empties the store' {
                InModuleScope TestEnvironment {
                    Mock Unlock-TestSecretStore { throw 'The password is declined.' }
                    Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Locked = $true } }
                    Mock Reset-SecretStore { }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -ResetSecretStore -Force

                    $result.SecretStoreReset | Should-BeTrue
                    $result.VaultRemoved | Should-BeTrue
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'leaves the vault registered when the reset fails as well' {
                InModuleScope TestEnvironment {
                    Mock Unlock-TestSecretStore { throw 'The password is declined.' }
                    Mock Get-TestSecretStoreState { throw 'The file is in use.' }
                    Mock Reset-SecretStore { }

                    $removeArgs = @{
                        VaultName = 'V'
                        ResetSecretStore = $true
                        Force = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-ADTestSecretVault @removeArgs

                    $result.VaultRemoved | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 3
                    Should-NotInvoke Unregister-SecretVault
                }
            }
        }

        Context 'A secret that could not be removed' {

            It 'leaves the vault registered and removes the others' {
                InModuleScope TestEnvironment {
                    Mock Remove-Secret { throw 'Access denied.' } -ParameterFilter { $Name -like 'svc-a-*' }

                    $result = Remove-ADTestSecretVault -VaultName 'V' -Force

                    $result.SecretsRemoved | Should-Be 1
                    $result.VaultRemoved | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 2
                    $result.Errors[0] | Should-BeLikeString '*svc-a-*Access denied.'
                    # The ways out, for a cause that can be put right and for one that cannot.
                    $result.Errors[1] | Should-BeLikeString '*run the teardown again*-VaultPassword*'
                    $result.Errors[1] | Should-BeLikeString "*Unregister-SecretVault -Name 'V'*-ResetSecretStore*"
                    Should-NotInvoke Unregister-SecretVault
                }
            }
        }
    }
}
