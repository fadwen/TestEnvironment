#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    SecretStore configuration is per USER, not per vault. ADTestEnvironment,
    OktaTestEnvironment and this module all register vaults against the same physical store, so
    anything one of them configures, the others inherit.

    Two facts make that dangerous, and both are pinned here:

    - Get-SecretStoreConfiguration THROWS when the store is locked, and that error is proof a
      password IS configured. Read as a plain failure it looks identical to "never configured",
      and the caller then tries to configure a store that already is one - which
      Set-SecretStoreConfiguration answers with a message about not being able to add a new
      password, describing a different problem entirely.
    - A swallowed unlock failure defers the error to every subsequent read and write, each of
      which then complains about the secret rather than about the password.

    Verified against a live machine where OktaTestEnvironment had configured the store first.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    # Pester can only mock a command it can resolve, and the CI runner has neither SecretStore nor
    # SecretManagement. The stubs supply the commands there, and this file adds them itself so
    # that it does not depend on a file that ran before it. See Tests/Stubs/README.md.
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    if (Get-Module -ListAvailable -Name Microsoft.PowerShell.SecretStore) {
        if (-not (Get-Module -Name Microsoft.PowerShell.SecretManagement)) { Import-Module Microsoft.PowerShell.SecretManagement -ErrorAction SilentlyContinue }
        if (-not (Get-Module -Name Microsoft.PowerShell.SecretStore)) { Import-Module Microsoft.PowerShell.SecretStore -ErrorAction SilentlyContinue }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Configured', 'OwnPassword', 'PromptError', 'StoreError'
        )
    }
}


Describe 'Get-TestSecretStoreState' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Test-TestSecretStoreFile { $true }
        }
    }

    Context 'Core Functionality' {

        It 'does not ask a store that has no file, because the question prompts for a new password' {
            InModuleScope TestEnvironment {
                Mock Test-TestSecretStoreFile { $false }
                Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'Password' } }

                $state = Get-TestSecretStoreState

                $state.Configured | Should-BeFalse
                $state.Locked | Should-BeFalse
                $state.Authentication | Should-BeNull
                Should-NotInvoke Get-TestSecretStoreConfiguration
            }
        }

        # What SecretStore 1.0.6 answers for a locked store set to prompt where nobody can be
        # prompted, on both editions: the error of the prompt. The first exception comes from
        # -NonInteractive, the second from a host without a prompt.
        It 'reads <Type> as a store that is locked' -ForEach @(
            @{ Type = 'System.Management.Automation.PSInvalidOperationException' }
            @{ Type = 'System.Management.Automation.Host.HostException' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type } {
                param($Type)
                $script:PromptError = ($Type -as [type])::new('Nobody can be prompted here.')
                Mock Get-TestSecretStoreConfiguration { throw $script:PromptError }

                $state = Get-TestSecretStoreState

                $state.Configured | Should-BeTrue
                $state.Locked | Should-BeTrue
                $state.Authentication | Should-Be 'Password'
            }
        }

        It 'ends with the store''s own error when the configuration could not be read' {
            InModuleScope TestEnvironment {
                # What a damaged configuration file gives.
                Mock Get-TestSecretStoreConfiguration {
                    throw [System.Security.Cryptography.CryptographicException]::new('Not a complete block.')
                }

                { Get-TestSecretStoreState } |
                    Should-Throw -ExceptionType ([System.Security.Cryptography.CryptographicException])
            }
        }

        It 'ends with the error of SecretStore itself, when that has the type of a prompt' {
            InModuleScope TestEnvironment {
                # What SecretStore 1.0.6 raises for a store without a password whose file is in use.
                $script:StoreError = [System.Management.Automation.PSInvalidOperationException]::new(
                    'Unable to read from local store file.')
                $script:StoreError.Source = 'Microsoft.PowerShell.SecretStore'
                Mock Get-TestSecretStoreConfiguration { throw $script:StoreError }

                { Get-TestSecretStoreState } |
                    Should-Throw -ExceptionMessage 'Unable to read from local store file.'
            }
        }

        It 'reports a configured store and the authentication it uses' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'None'; Interaction = 'None' } }

                $state = Get-TestSecretStoreState
                $state.Configured | Should-BeTrue
                $state.Authentication | Should-Be 'None'
            }
        }

        It 'treats a LOCKED store as configured, not as absent' {
            InModuleScope TestEnvironment {
                # The regression. This error is what a password-protected store returns when
                # locked, and reading it as "not configured" is what sends the caller into
                # reconfiguring a store another module owns.
                Mock Get-TestSecretStoreConfiguration {
                    throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.'
                }

                $state = Get-TestSecretStoreState
                $state.Configured | Should-BeTrue
                $state.Authentication | Should-Be 'Password'
                $state.Locked | Should-BeTrue
            }
        }
    }
}

