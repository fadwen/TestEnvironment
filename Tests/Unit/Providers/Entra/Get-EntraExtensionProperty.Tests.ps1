#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    For some seconds after extension properties are created, two requests can be answered by two
    copies of the directory that hold different ones, and what only one of them held is then gone. A
    caller that has to know what exists waits until several listings in a row agree. These tests give
    the function the answers of such a directory, one after another.
#>

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'TestAnswers', 'TestReads'
    }
}


Describe 'Get-EntraExtensionProperty' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestReads = 0
            # The names each listing gives, in order. The last one is repeated, and 'fail' is an error.
            $script:TestAnswers = @(, @('a', 'b'))
            Mock Start-Sleep { }
            Mock Write-Verbose { }
            Mock Invoke-EntraRequest {
                $answer = @($script:TestAnswers[[Math]::Min($script:TestReads, $script:TestAnswers.Count - 1)])
                $script:TestReads++
                if ($answer -contains 'fail') { throw 'HTTP 503' }
                foreach ($name in $answer) { [PSCustomObject]@{ id = "id-$name"; name = $name } }
            }
        }
    }

    Context 'Core Functionality' {
        It 'lists the properties of the application once' {
            InModuleScope TestEnvironment {
                $result = @(Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 })

                $result.name | Should-BeCollection @('a', 'b')
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ExclusiveFilter {
                    $Method -eq 'GET' -and $Path -eq '/applications/app-1/extensionProperties' -and $Paginate
                }
                Should-NotInvoke Start-Sleep
            }
        }

        It 'reads on until four listings in a row agree, whatever order they come in' {
            InModuleScope TestEnvironment {
                $script:TestAnswers = @(
                    @('a', 'b', 'c'), @('b', 'd'), @('a', 'b')
                    @('b', 'd'), @('d', 'b'), @('b', 'd'), @('d', 'b')
                )

                $result = @(Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 } -Settled)

                @($result.name | Sort-Object) | Should-BeCollection @('b', 'd')
                $script:TestReads | Should-Be 7
                Should-Invoke Start-Sleep -Times 6 -Exactly -ExclusiveFilter { $Seconds -eq 3 }
            }
        }

        It 'agrees on an application that holds none' {
            InModuleScope TestEnvironment {
                $script:TestAnswers = @(, @())

                @(Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 } -Settled) |
                    Should-BeCollection -Count 0
                $script:TestReads | Should-Be 4
            }
        }

        It 'gives the last listing when they never agree' {
            InModuleScope TestEnvironment {
                $script:TestAnswers = @(foreach ($read in 1..25) { , @("n$read") })

                $result = @(Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 } -Settled)

                $result.name | Should-BeCollection @('n20')
            }
        }
    }

    Context 'Error Handling' {
        It 'counts anew after a listing that failed' {
            InModuleScope TestEnvironment {
                $script:TestAnswers = @(@('a'), @('a'), @('a'), @('fail'), @('a'))

                $result = @(Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 } -Settled)

                $result.name | Should-BeCollection @('a')
                $script:TestReads | Should-Be 8
            }
        }

        It 'ends with the error when no listing could be read' {
            InModuleScope TestEnvironment {
                $script:TestAnswers = @(, @('fail'))

                { Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 } } |
                    Should-Throw -ExceptionMessage 'HTTP 503'
                $script:TestReads | Should-Be 1
            }
        }

        It 'passes on the status of the answer, which tells its caller a deleted application from a refusal' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    $failure = [System.Exception]::new('HTTP 404')
                    $failure.Data['EntraStatusCode'] = 404
                    throw $failure
                }
                $caught = $null
                try {
                    Get-EntraExtensionProperty -ApplicationId 'app-1' -Connection @{ Id = 1 } -ErrorAction Stop
                } catch {
                    $caught = $_
                }

                Test-EntraNotFoundError -ErrorRecord $caught | Should-BeTrue
            }
        }
    }
}
