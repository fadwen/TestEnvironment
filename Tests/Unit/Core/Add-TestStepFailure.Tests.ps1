#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    One failure of a seed step reaches the result and the person who runs the step. Most of the steps of
    OneLogin and PingOne once put a refused write into the result alone, which leaves a step only with
    -PassThru, so the command looked complete without it.
#>

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..3) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Add-TestStepFailure' -Tag 'Unit', 'Core' {
    Context 'Core Functionality' {
        It 'keeps the message after those that are there, and writes it as one warning' {
            InModuleScope TestEnvironment {
                $list = [System.Collections.Generic.List[string]]::new()
                $list.Add('the first')

                $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                $output = @(Add-TestStepFailure -Message 'the second' -ErrorList $list @quiet)

                $output | Should-BeCollection -Count 0
                $list | Should-BeCollection @('the first', 'the second')
                @($warned | ForEach-Object { "$_" }) | Should-BeCollection @('the second')
            }
        }

        It 'follows the -WarningAction and the -WarningVariable of the step that calls it' {
            InModuleScope TestEnvironment {
                function Invoke-StandInStep {
                    [CmdletBinding()]
                    param()
                    $list = [System.Collections.Generic.List[string]]::new()
                    Add-TestStepFailure -Message 'refused' -ErrorList $list
                }

                $shown = @(Invoke-StandInStep -WarningAction SilentlyContinue -WarningVariable warned 3>&1)

                $shown | Should-BeCollection -Count 0
                @($warned | ForEach-Object { "$_" }) | Should-BeCollection @('refused')
            }
        }

        It 'leaves a failure to the seed that runs the step, which reports it once' {
            InModuleScope TestEnvironment {
                $run = {
                    $list = [System.Collections.Generic.List[string]]::new()
                    Add-TestStepFailure -Message 'refused' -ErrorList $list
                    [PSCustomObject]@{ Errors = $list.ToArray() }
                }

                $output = @(Invoke-TestSeedStep -Name 'Users' -Run $run -StepType 'LabStep' 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Step.Errors | Should-BeCollection @('refused')
                $output[0].ErrorRecord | Should-BeCollection -Count 1
            }
        }
    }
}
