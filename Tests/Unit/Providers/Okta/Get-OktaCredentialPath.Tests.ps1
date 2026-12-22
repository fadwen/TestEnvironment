#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-OktaCredentialPath' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'returns a caller-supplied path without the white space around it' {
            InModuleScope TestEnvironment {
                Get-OktaCredentialPath -OrgUrl 'https://trial-1.okta.com' -Path ' C:\elsewhere\x.json ' |
                    Should-Be 'C:\elsewhere\x.json'
            }
        }
    }
}
