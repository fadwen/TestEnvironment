#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    A batch job's result cannot be stood in for inside New-ADTestUser and New-ADTestDevice, so
    what a finished job adds to a step's errors is decided in Get-ADTestBatchError and tested
    here: a job that did not complete, one that completed and returned nothing, and the errors
    a batch reported, in the hashtable shape Receive-Job gives back and as an object. The six
    places that receive a job are held to calling it.
#>

BeforeAll {
    # Tests\Unit\Providers\AD is four levels below the module root.
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:ModuleRoot = $moduleRoot
}

Describe 'Get-ADTestBatchError' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {
        It 'reports a job that ended in state <State> by its kind, name and state' -ForEach @(
            @{ State = 'Failed' }
            @{ State = 'Stopped' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ State = $State } {
                param($State)
                $result = @{ Created = 3; Errors = @('ignored') }

                $messages = @(Get-ADTestBatchError -Kind User -JobName 'UserBatch_2' -State $State -Result $result)

                $messages | Should-BeCollection -Count 1
                $messages[0] | Should-Be "User batch UserBatch_2 ended in state $State"
            }
        }

        It 'reports a job that completed and returned nothing, rather than counting it clean' {
            InModuleScope TestEnvironment {
                $call = @{ Kind = 'Device'; JobName = 'DeviceBatch_1'; State = 'Completed'; Result = $null }
                $messages = @(Get-ADTestBatchError @call)

                $messages | Should-BeCollection -Count 1
                $messages[0] | Should-Be 'Device batch DeviceBatch_1 completed but returned no result'
            }
        }

        It 'emits <Expected> message(s) for a result whose Errors holds <Description>' -ForEach @(
            @{ Description = 'nothing'; Errors = @(); Expected = 0 }
            @{ Description = 'one error'; Errors = @('Failed to create ZZ-TEST-jdoe: denied'); Expected = 1 }
            @{ Description = 'two errors'; Errors = @('first', 'second'); Expected = 2 }
            @{
                Description = 'a null and an empty entry beside one error'
                Errors = @($null, '', 'real')
                Expected = 1
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Errors = $Errors; Expected = $Expected } {
                param($Errors, $Expected)
                # The hashtable a batch job returns, and the same values as an object.
                $shapes = @(
                    @{ Created = 1; Skipped = 0; Errors = $Errors }
                    [PSCustomObject]@{ Created = 1; Skipped = 0; Errors = $Errors }
                )
                foreach ($result in $shapes) {
                    $call = @{
                        Kind = 'Manager'; JobName = 'ManagerBatch_1'; State = 'Completed'; Result = $result
                    }
                    $messages = @(Get-ADTestBatchError @call)

                    $messages | Should-BeCollection -Count $Expected
                    $expectedText = @($Errors | Where-Object { -not [string]::IsNullOrEmpty($_) }) -join '|'
                    ($messages -join '|') | Should-Be $expectedText
                }
            }
        }

        It 'emits nothing for a completed result that carries no Errors at all' {
            InModuleScope TestEnvironment {
                $call = @{ Kind = 'User'; JobName = 'UserBatch_1'; State = 'Completed'; Result = @{ Created = 1 } }
                @(Get-ADTestBatchError @call) |
                    Should-BeCollection -Count 0
            }
        }

        It 'reads the errors of a real job as Receive-Job returns them' {
            InModuleScope TestEnvironment {
                $job = Start-Job -ScriptBlock { @{ Created = 1; Skipped = 0; Errors = @('from the job') } }
                try {
                    $null = Wait-Job -Job $job -Timeout 60
                    $result = Receive-Job -Job $job
                    $state = [string]$job.State
                } finally {
                    Remove-Job -Job $job -Force
                }

                $messages = @(Get-ADTestBatchError -Kind User -JobName 'UserBatch_1' -State $state -Result $result)

                $messages | Should-BeCollection -Count 1
                $messages[0] | Should-Be 'from the job'
            }
        }

        Context 'Callers' {
            It 'is how <Name> reads all <Expected> places that receive a batch job' -ForEach @(
                @{ Name = 'New-ADTestUser'; Expected = 4 }
                @{ Name = 'New-ADTestDevice'; Expected = 2 }
            ) {
                $path = Join-Path -Path $script:ModuleRoot -ChildPath "Providers\AD\Public\$Name.ps1"
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
                $commandNames = @(foreach ($command in $ast.FindAll({
                                param($node)
                                $node -is [System.Management.Automation.Language.CommandAst]
                            }, $true)) {
                        $command.GetCommandName()
                    })
                $helperCalls = @($commandNames | Where-Object { $_ -eq 'Get-ADTestBatchError' })
                $receives = @($commandNames | Where-Object { $_ -eq 'Receive-Job' })

                $receives | Should-BeCollection -Count $Expected
                $helperCalls | Should-BeCollection -Count $Expected
                ([System.IO.File]::ReadAllText($path)) | Should-NotMatchString '\$result\.Errors'
            }
        }
    }
}
