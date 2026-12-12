#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-TestRemovalResult' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'returns an empty list of strings for what was removed and for the errors' {
            InModuleScope TestEnvironment {
                $tally = New-TestRemovalResult

                $tally | Should-HaveType ([hashtable])
                @($tally.Keys | Sort-Object) -join ',' | Should-Be 'Errors,Removed'
                Should-HaveType -Actual $tally.Removed -Expected ([System.Collections.Generic.List[string]])
                Should-HaveType -Actual $tally.Errors -Expected ([System.Collections.Generic.List[string]])
                $tally.Removed.Count | Should-Be 0
                $tally.Errors.Count | Should-Be 0
            }
        }

        It 'gives each call lists of its own' {
            InModuleScope TestEnvironment {
                $users = New-TestRemovalResult
                $groups = New-TestRemovalResult

                $users.Removed.Add('zz-test-ada')
                $users.Errors.Add('zz-test-grace: refused')

                $users.Removed.Count | Should-Be 1
                $users.Removed[0] | Should-Be 'zz-test-ada'
                $users.Errors.Count | Should-Be 1
                $groups.Removed.Count | Should-Be 0
                $groups.Errors.Count | Should-Be 0
                [object]::ReferenceEquals($users.Removed, $users.Errors) | Should-BeFalse
            }
        }
    }
}
