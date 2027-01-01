#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A refused object is kept until the step has done the rest of its work, and lost by nobody: not by the
    result, not by the caller, and not by a seed whose step ends before it writes either.
#>

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..3) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Add-TestStepError' -Tag 'Unit', 'Core' {
    Context 'Core Functionality' {
        It 'keeps the message and its record, and writes nothing' {
            InModuleScope TestEnvironment {
                $errors = [System.Collections.Generic.List[string]]::new()
                $errors.Add('the first')
                $records = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
                $cause = [System.InvalidOperationException]::new('HTTP 403')
                $errorArgs = @{
                    Message = 'Role refused'; ErrorId = 'RoleNotCreated'; TargetObject = 'Auditor'
                    InnerException = $cause
                }

                $output = @(Add-TestStepError -ErrorList $errors -RecordList $records @errorArgs *>&1)

                $output | Should-BeCollection -Count 0
                $errors | Should-BeCollection @('the first', 'Role refused')
                $records | Should-BeCollection -Count 1
                "$($records[0])" | Should-Be 'Role refused'
                $records[0].FullyQualifiedErrorId | Should-Be 'RoleNotCreated'
                $records[0].TargetObject | Should-Be 'Auditor'
                [object]::ReferenceEquals($records[0].Exception.InnerException, $cause) | Should-BeTrue
            }
        }

        It 'gives a seed what was kept before the step ended without a result' {
            InModuleScope TestEnvironment {
                $run = {
                    $errors = [System.Collections.Generic.List[string]]::new()
                    $records = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
                    $errorArgs = @{ Message = 'Role refused'; ErrorId = 'RoleNotCreated' }
                    Add-TestStepError -ErrorList $errors -RecordList $records @errorArgs
                    throw 'the service went away'
                }

                $quiet = @{ WarningAction = 'SilentlyContinue' }
                $call = Invoke-TestSeedStep -Name 'Roles' -Run $run -StepType 'LabStep' @quiet

                $call.Step.Success | Should-BeFalse
                $call.Step.Errors | Should-BeCollection @(
                    'Role refused', 'Step Roles failed: the service went away')
            }
        }
    }
}
