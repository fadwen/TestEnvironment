#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Join-TestTeardownType' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'joins every phrase in the order of the map, with a final and' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users'; Groups = 'groups'; Apps = 'lab apps' }

                Join-TestTeardownType -Type $type | Should-Be 'users, groups and lab apps'
            }
        }

        It 'leaves out the phrase of each kept type' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users'; Groups = 'groups'; Apps = 'lab apps' }

                Join-TestTeardownType -Type $type -Keep 'Groups' | Should-Be 'users and lab apps'
                Join-TestTeardownType -Type $type -Keep 'Users', 'Apps' | Should-Be 'groups'
            }
        }

        It 'returns an empty string when every type is kept' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users'; Groups = 'groups' }

                Join-TestTeardownType -Type $type -Keep 'Users', 'Groups' | Should-Be ''
            }
        }
    }
}
