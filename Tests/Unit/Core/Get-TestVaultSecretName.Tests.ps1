#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-TestVaultSecretName' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'names the provider, the host and the account' {
            InModuleScope TestEnvironment {
                $nameArgs = @{
                    Provider = 'Okta'
                    BaseUrl = 'https://lab.okta.com:8443/admin'
                    Account = 'client-1'
                }
                Get-TestVaultSecretName @nameArgs | Should-Be 'OktaEnvironment-lab.okta.com-client-1'
            }
        }
    }
}
