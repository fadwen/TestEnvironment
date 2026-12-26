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
                $waitArgs = @{ CheckName = 'Groups'; Delay = 10, 20, 30; Call = { Test-EntraEnvironment } }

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
                $waitArgs = @{ CheckName = 'Groups'; Delay = 10, 20; Call = { Test-EntraEnvironment } }

                $result = Wait-TestLateCheck -Verification $first @waitArgs

                $result.Failure | Should-BeNull
                $result.Verification.Passed | Should-BeFalse
                @($result.Verification.Checks[0].Missing) | Should-BeCollection @('g2')
                Should-Invoke Start-Sleep -Times 2 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'ends at a verification that fails to run, with its error and what was known before' {
            InModuleScope TestEnvironment {
                $script:LateAnswers.Enqueue(@{ Groups = @('g1'); Users = @('u1', 'u2') })
                $first = Test-EntraEnvironment
                $script:LateAnswers.Enqueue('The service did not answer.')
                $waitArgs = @{ CheckName = 'Groups'; Delay = 10, 20; Call = { Test-EntraEnvironment } }

                $result = Wait-TestLateCheck -Verification $first @waitArgs

                $result.Failure.Exception.Message | Should-Be 'The service did not answer.'
                @($result.Verification.Checks[0].Missing) | Should-BeCollection @('g2')
                Should-Invoke Start-Sleep -Times 1 -Exactly
            }
        }
    }
}
