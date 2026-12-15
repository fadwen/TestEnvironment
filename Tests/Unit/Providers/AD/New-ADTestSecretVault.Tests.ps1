#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Creating the SecretStore vault the AD seed keeps its service account passwords in. The store,
    and the default vault, are shared per user with every other module that has used them, so
    what is pinned here is what the step does when it cannot read that shared state: a vault
    lookup that failed is reported as a failed lookup, before and after the vault is created,
    and a listing of the vaults that failed leaves the default vault where it is.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # SecretManagement and SecretStore are absent on the CI runner, and Pester cannot mock a
    # command that does not exist. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }

    # The two modules are loaded here, real or stub, so that their commands resolve for Mock.
    foreach ($name in 'Microsoft.PowerShell.SecretManagement', 'Microsoft.PowerShell.SecretStore') {
        if (-not (Get-Module -Name $name)) { Import-Module -Name $name -ErrorAction Stop }
    }
}


Describe 'New-ADTestSecretVault' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Registered = $false
            $script:Listings = 0
            Mock Import-Module { }
            # A store that is configured with no password, so nothing is configured or unlocked.
            Mock Get-SecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'None' } }
            Mock Register-SecretVault { $script:Registered = $true }
            Mock Unregister-SecretVault { }
            Mock Set-SecretVaultDefault { }
            # A lookup by name: the vault is there once it has been registered.
            Mock Get-SecretVault -ParameterFilter { $Name } -MockWith {
                if ($script:Registered) { [PSCustomObject]@{ Name = $Name; IsDefault = $false } }
            }
            # A listing: once to see that the store answers, once to find the default vault.
            Mock Get-SecretVault -ParameterFilter { -not $Name } -MockWith { $script:Listings++ }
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
                $caught.Exception.Message | Should-BeLikeString '*Failed to create AD test secret vault*could not be read*'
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
                $caught.Exception.Message | Should-BeLikeString '*could not be read*'
                $caught.Exception.Message | Should-NotBeLikeString '*verification failed*'
                Should-Invoke Set-SecretVaultDefault -Times 0 -Exactly
            }
        }

        It 'leaves the default vault as it is when the vaults could not be listed' {
            InModuleScope TestEnvironment {
                # The first listing, that the store answers, succeeds; the one that looks for the
                # default fails. Read as no default, it would take the default from another module.
                Mock Get-SecretVault -ParameterFilter { -not $Name } -MockWith {
                    $script:Listings++
                    if ($script:Listings -gt 1) {
                        Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                    }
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
