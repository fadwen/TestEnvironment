#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The check the AD vault step runs before it touches SecretStore. What is pinned is the one
    choice a caller makes: by default a missing module is installed, and -SkipInstall only looks.
    Nothing here reaches the Gallery: the installer and the module listing are mocked.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Installed'
        )
    }
}


Describe 'Test-ADTestSecretStorePrerequisite' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Installed = [System.Collections.Generic.List[string]]::new()
            Mock Write-Verbose { }
            Mock Get-Module -ParameterFilter { $ListAvailable } -MockWith {
                if ($script:Installed -contains $Name) {
                    [PSCustomObject]@{ Name = $Name; Version = [version]'1.1.2' }
                }
            }
            Mock Install-TestRequiredModule { $script:Installed.Add($Name) }
            Mock Import-Module { }
        }
    }

    Context 'Parameter Validation' {

        It 'takes the choice not to install as a switch' {
            InModuleScope TestEnvironment {
                Get-Command -Name Test-ADTestSecretStorePrerequisite |
                    Should-HaveParameter -ParameterName SkipInstall -Type ([switch])
            }
        }
    }

    Context 'Core Functionality' {

        It 'installs and imports a missing module by default' {
            InModuleScope TestEnvironment {
                $result = Test-ADTestSecretStorePrerequisite
                $result | Should-HaveType 'ADTestSecretStorePrerequisite'

                $result.AllModulesAvailable | Should-BeFalse
                @($result.ModulesInstalled) | Should-BeCollection -Count 2
                @($result.ModulesImported) | Should-BeCollection -Count 2
                Should-Invoke Install-TestRequiredModule -Times 2 -Exactly
            }
        }

        It 'only reports a missing module under -SkipInstall' {
            InModuleScope TestEnvironment {
                $result = Test-ADTestSecretStorePrerequisite -SkipInstall -WarningVariable warnings -WarningAction SilentlyContinue

                $result.AllModulesAvailable | Should-BeFalse
                @($warnings | Where-Object { "$_" -eq 'Some SecretStore prerequisites are not satisfied' }) | Should-BeCollection -Count 1
                @($result.ModulesInstalled) | Should-BeCollection -Count 0
                @($result.ModulesImported) | Should-BeCollection -Count 0
                Should-Invoke Install-TestRequiredModule -Times 0 -Exactly
                Should-Invoke Import-Module -Times 0 -Exactly
            }
        }

        It 'installs nothing when both modules are already there' {
            InModuleScope TestEnvironment {
                $script:Installed.Add('Microsoft.PowerShell.SecretManagement')
                $script:Installed.Add('Microsoft.PowerShell.SecretStore')

                $result = Test-ADTestSecretStorePrerequisite

                $result.AllModulesAvailable | Should-BeTrue
                @($result.ModulesImported) | Should-BeCollection -Count 2
                Should-Invoke Install-TestRequiredModule -Times 0 -Exactly
            }
        }
    }
}
