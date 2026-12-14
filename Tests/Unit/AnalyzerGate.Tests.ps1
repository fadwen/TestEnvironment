#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Tests/Invoke-ScriptAnalysis.ps1 decides whether the analyzer step of the quality gate passes,
    and its decisions live in Tests/Helpers/AnalyzerGate.ps1. The analyzer is replaced by a
    script block here, so each case is one the gate must tell apart: a finding in the code, and
    the analyzer failing with an error of its own.
#>

BeforeAll {
    . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/AnalyzerGate.ps1')

    $script:dynamicModuleError = 'You cannot have more than one dynamic module in each dynamic assembly ' +
        'in this version of the runtime.'
}

Describe 'Invoke-AnalyzerWithRetry' -Tag 'Unit', 'Gate' {

    BeforeEach {
        $script:calls = 0
    }

    Context 'Core Functionality' {

        It 'runs the analyzer once when it returns no finding' {
            $run = Invoke-AnalyzerWithRetry -Analyze { $script:calls++ }

            $run | Should-HaveType 'TestEnvironment.Tests.AnalyzerRun'
            $script:calls | Should-Be 1
            $run.Attempts | Should-Be 1
            $run.Completed | Should-BeTrue
            @($run.Findings).Count | Should-Be 0
            @($run.AnalyzerErrors).Count | Should-Be 0
        }

        It 'does not run again for findings' {
            $run = Invoke-AnalyzerWithRetry -Analyze {
                $script:calls++
                [PSCustomObject]@{ RuleName = 'PSAvoidUsingWriteHost' }
                [PSCustomObject]@{ RuleName = 'PSUseShouldProcessForStateChangingFunctions' }
            }

            $script:calls | Should-Be 1
            $run.Completed | Should-BeTrue
            $run.Findings | Should-BeCollection -Count 2
            $run.Findings[0].RuleName | Should-Be 'PSAvoidUsingWriteHost'
        }

        It 'keeps one finding as a collection of one' {
            $run = Invoke-AnalyzerWithRetry -Analyze { [PSCustomObject]@{ RuleName = 'PSAvoidUsingWriteHost' } }

            $run.Findings | Should-BeCollection -Count 1
        }
    }

    Context 'Error Handling' {

        It 'runs again when the analyzer throws, and takes the run that returns' {
            $run = Invoke-AnalyzerWithRetry -Analyze {
                $script:calls++
                if ($script:calls -eq 1) { throw $script:dynamicModuleError }
            }

            $script:calls | Should-Be 2
            $run.Attempts | Should-Be 2
            $run.Completed | Should-BeTrue
            $run.AnalyzerErrors | Should-BeCollection -Count 1
            $run.AnalyzerErrors[0] | Should-Be $script:dynamicModuleError
        }

        It 'reports the findings of the run that returned after one that threw' {
            $run = Invoke-AnalyzerWithRetry -Analyze {
                $script:calls++
                if ($script:calls -eq 1) { throw $script:dynamicModuleError }
                [PSCustomObject]@{ RuleName = 'PSAvoidUsingWriteHost' }
            }

            $run.Completed | Should-BeTrue
            $run.Findings | Should-BeCollection -Count 1
            $run.AnalyzerErrors | Should-BeCollection -Count 1
        }

        It 'treats a non-terminating error raised with -ErrorAction Stop as the analyzer failing' {
            $run = Invoke-AnalyzerWithRetry -MaximumAttempts 2 -Analyze {
                $script:calls++
                Write-Error -Message 'analyzer error' -ErrorAction Stop
            }

            $script:calls | Should-Be 2
            $run.Completed | Should-BeFalse
        }

        It 'gives up after <Maximum> attempt(s) when the analyzer throws every time' -ForEach @(
            @{ Maximum = 1 }
            @{ Maximum = 3 }
        ) {
            $run = Invoke-AnalyzerWithRetry -MaximumAttempts $Maximum -Analyze {
                $script:calls++
                throw "attempt $($script:calls)"
            }

            $script:calls | Should-Be $Maximum
            $run.Attempts | Should-Be $Maximum
            $run.Completed | Should-BeFalse
            @($run.Findings).Count | Should-Be 0
            $run.AnalyzerErrors | Should-BeCollection -Count $Maximum
            $run.AnalyzerErrors[-1] | Should-Be "attempt $Maximum"
        }

        It 'runs three times at most by default' {
            $run = Invoke-AnalyzerWithRetry -Analyze {
                $script:calls++
                throw 'always'
            }

            $script:calls | Should-Be 3
            $run.Completed | Should-BeFalse
        }
    }
}

