#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Get-TestSecretVault is how a teardown asks whether a SecretManagement vault is registered.
    Get-SecretVault -ErrorAction SilentlyContinue gave the same nothing for a vault that is not
    registered and for a lookup that failed, so the AD teardown reported "vault was not found"
    and a clean result while the vault and its stored passwords stayed behind.

    The error for a vault that is not registered is the one SecretManagement 1.1.2 raises on
    PowerShell 7.6: non-terminating, GetSecretVaultNotFound, an ItemNotFoundException, with the
    message "Vault <name> does not exist in registry."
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
            'TestNotRegistered'
        )
    }
}


Describe 'Get-TestSecretVault' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestNotRegistered = {
                param([string]$Name)
                [System.Management.Automation.ErrorRecord]::new(
                    [System.Management.Automation.ItemNotFoundException]::new(
                        "Vault $Name does not exist in registry."),
                    'GetSecretVaultNotFound',
                    [System.Management.Automation.ErrorCategory]::ObjectNotFound,
                    $Name)
            }
        }
    }

    Context 'Parameter Validation' {

        It 'declares VaultName as a mandatory string' {
            InModuleScope TestEnvironment {
                Get-Command -Name Get-TestSecretVault |
                    Should-HaveParameter -ParameterName VaultName -Type ([string]) -Mandatory
            }
        }
    }

    Context 'Core Functionality' {

        It 'returns the vault that is registered under the name' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault { [PSCustomObject]@{ Name = $Name[0]; ModuleName = 'Store' } }

                $vault = @(Get-TestSecretVault -VaultName 'Lab')

                $vault | Should-BeCollection -Count 1
                $vault[0].Name | Should-Be 'Lab'
                # The -ErrorAction the helper passed, not the session's preference: the runner
                # sets that to Stop, and a filter on it would pass whatever the helper asked for.
                Should-Invoke Get-SecretVault -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'Lab' -and $PesterBoundParameters['ErrorAction'] -eq 'Stop'
                }
            }
        }

        It 'returns nothing, without an error, for a vault that is not registered' {
            InModuleScope TestEnvironment {
                # Written as the cmdlet writes it: non-terminating, which -ErrorAction Stop raises.
                Mock Get-SecretVault { Write-Error -ErrorRecord (& $script:TestNotRegistered 'Lab') }

                $output = @(Get-TestSecretVault -VaultName 'Lab' -ErrorAction Stop 2>&1)

                $output.Count | Should-Be 0
            }
        }

        It 'returns nothing for an ItemNotFoundException under another error id' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault {
                    throw [System.Management.Automation.ItemNotFoundException]::new('No such vault.')
                }

                $output = @(Get-TestSecretVault -VaultName 'Lab' -ErrorAction Stop 2>&1)

                $output.Count | Should-Be 0
            }
        }

        It 'returns nothing when the SecretManagement commands are not installed' {
            InModuleScope TestEnvironment {
                Mock Get-Command { } -ParameterFilter { $Name -eq 'Get-SecretVault' }
                Mock Get-SecretVault { throw 'must not be called' }

                $output = @(Get-TestSecretVault -VaultName 'Lab' -ErrorAction Stop 2>&1)

                $output.Count | Should-Be 0
                Should-NotInvoke Get-SecretVault
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the original error when the lookup fails for another reason' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault {
                    throw [System.IO.IOException]::new('The vault registry file is in use.')
                }

                { Get-TestSecretVault -VaultName 'Lab' } |
                    Should-Throw -ExceptionType ([System.IO.IOException]) -ExceptionMessage '*registry file is in use*'
            }
        }

        It 'ends with the error whatever the caller asked to be done with errors' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault {
                    Write-Error -Message 'Access to the registry is denied.' -Category PermissionDenied
                }

                { Get-TestSecretVault -VaultName 'Lab' -ErrorAction SilentlyContinue } |
                    Should-Throw -ExceptionMessage '*registry is denied*'
            }
        }
    }
}
