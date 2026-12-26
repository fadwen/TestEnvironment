#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Unlock-TestSecretStore holds the one list of passwords this module opens the shared SecretStore
    with. Reading a secret, removing one and setting a vault up all go through it, so a store one
    of them can open the others can too. The order of the list is pinned here, and that a caller's
    own password is never followed by a default.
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

    # Loaded here, real or stub, so that its command resolves for Mock.
    foreach ($name in 'Microsoft.PowerShell.SecretManagement', 'Microsoft.PowerShell.SecretStore') {
        if (-not (Get-Module -Name $name)) { Import-Module -Name $name -ErrorAction Stop }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Attempts', 'Opens', 'StoreState'
        )
    }
}


Describe 'Unlock-TestSecretStore' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-Module -ParameterFilter { $ListAvailable } -MockWith { [PSCustomObject]@{ Name = 'stub' } }
            Mock Import-Module { }
            Mock Get-TestSecretStoreState { [PSCustomObject]@{ Configured = $true; Authentication = 'Password'; Locked = $true } }
            $script:Attempts = [System.Collections.Generic.List[string]]::new()
            $script:Opens = 'none-of-them'
            Mock Unlock-SecretStore {
                $plain = ConvertFrom-TestSecureString -SecureString $Password
                $script:Attempts.Add($plain)
                if ($plain -ne $script:Opens) { throw 'A valid password is required.' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'stops at the default that opens the store' {
            InModuleScope TestEnvironment {
                $script:Opens = 'ADTestEnvironmentPassword'

                Unlock-TestSecretStore

                $script:Attempts | Should-BeCollection -Count 3
                $script:Attempts[0] | Should-Be 'TestEnvironmentPassword'
                $script:Attempts[1] | Should-Be 'OktaTestEnvironmentPassword'
                $script:Attempts[2] | Should-Be 'ADTestEnvironmentPassword'
            }
        }

        It 'tries a password the caller named, and no default after it' {
            InModuleScope TestEnvironment {
                $password = ConvertTo-TestSecureString -PlainText 'mine'

                { Unlock-TestSecretStore -VaultPassword $password } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretStoreNotOpened,*' -ExceptionMessage (
                        '*with the password given as -VaultPassword: A valid password is required.')

                $script:Attempts | Should-BeCollection -Count 1
                $script:Attempts[0] | Should-Be 'mine'
            }
        }

        It 'tries the defaults when the password it is passed is null, as a splat passes it' {
            InModuleScope TestEnvironment {
                $script:Opens = 'EntraTestEnvironmentPassword'

                Unlock-TestSecretStore -VaultPassword $null

                $script:Attempts | Should-BeCollection -Count 4
            }
        }

        It 'offers no default to a store that is not locked, because a declined one would lock it' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState {
                    [PSCustomObject]@{
                        Configured = $true
                        Authentication = 'Password'
                        Locked = $false
                    }
                }

                Unlock-TestSecretStore
                Unlock-TestSecretStore -VaultPassword $null

                Should-NotInvoke Unlock-SecretStore
            }
        }

        It 'offers nothing, and reports nothing, for a store that <Case>' -ForEach @(
            @{
                Case = 'was never set up, because that would create it'
                Configured = $false
                Authentication = $null
            }
            @{
                Case = 'has no password, because it declines every one'
                Configured = $true
                Authentication = 'None'
            }
        ) {
            $values = @{ Configured = $Configured; Authentication = $Authentication }
            InModuleScope TestEnvironment -Parameters $values {
                param($Configured, $Authentication)
                $script:StoreState = [PSCustomObject]@{
                    Configured = $Configured
                    Authentication = $Authentication
                    Locked = $false
                }
                Mock Get-TestSecretStoreState { $script:StoreState }

                Unlock-TestSecretStore -ErrorAction Stop
                $password = ConvertTo-TestSecureString -PlainText 'mine'
                Unlock-TestSecretStore -VaultPassword $password -ErrorAction Stop

                Should-NotInvoke Unlock-SecretStore
            }
        }

        It 'offers the password the caller named to a store that is not locked' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState {
                    [PSCustomObject]@{
                        Configured = $true
                        Authentication = 'Password'
                        Locked = $false
                    }
                }
                $script:Opens = 'mine'

                Unlock-TestSecretStore -VaultPassword (ConvertTo-TestSecureString -PlainText 'mine')

                $script:Attempts | Should-BeCollection -Count 1
            }
        }

        It 'does nothing where SecretStore is not installed' {
            InModuleScope TestEnvironment {
                Mock Get-Module -ParameterFilter { $ListAvailable } -MockWith { }

                Unlock-TestSecretStore

                Should-NotInvoke Unlock-SecretStore
            }
        }
    }

    Context 'Error Handling' {

        It 'names -VaultPassword and keeps the error of the store when nothing opens it' {
            InModuleScope TestEnvironment {
                $failure = { Unlock-TestSecretStore } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretStoreNotOpened,*' -ExceptionMessage (
                        '*could not be opened: A valid password is required. *pass it with -VaultPassword.')

                $failure.Exception.InnerException.Message | Should-Be 'A valid password is required.'
                $script:Attempts | Should-BeCollection -Count 4
            }
        }

        It 'ends with the store''s error, and offers nothing, when its state could not be read' {
            InModuleScope TestEnvironment {
                Mock Get-TestSecretStoreState { throw 'The configuration file is damaged.' }

                { Unlock-TestSecretStore -ErrorAction Continue } | Should-Throw -ExceptionMessage (
                    '*could not be opened: *is damaged. If it is locked*-VaultPassword.')

                Should-NotInvoke Unlock-SecretStore
            }
        }
    }
}