Describe 'Get-AnalyzerRunVerdict' -Tag 'Unit', 'Gate' {

    BeforeAll {
        # The members of an analyzer run the verdict reads.
        function Get-FakeAnalyzerRun {
            param(
                [object[]]$Findings = @(),
                [int]$Attempts = 1,
                [string[]]$AnalyzerErrors = @(),
                [bool]$Completed = $true
            )
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.AnalyzerRun'
                Findings = $Findings
                Attempts = $Attempts
                AnalyzerErrors = $AnalyzerErrors
                Completed = $Completed
            }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses an object that is not an analyzer run' {
            { Get-AnalyzerRunVerdict -Run ([PSCustomObject]@{ Findings = @() }) } |
                Should-Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        }
    }

    Context 'Core Functionality' {

        It 'passes a run with no finding and no analyzer error' {
            $verdict = Get-AnalyzerRunVerdict -Run (Get-FakeAnalyzerRun)

            $verdict | Should-HaveType 'TestEnvironment.Tests.AnalyzerVerdict'
            $verdict.Failure | Should-BeNull
            $verdict.Warning | Should-BeNull
        }

        It 'fails a run with findings and counts them' {
            $findings = @(
                [PSCustomObject]@{ RuleName = 'A' }
                [PSCustomObject]@{ RuleName = 'B' }
            )

            $verdict = Get-AnalyzerRunVerdict -Run (Get-FakeAnalyzerRun -Findings $findings)

            $verdict.Failure | Should-Be 'PSScriptAnalyzer reported 2 finding(s).'
            $verdict.Warning | Should-BeNull
        }

        It 'fails a run in which the analyzer never completed, and says it is not a finding' {
            $fakeRun = Get-FakeAnalyzerRun -Attempts 3 -Completed $false -AnalyzerErrors 'first', 'second', 'third'

            $verdict = Get-AnalyzerRunVerdict -Run $fakeRun

            $verdict.Failure | Should-BeLikeString 'PSScriptAnalyzer itself failed on each of 3 attempt(s)*'
            $verdict.Failure | Should-BeLikeString '*not a finding in the code*'
            $verdict.Failure | Should-BeLikeString '*The last error: third'
            $verdict.Failure | Should-NotBeLikeString '*reported * finding(s).'
        }

        It 'passes with a warning when the analyzer failed and then completed clean' {
            $fakeRun = Get-FakeAnalyzerRun -Attempts 2 -AnalyzerErrors $script:dynamicModuleError

            $verdict = Get-AnalyzerRunVerdict -Run $fakeRun

            $verdict.Failure | Should-BeNull
            $verdict.Warning | Should-BeLikeString 'PSScriptAnalyzer itself failed on 1 attempt(s) before it completed on attempt 2.*'
            $verdict.Warning | Should-BeLikeString "*$($script:dynamicModuleError)"
        }

        It 'fails on the findings and still warns when the analyzer failed first' {
            $fakeRun = Get-FakeAnalyzerRun -Attempts 2 -AnalyzerErrors 'boom' -Findings @(
                [PSCustomObject]@{ RuleName = 'A' })

            $verdict = Get-AnalyzerRunVerdict -Run $fakeRun

            $verdict.Failure | Should-Be 'PSScriptAnalyzer reported 1 finding(s).'
            $verdict.Warning | Should-BeLikeString '*The first error: boom'
        }
    }
}

Describe 'ConvertTo-WorkflowWarning' -Tag 'Unit', 'Gate' {

    Context 'Core Functionality' {

        It 'writes the message as a warning command with its title' {
            ConvertTo-WorkflowWarning -Title 'Analyzer retried' -Message 'Failed once, then passed.' |
                Should-Be '::warning title=Analyzer retried::Failed once, then passed.'
        }

        It 'keeps a message of several lines on one line' {
            $command = ConvertTo-WorkflowWarning -Title 'Analyzer retried' -Message "first`r`nsecond`nthird"

            $command | Should-Be '::warning title=Analyzer retried::first%0D%0Asecond%0Athird'
            $command.IndexOfAny([char[]]"`r`n") | Should-Be -1
        }

        It 'escapes a percent sign before the characters it escapes with one' {
            ConvertTo-WorkflowWarning -Title 'T' -Message "100%`n%0A" | Should-Be '::warning title=T::100%25%0A%250A'
        }

        It 'escapes the colon and the comma that would end the title' {
            ConvertTo-WorkflowWarning -Title 'a: b, c' -Message 'x: y, z' |
                Should-Be '::warning title=a%3A b%2C c::x: y, z'
        }
    }
}
