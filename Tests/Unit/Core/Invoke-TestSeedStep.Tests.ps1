#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    One step of a seed, run so that its failure neither ends the seed nor goes unsaid. A step fails by
    ending on an error or by returning Errors, and both have to reach the entry and the error records.
#>

BeforeAll {
    $coreTests = $PSScriptRoot
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $coreTests -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Invoke-TestSeedStep' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'returns the entry of a step that worked, and no error record' {
            InModuleScope TestEnvironment {
                $run = { [PSCustomObject]@{ Created = @('a'); Errors = @() } }

                $call = Invoke-TestSeedStep -Name 'Users' -Run $run -StepType 'LabStep'

                $call.Step | Should-HaveType 'LabStep'
                $call.Step.Name | Should-Be 'Users'
                $call.Step.Attempted | Should-BeTrue
                $call.Step.Success | Should-BeTrue
                $call.Step.Result.Created | Should-Be 'a'
                @($call.Step.Errors) | Should-BeCollection -Count 0
                Should-HaveType -Actual $call.ErrorRecord -Expected (
                    [System.Management.Automation.ErrorRecord[]])
                $call.ErrorRecord.Count | Should-Be 0
            }
        }

        It 'takes a step that wrote nothing, or a result with no Errors, as one that worked' {
            InModuleScope TestEnvironment {
                (Invoke-TestSeedStep -Name 'A' -Run { } -StepType 'LabStep').Step.Success | Should-BeTrue
                (Invoke-TestSeedStep -Name 'B' -Run { [PSCustomObject]@{ Created = 1 } } -StepType 'LabStep').
                Step.Success | Should-BeTrue
            }
        }
    }

    Context 'Error Handling' {

        It 'gives one record for each entry in Errors, and writes none of them, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $run = { [PSCustomObject]@{ Created = @('a'); Errors = @('b was refused', 'c was refused') } }
                $stepArgs = @{ Name = 'Users'; Run = $run; StepType = 'LabStep'; ErrorAction = $Preference }

                $call = Invoke-TestSeedStep @stepArgs -ErrorVariable written

                @($written) | Should-BeCollection -Count 0
                $call.Step.Success | Should-BeFalse
                $call.Step.Result.Created | Should-Be 'a'
                $call.Step.Errors -join ',' | Should-Be 'b was refused,c was refused'
                $call.ErrorRecord.Count | Should-Be 2
                $call.ErrorRecord[1].Exception.Message | Should-Be 'Step Users: c was refused'
                $call.ErrorRecord[1].FullyQualifiedErrorId | Should-Be 'LabStepFailed'
                $call.ErrorRecord[1].TargetObject | Should-Be 'Users'
            }
        }

        It 'keeps the result and the cause of a step that ended on an error after it' {
            InModuleScope TestEnvironment {
                $run = {
                    [PSCustomObject]@{ Created = @('a'); Errors = @() }
                    throw [System.IO.IOException]::new('connection lost')
                }
                $stepArgs = @{ Name = 'Groups'; Run = $run; StepType = 'LabStep' }

                $call = Invoke-TestSeedStep @stepArgs -WarningVariable warned -WarningAction SilentlyContinue

                $call.Step.Success | Should-BeFalse
                $call.Step.Result.Created | Should-Be 'a'
                $call.Step.Errors -join ',' | Should-Be 'Step Groups failed: connection lost'
                $call.ErrorRecord.Count | Should-Be 1
                $call.ErrorRecord[0].Exception.InnerException | Should-HaveType ([System.IO.IOException])
                "$warned" | Should-Be 'Step Groups failed: connection lost'
            }
        }

        It 'names a failure once when the step ends on an error that its result names' {
            InModuleScope TestEnvironment {
                $run = {
                    [PSCustomObject]@{ Errors = @('a was refused', 'b was refused') }
                    throw 'a was refused'
                }
                $stepArgs = @{ Name = 'Users'; Run = $run; StepType = 'LabStep' }

                $call = Invoke-TestSeedStep @stepArgs -WarningVariable warned -WarningAction SilentlyContinue

                $call.Step.Success | Should-BeFalse
                $call.Step.Errors | Should-BeCollection @('a was refused', 'b was refused')
                $call.ErrorRecord | Should-BeCollection -Count 2
                "$warned" | Should-Be 'Step Users failed: a was refused'
            }
        }

        It 'keeps what a step kept before it ended without a result, and lets go of it afterwards' {
            InModuleScope TestEnvironment {
                $run = {
                    $list = [System.Collections.Generic.List[string]]::new()
                    Add-TestStepFailure -Message 'a was refused' -ErrorList $list
                    Add-TestStepFailure -Message 'b was refused' -ErrorList $list
                    throw [System.IO.IOException]::new('connection lost')
                }
                $stepArgs = @{ Name = 'Groups'; StepType = 'LabStep'; WarningAction = 'SilentlyContinue' }

                $call = Invoke-TestSeedStep -Run $run @stepArgs
                $next = Invoke-TestSeedStep -Run { } @stepArgs

                $expected = 'a was refused', 'b was refused', 'Step Groups failed: connection lost'
                $call.Step.Errors | Should-BeCollection $expected
                @($call.ErrorRecord | ForEach-Object { $_.Exception.Message }) | Should-BeCollection @(
                    'Step Groups: a was refused', 'Step Groups: b was refused', $expected[2])
                $next.Step.Errors | Should-BeCollection -Count 0
                $null -eq $script:TestSeedStepFailure | Should-BeTrue
            }
        }

        It 'names a failure once for each time the step kept it, and one that its result left out' {
            InModuleScope TestEnvironment {
                $run = {
                    $list = [System.Collections.Generic.List[string]]::new()
                    foreach ($message in 'same', 'same', 'left out') {
                        Add-TestStepFailure -Message $message -ErrorList $list
                    }
                    [PSCustomObject]@{ Errors = @('same', 'same', 'not kept') }
                }

                $stepArgs = @{ Name = 'Groups'; StepType = 'LabStep'; WarningAction = 'SilentlyContinue' }
                $call = Invoke-TestSeedStep -Run $run @stepArgs

                $call.Step.Errors | Should-BeCollection @('same', 'same', 'not kept', 'left out')
            }
        }
    }
}