Describe 'Initialize-TestSecretVault' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Configured = $false

            # Reported as present so the install branch is never reached. Mocking
            # Install-Module directly is not possible on a host where PowerShellGet is not
            # loaded - Pester cannot mock a command it cannot resolve - and the test would
            # then pass or fail depending on the machine rather than on the code.
            Mock Get-Module { [PSCustomObject]@{ Name = 'stub' } }
            Mock Import-Module { }
            Mock Set-SecretStoreConfiguration { $script:Configured = $true }
            Mock Register-SecretVault { }
            Mock Unlock-SecretStore { }
            Mock Get-SecretVault { $null }
            Mock Test-TestSecretStoreFile { $true }
        }
    }

    Context 'Core Functionality' {

        It 'configures a store that has never been configured' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $false; Authentication = $null; Locked = $false } }

                Initialize-TestSecretVault -VaultName 'Test' -Install -Confirm:$false | Out-Null

                Should-Invoke Set-SecretStoreConfiguration -Times 1 -Exactly
            }
        }

        It 'sets up a new store with the password it was given, and opens it with the same one' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                Mock Get-TestSecretStoreState {
                    [PSCustomObject]@{ Configured = $false; Authentication = $null; Locked = $false }
                }
                Mock Unlock-TestSecretStore { }

                $vaultArgs = @{ VaultName = 'Test'; VaultPassword = $script:OwnPassword; Confirm = $false }
                $null = Initialize-TestSecretVault @vaultArgs

                Should-Invoke Set-SecretStoreConfiguration -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($Password, $script:OwnPassword)
                }
                Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'opens a locked store with the password it was given' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                Mock Get-TestSecretStoreState {
                    [PSCustomObject]@{ Configured = $true; Authentication = 'Password'; Locked = $true }
                }
                Mock Unlock-TestSecretStore { }

                $vaultArgs = @{ VaultName = 'Test'; VaultPassword = $script:OwnPassword; Confirm = $false }
                $null = Initialize-TestSecretVault @vaultArgs

                Should-NotInvoke Set-SecretStoreConfiguration
                Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'NEVER reconfigures a store another module already configured' {
            InModuleScope TestEnvironment {
                # The property that keeps three modules from fighting. Reconfiguring re-encrypts a
                # store the others keep credentials in.
                Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Authentication = 'Password'; Locked = $true } }

                Initialize-TestSecretVault -VaultName 'Test' -Install -Confirm:$false | Out-Null

                Should-NotInvoke Set-SecretStoreConfiguration
            }
        }

        It 'adapts to a passwordless store rather than imposing a password on it' {
            InModuleScope TestEnvironment {
                # ADTestEnvironment prefers Authentication None. Finding that, this module uses it
                # rather than changing it - and must not try to unlock a store with no password.
                Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Authentication = 'None'; Locked = $false } }

                $result = Initialize-TestSecretVault -VaultName 'Test' -Install -Confirm:$false

                Should-NotInvoke Set-SecretStoreConfiguration
                Should-NotInvoke Unlock-SecretStore
                $result.Available | Should-BeTrue
            }
        }

        It 'registers the vault only when it does not already exist' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Authentication = 'None'; Locked = $false } }
                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Test' } }

                $result = Initialize-TestSecretVault -VaultName 'Test' -Install -Confirm:$false

                Should-NotInvoke Register-SecretVault
                $result.Created | Should-BeFalse
                $result.Available | Should-BeTrue
            }
        }

        Context 'With the store state read through Get-SecretStoreConfiguration' {
            # The tests above replace Get-TestSecretStoreState, so they prove what the vault does with
            # each state but not that the state is read correctly on the way in. These mock one layer
            # lower, so a store that throws because it is locked travels through the real state check
            # into the real initializer, which is the path that once reconfigured another module's
            # store.
            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration {
                        [PSCustomObject]@{ Authentication = 'Password'; Interaction = 'None' }
                    }
                }
            }

            It 'configures a store that has never been configured' {
                InModuleScope TestEnvironment {
                    Mock Test-TestSecretStoreFile { $false }

                    Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false | Out-Null

                    Should-NotInvoke Get-TestSecretStoreConfiguration
                    Should-Invoke Set-SecretStoreConfiguration -Times 1 -Exactly
                }
            }

            It 'NEVER reconfigures a store another module already configured' {
                InModuleScope TestEnvironment {
                    Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false | Out-Null

                    Should-NotInvoke Set-SecretStoreConfiguration
                }
            }

            It 'treats a LOCKED store as configured and unlocks it' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration {
                        throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.'
                    }

                    Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false | Out-Null

                    Should-NotInvoke Set-SecretStoreConfiguration
                    Should-Invoke Unlock-SecretStore -Times 1 -Exactly
                }
            }

            It 'offers no password to a store that is already open' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'Password' } }

                    $result = Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false

                    Should-NotInvoke Unlock-SecretStore
                    $result.Available | Should-BeTrue
                }
            }

            It 'adapts to a passwordless store rather than imposing a password on it' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'None'; Interaction = 'None' } }

                    $result = Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false

                    Should-NotInvoke Set-SecretStoreConfiguration
                    Should-NotInvoke Unlock-SecretStore
                    $result.Available | Should-BeTrue
                }
            }

            It 'registers the vault only when it does not already exist' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Test' } }

                    $result = Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false

                    Should-NotInvoke Register-SecretVault
                    $result.Created | Should-BeFalse
                    $result.Available | Should-BeTrue
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'reports a vault lookup that failed, and does not register the vault over it' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState {
                    [PSCustomObject]@{ Configured = $true; Authentication = 'None'; Locked = $false }
                }
                # Not the error a vault that is not registered gives: the store could not be read.
                Mock Get-SecretVault {
                    Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                }

                $caught = $null
                try {
                    $initializeArgs = @{
                        VaultName = 'Test'
                        Install = $true
                        Confirm = $false
                        ErrorAction = 'Continue'
                    }
                    $null = Initialize-TestSecretVault @initializeArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestSecretVaultLookupFailed*'
                $caught.Exception.Message |
                    Should-BeLikeString "Could not look up SecretStore vault 'Test'*could not be read*"
                Should-NotInvoke Register-SecretVault
            }
        }

        It 'configures and registers nothing when the store could not be read, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-TestSecretStoreConfiguration {
                    throw [System.Security.Cryptography.CryptographicException]::new('Not a complete block.')
                }

                $vaultArgs = @{ VaultName = 'Test'; Confirm = $false; ErrorAction = $Preference }
                { Initialize-TestSecretVault @vaultArgs } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretStoreUnreadable,*'

                Should-NotInvoke Set-SecretStoreConfiguration
                Should-NotInvoke Unlock-SecretStore
                Should-NotInvoke Register-SecretVault
            }
        }

        It 'fails loudly when the store cannot be unlocked' {
            InModuleScope TestEnvironment {
                # Swallowing this defers the error to every read and write that follows, each of
                # which then reports a missing secret rather than a wrong password.
                Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Authentication = 'Password'; Locked = $true } }
                Mock Unlock-SecretStore { throw 'Store file integrity check failed.' }

                { Initialize-TestSecretVault -VaultName 'Test' -Install -Confirm:$false -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage '*VaultPassword*'
            }
        }

        It 'names the other modules in that failure, because they are the likely cause' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Authentication = 'Password'; Locked = $true } }
                Mock Unlock-SecretStore { throw 'Store file integrity check failed.' }

                { Initialize-TestSecretVault -VaultName 'Test' -Install -Confirm:$false -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage '*per user and shared*OktaTestEnvironment*'
            }
        }

        Context 'With the store state read through Get-SecretStoreConfiguration' {
            # The tests above replace Get-TestSecretStoreState, so they prove what the vault does with
            # each state but not that the state is read correctly on the way in. These mock one layer
            # lower, so a store that throws because it is locked travels through the real state check
            # into the real initializer, which is the path that once reconfigured another module's
            # store.
            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration {
                        throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.'
                    }
                }
            }

            It 'fails loudly when the store cannot be unlocked' {
                InModuleScope TestEnvironment {
                    Mock Unlock-SecretStore { throw 'Store file integrity check failed.' }

                    { Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false -ErrorAction Stop } |
                        Should-Throw -ExceptionMessage '*VaultPassword*'
                }
            }

            It 'names the other modules in that failure, because they are the likely cause' {
                InModuleScope TestEnvironment {
                    Mock Unlock-SecretStore { throw 'Store file integrity check failed.' }

                    { Initialize-TestSecretVault -VaultName 'Test' -Confirm:$false -ErrorAction Stop } |
                        Should-Throw -ExceptionMessage '*per user and shared*OktaTestEnvironment*'
                }
            }
        }
    }
}
