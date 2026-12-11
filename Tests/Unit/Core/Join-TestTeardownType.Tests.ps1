#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Join-TestTeardownType' -Tag 'Unit', 'Private' {

    Context 'Parameter Validation' {

        It 'refuses a sentence with no place for the list' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users' }

                { Join-TestTeardownType -Type $type -Sentence 'This deletes things.' } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'joins every phrase in the order of the map, with a final and' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users'; Groups = 'groups'; Apps = 'lab apps' }

                Join-TestTeardownType -Type $type -Sentence 'This deletes the {0}.' |
                    Should-Be 'This deletes the users, groups and lab apps.'
            }
        }

        It 'leaves out the phrase of each kept type' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users'; Groups = 'groups'; Apps = 'lab apps' }

                Join-TestTeardownType -Type $type -Keep 'Groups' -Sentence 'This deletes the {0}.' |
                    Should-Be 'This deletes the users and lab apps.'
                Join-TestTeardownType -Type $type -Keep 'Users', 'Apps' -Sentence 'This deletes the {0}.' |
                    Should-Be 'This deletes the groups.'
            }
        }

        It 'says the run deletes none of the seeded types when every type is kept' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users'; Groups = 'groups' }

                Join-TestTeardownType -Type $type -Keep 'Users', 'Groups' -Sentence 'This deletes the {0} in x.' |
                    Should-Be 'Every type of seeded object is kept, so this run deletes none of them.'
            }
        }

        It 'leaves braces elsewhere in the sentence as they are' {
            InModuleScope TestEnvironment {
                $type = [ordered]@{ Users = 'users' }

                Join-TestTeardownType -Type $type -Sentence 'This deletes the {0} in https://x/{tenant}.' |
                    Should-Be 'This deletes the users in https://x/{tenant}.'
            }
        }
    }
}
