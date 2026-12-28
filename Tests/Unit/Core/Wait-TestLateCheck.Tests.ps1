#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variable these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -Name 'LateAnswers' -ErrorAction SilentlyContinue
    }
}

Describe 'Wait-TestLateCheck' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Start-Sleep { }
            # What each further verification finds of the two groups and the two users, in order.
            $script:LateAnswers = [System.Collections.Generic.Queue[object]]::new()
            Mock Test-EntraEnvironment {
                $answer = $script:LateAnswers.Dequeue()
                if ($answer -is [string]) { throw $answer }
                $checks = @(
                    New-TestEnvironmentCheck -Name 'Groups' -Expected 'g1', 'g2' -Found $answer.Groups
                    New-TestEnvironmentCheck -Name 'Users' -Expected 'u1', 'u2' -Found $answer.Users
                )
                New-TestEnvironmentVerification -Provider 'Entra' -Target 'tenant-1' -Check $checks -Quiet
            }
        }
    }

    Context 'Core Functionality' {

        It 'stops at the read that passes, and keeps what had passed whatever that read says' {
            InModuleScope TestEnvironment {
                $script:LateAnswers.Enqueue(@{ Groups = @('g1'); Users = @('u1', 'u2') })
                $first = Test-EntraEnvironment
                $script:LateAnswers.Enqueue(@{ Groups = @('g1'); Users = @('u1', 'u2') })
                $script:LateAnswers.Enqueue(@{ Groups = @('g1', 'g2'); Users = @('u1') })
                $waitArgs = @{ Delay = 10, 20, 30; Call = { Test-EntraEnvironment } }

                $result = Wait-TestLateCheck -Verification $first @waitArgs

                $result | Should-HaveType 'TestLateCheckResult'
                $result.Failure | Should-BeNull
                $result.Verification.Passed | Should-BeTrue
                $result.Verification.Provider | Should-Be 'Entra'
                $result.Verification.Target | Should-Be 'tenant-1'
                @($result.Verification.Checks.Name) | Should-BeCollection @('Groups', 'Users')
                Should-Invoke Start-Sleep -Times 2 -Exactly
                Should-Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 10 }
                Should-Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 20 }
            }
        }

        It 'ends after the last pause with what the last read found' {
            InModuleScope TestEnvironment {
                $script:LateAnswers.Enqueue(@{ Groups = @(); Users = @('u1', 'u2') })
                $first = Test-EntraEnvironment
                foreach ($number in 1, 2) {
                    $script:LateAnswers.Enqueue(@{ Groups = @('g1'); Users = @('u1', 'u2') })
                }
                $waitArgs = @{ Delay = 10, 20; Call = { Test-EntraEnvironment } }

                $result = Wait-TestLateCheck -Verification $first @waitArgs

                $result.Failure | Should-BeNull
                $result.Verification.Passed | Should-BeFalse
                @($result.Verification.Checks[0].Missing) | Should-BeCollection @('g2')
                Should-Invoke Start-Sleep -Times 2 -Exactly
            }
        }

        It 'takes an answer in place of what was not read, and never what was not read in place of one' {
            InModuleScope TestEnvironment {
                Mock Test-EntraEnvironment {
                    $checks = $script:LateAnswers.Dequeue()
                    New-TestEnvironmentVerification -Provider 'Entra' -Target 't' -Check $checks -Quiet
                }
                $lacking = New-TestEnvironmentCheck -Name 'Groups' -Expected 'g1' -Found @()
                $script:LateAnswers.Enqueue(@(
                        $lacking
                        New-TestEnvironmentCheck -Name 'Zones' -Unread
                        New-TestEnvironmentCheck -Name 'Roles' -Unread
                        New-TestEnvironmentCheck -Name 'Policies' -FoundCount 2
                    ))
                $first = Test-EntraEnvironment
                $script:LateAnswers.Enqueue(@(
                        New-TestEnvironmentCheck -Name 'Groups' -Unread
                        New-TestEnvironmentCheck -Name 'Zones' -Expected 'z1' -Found @()
                        New-TestEnvironmentCheck -Name 'Roles' -FoundCount 3
                        New-TestEnvironmentCheck -Name 'Policies' -Unread
                    ))

                $result = Wait-TestLateCheck -Verification $first -Delay 10 -Call { Test-EntraEnvironment }

                $checks = @($result.Verification.Checks)
                @($checks.Kind) | Should-BeCollection @('Identity', 'Identity', 'Count', 'Count')
                @($checks[0].Missing) | Should-BeCollection @('g1')
                @($checks[1].Missing) | Should-BeCollection @('z1')
                $checks[2].Found | Should-Be 3
                $checks[3].Found | Should-Be 2
                $result.Verification.Passed | Should-BeFalse
            }
        }

        Context 'A check that looks at the objects that exist' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Test-EntraEnvironment {
                        $checks = $script:LateAnswers.Dequeue()
                        New-TestEnvironmentVerification -Provider 'Entra' -Target 't' -Check $checks -Quiet
                    }
                }
            }

            It 'is judged again once a late object of <Objects> gives <Values> more to judge' -ForEach @(
                @{ Objects = 'Directory extensions'; Values = 'Directory extension values' }
                @{ Objects = 'Users'; Values = 'User display names' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Objects = $Objects; Values = $Values } {
                    param($Objects, $Values)
                    $late = New-TestEnvironmentCheck -Name $Objects -Expected 'a', 'b' -Found 'a'
                    $there = New-TestEnvironmentCheck -Name $Objects -Expected 'a', 'b' -Found 'a', 'b'
                    $script:LateAnswers.Enqueue(@($late, (New-TestEnvironmentCheck -Name $Values -Compared 1)))
                    $first = Test-EntraEnvironment
                    $wrong = New-TestEnvironmentCheck -Name $Values -Compared 2 -Mismatch 'b: not there'
                    $script:LateAnswers.Enqueue(@($there, $wrong))
                    $script:LateAnswers.Enqueue(@($there, (New-TestEnvironmentCheck -Name $Values -Compared 2)))

                    $waitArgs = @{ Verification = $first; Delay = 10, 20, 30; Call = { Test-EntraEnvironment } }
                    $result = Wait-TestLateCheck @waitArgs

                    $result.Verification.Passed | Should-BeTrue
                    @($result.Verification.Checks.Expected) | Should-BeCollection @(2, 2)
                    Should-Invoke Start-Sleep -Times 2 -Exactly
                }
            }

            It 'fails when what the late object brought is wrong to the end' {
                InModuleScope TestEnvironment {
                    $late = New-TestEnvironmentCheck -Name 'Users' -Expected 'a', 'b' -Found 'a'
                    $there = New-TestEnvironmentCheck -Name 'Users' -Expected 'a', 'b' -Found 'a', 'b'
                    $script:LateAnswers.Enqueue(
                        @($late, (New-TestEnvironmentCheck -Name 'User display names' -Compared 1)))
                    $first = Test-EntraEnvironment
                    $wrong = New-TestEnvironmentCheck -Name 'User display names' -Compared 2 -Mismatch 'b: wrong'
                    foreach ($number in 1, 2) { $script:LateAnswers.Enqueue(@($there, $wrong)) }

                    $result = Wait-TestLateCheck -Verification $first -Delay 10, 20 -Call { Test-EntraEnvironment }

                    $result.Verification.Passed | Should-BeFalse
                    @($result.Verification.Checks[1].Missing) | Should-BeCollection @('b: wrong')
                }
            }

            It 'does not pass on an answer that judged less than an earlier one' {
                InModuleScope TestEnvironment {
                    $wrong = New-TestEnvironmentCheck -Name 'User display names' -Compared 2 -Mismatch 'b: wrong'
                    $script:LateAnswers.Enqueue(@($wrong))
                    $first = Test-EntraEnvironment
                    $less = New-TestEnvironmentCheck -Name 'User display names' -Compared 1
                    foreach ($number in 1, 2) { $script:LateAnswers.Enqueue(@($less)) }

                    $result = Wait-TestLateCheck -Verification $first -Delay 10, 20 -Call { Test-EntraEnvironment }

                    $result.Verification.Passed | Should-BeFalse
                    $result.Verification.Checks[0].Expected | Should-Be 2
                    Should-Invoke Start-Sleep -Times 2 -Exactly
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'ends at a verification that fails to run, with its error and what was known before' {
            InModuleScope TestEnvironment {
                $script:LateAnswers.Enqueue(@{ Groups = @('g1'); Users = @('u1', 'u2') })
                $first = Test-EntraEnvironment
                $script:LateAnswers.Enqueue('The service did not answer.')
                $waitArgs = @{ Delay = 10, 20; Call = { Test-EntraEnvironment } }

                $result = Wait-TestLateCheck -Verification $first @waitArgs

                $result.Failure.Exception.Message | Should-Be 'The service did not answer.'
                @($result.Verification.Checks[0].Missing) | Should-BeCollection @('g2')
                Should-Invoke Start-Sleep -Times 1 -Exactly
            }
        }
    }
}
