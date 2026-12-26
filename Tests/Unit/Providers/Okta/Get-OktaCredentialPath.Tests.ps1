#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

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

        It 'needs no org when the caller has a path of its own' {
            InModuleScope TestEnvironment {
                Get-OktaCredentialPath -Path ' C:\elsewhere\x.json ' | Should-Be 'C:\elsewhere\x.json'
            }
        }

        It 'derives the record path from the org host when the path is only white space' {
            InModuleScope TestEnvironment {
                Mock Get-TestCredentialRoot { 'TestDrive:/.testenvironment' }
                Mock Test-Path { $false }

                $resolved = Get-OktaCredentialPath -OrgUrl 'https://trial-1.okta.com' -Path '   '

                $resolved | Should-BeLikeString '*trial-1.okta.com.serviceapp.json'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to derive a path with no org and no path' {
            InModuleScope TestEnvironment {
                { Get-OktaCredentialPath -Path '  ' } | Should-Throw -ExceptionMessage '*no host component*'
            }
        }
    }
}
