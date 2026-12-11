#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Complete-TestResult' -Tag 'Unit', 'Private' {
    Context 'Core Functionality' {

        It 'turns the lists of a hashtable into arrays of the same element type' {
            InModuleScope TestEnvironment {
                $result = @{
                    Created = 2
                    Errors = [System.Collections.Generic.List[string]]::new()
                    Zones = [System.Collections.Generic.List[object]]::new()
                }
                $result.Errors.Add('first')
                $result.Errors.Add('second')
                $result.Zones.Add([PSCustomObject]@{ Name = 'zz-test-lab' })

                $completed = Complete-TestResult -Result $result

                Should-HaveType -Actual $completed.Errors -Expected ([string[]])
                $completed.Errors.Count | Should-Be 2
                $completed.Errors[0] | Should-Be 'first'
                $completed.Errors[1] | Should-Be 'second'
                Should-HaveType -Actual $completed.Zones -Expected ([object[]])
                $completed.Zones.Count | Should-Be 1
                $completed.Zones[0].Name | Should-Be 'zz-test-lab'
                $completed.Created | Should-Be 2
            }
        }

        It 'turns the lists of an object into arrays and hands the same object back' {
            InModuleScope TestEnvironment {
                $result = [PSCustomObject]@{
                    Name = 'zz-test-policy'
                    Linked = $false
                    Warnings = [System.Collections.Generic.List[string]]::new()
                }
                $result.Warnings.Add('not linked')

                $completed = Complete-TestResult -Result $result

                [object]::ReferenceEquals($completed, $result) | Should-BeTrue
                Should-HaveType -Actual $result.Warnings -Expected ([string[]])
                $result.Warnings.Count | Should-Be 1
                $result.Warnings[0] | Should-Be 'not linked'
                $result.Name | Should-Be 'zz-test-policy'
                $result.Linked | Should-BeFalse
            }
        }

        It 'makes an empty list an empty array, not null' {
            InModuleScope TestEnvironment {
                $result = @{ Errors = [System.Collections.Generic.List[string]]::new() }

                $completed = Complete-TestResult -Result $result

                Should-HaveType -Actual $completed.Errors -Expected ([string[]])
                $completed.Errors.Count | Should-Be 0
            }
        }

        It 'completes the tally a teardown keeps for each type of object' {
            InModuleScope TestEnvironment {
                $results = [PSCustomObject]@{
                    Users = New-TestRemovalResult
                    Groups = New-TestRemovalResult
                    WhatIf = $false
                }
                $results.Users.Removed.Add('zz-test-ada')
                $results.Groups.Errors.Add('zz-test-staff: refused')

                $completed = Complete-TestResult -Result $results

                foreach ($type in 'Users', 'Groups') {
                    Should-HaveType -Actual $completed.$type.Removed -Expected ([string[]])
                    Should-HaveType -Actual $completed.$type.Errors -Expected ([string[]])
                }
                $completed.Users.Removed.Count | Should-Be 1
                $completed.Users.Removed[0] | Should-Be 'zz-test-ada'
                $completed.Groups.Errors.Count | Should-Be 1
                $completed.Groups.Removed.Count | Should-Be 0
            }
        }

        It 'turns the ArrayList a job hands back into an array' {
            InModuleScope TestEnvironment {
                $errors = [System.Collections.ArrayList]::new()
                $null = $errors.Add('from a job')
                $result = @{ Errors = $errors }

                $completed = Complete-TestResult -Result $result

                Should-HaveType -Actual $completed.Errors -Expected ([object[]])
                $completed.Errors[0] | Should-Be 'from a job'
            }
        }

        It 'leaves a null, an array, a string and a number as they are' {
            InModuleScope TestEnvironment {
                $names = @('a', 'b')
                $result = @{ Missing = $null; Names = $names; Text = 'text'; Total = 3 }

                $completed = Complete-TestResult -Result $result

                $null -eq $completed.Missing | Should-BeTrue
                [object]::ReferenceEquals($completed.Names, $names) | Should-BeTrue
                $completed.Text | Should-Be 'text'
                $completed.Total | Should-Be 3
            }
        }
    }
}
