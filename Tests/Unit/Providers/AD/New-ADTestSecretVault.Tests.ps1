#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Creating the SecretStore vault the AD seed keeps its service account passwords in. The store,
    and the default vault, are shared per user with every other module that has used them, so
    what is pinned here is what the step does when it cannot read that shared state: a vault
    lookup that failed is reported as a failed lookup, before and after the vault is created,
    and a listing of the vaults that failed leaves the default vault where it is.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }

    # The two modules are loaded here, real or stub, so that their commands resolve for Mock.
    foreach ($name in 'Microsoft.PowerShell.SecretManagement', 'Microsoft.PowerShell.SecretStore') {
        if (-not (Get-Module -Name $name)) { Import-Module -Name $name -ErrorAction Stop }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'OwnPassword', 'Registered', 'StoreLocked'
        )
    }
}


Describe 'New-ADTestSecretVault' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Registered = $false
            Mock Import-Module { }
            # A store that is configured with no password, so nothing is configured or unlocked.
            Mock Test-TestSecretStoreFile { $true }
            Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'None' } }
            Mock Set-SecretStoreConfiguration { }
            Mock Reset-SecretStore { }
            Mock Unlock-SecretStore { }
            Mock Register-SecretVault { $script:Registered = $true }
            Mock Unregister-SecretVault { }
            Mock Set-SecretVaultDefault { }
            # A lookup by name: the vault is there once it has been registered.
            Mock Get-SecretVault -ParameterFilter { $Name } -MockWith {
                if ($script:Registered) { [PSCustomObject]@{ Name = $Name; IsDefault = $false } }
            }
            # A listing, to find the default vault.
            Mock Get-SecretVault -ParameterFilter { -not $Name } -MockWith { }
        }
    }

    Context 'Core Functionality' {

        It 'registers the vault and makes it the default when no vault is the default' {
            InModuleScope TestEnvironment {
                $result = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop

                $result.VaultCreated | Should-BeTrue
                $result.IsDefault | Should-BeTrue
                Should-Invoke Register-SecretVault -Times 1 -Exactly
                Should-Invoke Set-SecretVaultDefault -Times 1 -Exactly -ParameterFilter { $Name -eq 'Lab' }
            }
        }

        It 'leaves the default with the vault that holds it' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault -ParameterFilter { -not $Name } -MockWith {
                    [PSCustomObject]@{ Name = 'SomebodyElse'; IsDefault = $true }
                }

                $result = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop

                $result.VaultCreated | Should-BeTrue
                $result.IsDefault | Should-BeFalse
                Should-Invoke Set-SecretVaultDefault -Times 0 -Exactly
            }
        }

        Context 'The shared store' {

            It 'sets up a store that was never set up, without a question' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreState {
                        [PSCustomObject]@{
                            Configured = $false
                            Authentication = $null
                        }
                    }
                    Mock Test-TestSecretStoreFile { $false }

                    $result = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop

                    $result.VaultCreated | Should-BeTrue
                    $result.VaultConfigured | Should-BeTrue
                    Should-Invoke Reset-SecretStore -Times 1 -Exactly -ParameterFilter {
                        $Authentication -eq 'None' -and $Interaction -eq 'None' -and $Force
                    }
                    # It asks for a password before it sets up a new store.
                    Should-NotInvoke Set-SecretStoreConfiguration
                }
            }

            It 'gives a store that was never set up the password of the caller, and opens it with that' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreState {
                        [PSCustomObject]@{
                            Configured = $false
                            Authentication = $null
                        }
                    }
                    Mock Test-TestSecretStoreFile { $false }
                    Mock Unlock-TestSecretStore { }
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                    $vaultArgs = @{
                        VaultName = 'Lab'
                        VaultPassword = $script:OwnPassword
                        ErrorAction = 'Stop'
                    }
                    $null = New-ADTestSecretVault @vaultArgs

                    Should-Invoke Reset-SecretStore -Times 1 -Exactly -ParameterFilter {
                        $Authentication -eq 'Password' -and $Interaction -eq 'None' -and
                        [object]::ReferenceEquals($Password, $script:OwnPassword)
                    }
                    Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                    # SecretStore reads no password, and no scope, from the parameters of a vault.
                    Should-Invoke Register-SecretVault -Times 1 -Exactly -ParameterFilter {
                        $null -eq $VaultParameters
                    }
                }
            }

            It 'makes no reset outside a try under SilentlyContinue when <State>' -ForEach @(
                @{ State = 'the file exists'; Unreadable = $false }
                @{ State = 'the state cannot be read'; Unreadable = $true }
            ) {
                # Pester runs a test inside a try, where every throw ends the command. A throw outside one
                # is switched off by SilentlyContinue, so this runs in a runspace of its own, with the
                # commands that touch the store replaced by ones that only write their name.
                $manifest = (Get-Module -Name TestEnvironment).Path -replace '\.psm1$', '.psd1'
                $shell = [powershell]::Create()
                try {
                    $null = $shell.AddScript({
                            param($Manifest, $Unreadable)
                            Import-Module -Name $Manifest
                            & (Get-Module -Name TestEnvironment) {
                                param($Unreadable)
                                $script:StateFails = $Unreadable
                                Set-Item -Path 'function:Import-Module' -Value { }
                                Set-Item -Path 'function:Test-TestSecretStoreFile' -Value { $true }
                                Set-Item -Path 'function:Get-TestSecretStoreState' -Value {
                                    if ($script:StateFails) { throw 'The configuration is damaged.' }
                                    [PSCustomObject]@{
                                        Configured = $false
                                        Authentication = $null
                                        Locked = $false
                                    }
                                }
                                foreach ($name in 'Reset-SecretStore', 'Register-SecretVault') {
                                    $record = { $script:StoreCalls.Add($MyInvocation.MyCommand.Name) }
                                    Set-Item -Path "function:$name" -Value $record
                                }
                                $script:StoreCalls = [System.Collections.Generic.List[string]]::new()
                                $null = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction SilentlyContinue
                                "calls: $($script:StoreCalls -join ', ')"
                            } $Unreadable
                        }).AddArgument($manifest).AddArgument($Unreadable)
                    $written = @($shell.Invoke())
                } finally {
                    $shell.Dispose()
                }

                $written | Should-BeCollection -Count 1
                $written[0] | Should-Be 'calls: '
            }

            It 'resets no store whose file exists, whatever its state says' {
                InModuleScope TestEnvironment {
                    # A reset deletes every secret in the store, so the state alone does not decide.
                    Mock Get-TestSecretStoreState {
                        [PSCustomObject]@{
                            Configured = $false
                            Authentication = $null
                        }
                    }
                    Mock Test-TestSecretStoreFile { $true }

                    { New-ADTestSecretVault -VaultName 'Lab' } | Should-Throw -ExceptionMessage '*its file exists*'

                    Should-NotInvoke Reset-SecretStore
                    Should-NotInvoke Register-SecretVault
                }
            }

            It 'ends with the error, and registers no vault, when the store could not be set up' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreState {
                        [PSCustomObject]@{
                            Configured = $false
                            Authentication = $null
                        }
                    }
                    Mock Test-TestSecretStoreFile { $false }
                    Mock Reset-SecretStore { Write-Error -Message 'The folder is read-only.' }

                    { New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Continue } |
                        Should-Throw -ExceptionMessage 'Could not set up SecretStore*The folder is read-only*'

                    Should-NotInvoke Register-SecretVault
                }
            }

            It 'resets no store that is <State>' -ForEach @(
                @{ State = 'open'; Locked = $false }
                @{ State = 'locked'; Locked = $true }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Locked = $Locked } {
                    param($Locked)
                    $script:StoreLocked = $Locked
                    Mock Get-TestSecretStoreState {
                        [PSCustomObject]@{
                            Configured = $true
                            Authentication = 'Password'
                            Locked = $script:StoreLocked
                        }
                    }
                    Mock Test-TestSecretStoreFile { $true }

                    $null = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop

                    Should-NotInvoke Reset-SecretStore
                }
            }

            It 'unlocks a locked store and does not reconfigure it' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration {
                        throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.'
                    }

                    $result = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop

                    $result.VaultCreated | Should-BeTrue
                    Should-Invoke Unlock-SecretStore -Times 1 -Exactly
                    Should-Invoke Set-SecretStoreConfiguration -Times 0 -Exactly
                }
            }

            It 'configures and registers nothing when the store could not be read' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration {
                        throw [System.IO.IOException]::new('The file is in use.')
                    }

                    { New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Continue } |
                        Should-Throw -ExceptionMessage '*Could not read the SecretStore configuration*in use*'

                    Should-NotInvoke Reset-SecretStore
                    Should-NotInvoke Set-SecretStoreConfiguration
                    Should-NotInvoke Register-SecretVault
                }
            }

            It 'offers no password to a store that is already open, with or without -NoDefaultPassword' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'Password' } }

                    $null = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop
                    $null = New-ADTestSecretVault -VaultName 'Lab' -NoDefaultPassword -ErrorAction Stop

                    Should-NotInvoke Unlock-SecretStore
                }
            }

            It 'refuses a locked store under -NoDefaultPassword when no password was given' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration {
                        throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.'
                    }

                    { New-ADTestSecretVault -VaultName 'Lab' -NoDefaultPassword -ErrorAction Stop } |
                        Should-Throw -ExceptionMessage '*requires a password and none was supplied*'

                    Should-NotInvoke Unlock-SecretStore
                }
            }

            It 'does not reconfigure a configured store when no vault can be read' {
                InModuleScope TestEnvironment {
                    # Every call fails, the listing too. Nobody is asked to change a store that has
                    # just answered that it is configured.
                    Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'Password' } }
                    Mock Get-SecretVault -ParameterFilter { $Name } -MockWith { throw 'registry unreadable' }
                    Mock Get-SecretVault -ParameterFilter { -not $Name } -MockWith { throw 'registry unreadable' }

                    { New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Stop } |
                        Should-Throw -FullyQualifiedErrorId 'ADTestSecretVaultLookupFailed,*'

                    Should-Invoke Set-SecretStoreConfiguration -Times 0 -Exactly
                    Should-Invoke Register-SecretVault -Times 0 -Exactly
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the lookup error, and creates nothing, when the vault could not be looked up' {
            InModuleScope TestEnvironment {
                # Not the error a vault that is not registered gives: the store could not be read.
                Mock Get-SecretVault -ParameterFilter { $Name } -MockWith {
                    Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                }

                $caught = $null
                try {
                    $null = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Continue
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-BeLikeString (
                    "Could not look up SecretStore vault 'Lab', so nothing was created: *could not be read*")
                Should-Invoke Register-SecretVault -Times 0 -Exactly
                Should-Invoke Set-SecretVaultDefault -Times 0 -Exactly
            }
        }

        It 'reports a failed check after creation as a failed lookup, not as a vault that was not created' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault -ParameterFilter { $Name } -MockWith {
                    if ($script:Registered) {
                        Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                    }
                }

                $caught = $null
                try {
                    $null = New-ADTestSecretVault -VaultName 'Lab' -ErrorAction Continue
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-BeLikeString (
                    "SecretStore vault 'Lab' was registered, but could not be looked up afterwards: " +
                    '*could not be read*')
                $caught.Exception.Message | Should-NotBeLikeString '*Failed to create*'
                Should-Invoke Register-SecretVault -Times 1 -Exactly
                Should-Invoke Set-SecretVaultDefault -Times 0 -Exactly
            }
        }

        It 'leaves the default vault as it is when the vaults could not be listed' {
            InModuleScope TestEnvironment {
                # Read as no default, this would take the default from another module.
                Mock Get-SecretVault -ParameterFilter { -not $Name } -MockWith {
                    Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                }

                $vaultArgs = @{
                    VaultName = 'Lab'
                    ErrorAction = 'Continue'
                    WarningAction = 'SilentlyContinue'
                }
                $result = New-ADTestSecretVault @vaultArgs

                $result.VaultCreated | Should-BeTrue
                $result.IsDefault | Should-BeFalse
                @($result.Warnings | Where-Object { $_ -like '*default vault was left as it is*' }) |
                    Should-BeCollection -Count 1
                Should-Invoke Set-SecretVaultDefault -Times 0 -Exactly
            }
        }
    }
}
