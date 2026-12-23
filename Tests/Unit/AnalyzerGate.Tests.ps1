#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Tests/Invoke-ScriptAnalysis.ps1 decides whether the analyzer step of the quality gate passes,
    and its decisions live in Tests/Helpers/AnalyzerGate.ps1. The analyzer is replaced by a
    script block here, so each case is one the gate must tell apart: a finding in the code, and
    the analyzer failing with an error of its own.
#>

BeforeAll {
    $helpers = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers'
    . (Join-Path -Path $helpers -ChildPath 'RepositoryFile.ps1')
    . (Join-Path -Path $helpers -ChildPath 'AnalyzerGate.ps1')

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


Describe 'Get-AnalyzerTarget' -Tag 'Unit', 'Gate' {

    BeforeEach {
        $script:root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        foreach ($relative in @(
                'Root.psm1', 'Root.psd1', 'Public/Get-Thing.ps1', 'Tests/Data/Seed.psd1', 'README.md',
                'en-US/about_Root.help.txt', 'out/Staged/Root.psm1', '.git/hooks/pre-commit.ps1',
                '.claude/worktrees/other/Public/Get-Thing.ps1', 'Nested/Clone/Public/Get-Thing.ps1'
            )) {
            $path = Join-Path -Path $script:root -ChildPath $relative
            $null = New-Item -Path (Split-Path -Path $path -Parent) -ItemType Directory -Force
            Set-Content -LiteralPath $path -Value '# placeholder' -Encoding ascii
        }
        # A worktree marks itself with a .git file, and a clone with a .git folder.
        $worktreeMarker = Join-Path -Path $script:root -ChildPath '.claude/worktrees/other/.git'
        Set-Content -LiteralPath $worktreeMarker -Value 'gitdir: x' -Encoding ascii
        $null = New-Item -Path (Join-Path -Path $script:root -ChildPath 'Nested/Clone/.git') -ItemType Directory
    }

    Context 'Core Functionality' {

        It 'lists the scripts, modules, data files and help topics of the repository and nothing else' {
            $full = (Convert-Path -LiteralPath $script:root).TrimEnd('\', '/')
            $relative = @(Get-AnalyzerTarget -Path $script:root |
                    ForEach-Object { $_.Substring($full.Length + 1).Replace('\', '/') } |
                    Sort-Object)

            $relative | Should-BeCollection -Count 5
            $relative[0] | Should-Be 'en-US/about_Root.help.txt'
            $relative[1] | Should-Be 'Public/Get-Thing.ps1'
            $relative[2] | Should-Be 'Root.psd1'
            $relative[3] | Should-Be 'Root.psm1'
            $relative[4] | Should-Be 'Tests/Data/Seed.psd1'
        }

        It 'emits full paths the analyzer can take from the pipeline' {
            $targets = @(Get-AnalyzerTarget -Path $script:root)

            $targets | Should-BeCollection -Count 5
            $targets | Should-All {
                [System.IO.Path]::IsPathRooted($_) -and (Test-Path -LiteralPath $_ -PathType Leaf)
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with an error for a folder that does not exist' {
            $missing = Join-Path -Path $TestDrive -ChildPath 'absent'

            { Get-AnalyzerTarget -Path $missing -ErrorAction Stop } |
                Should-Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException])
        }

        It 'ends with an error for a folder with nothing to analyze' {
            $empty = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $empty -ItemType Directory

            { Get-AnalyzerTarget -Path $empty -ErrorAction Stop } |
                Should-Throw -FullyQualifiedErrorId 'AnalyzerTargetNotFound,*'
        }
    }
}


Describe 'Invoke-RepositoryAnalysis' -Tag 'Unit', 'Gate' {

    BeforeAll {
        # Stands in for the analyzer, which the Windows PowerShell job does not install. It has
        # the two behaviours the hand-over depends on: -Path takes wildcard characters and is
        # silent when they match nothing, and -Recurse reads every copy below a folder.
        function Invoke-ScriptAnalyzer {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory, ValueFromPipeline)]
                [string]$Path,

                [string[]]$Severity,

                [string]$Settings,

                [switch]$Recurse
            )
            process {
                $script:analyzerCalls++
                if ($Settings) {
                    $script:layoutCalls++
                }
                # Resolve-Path and not Get-ChildItem -Path, which finds nothing for an escaped
                # bracket on Windows PowerShell 5.1, where the analyzer itself does.
                $items = @(Resolve-Path -Path $Path -ErrorAction SilentlyContinue |
                        ForEach-Object { Get-ChildItem -LiteralPath $_.ProviderPath -File -Recurse:$Recurse })
                foreach ($item in $items) {
                    $content = Get-Content -LiteralPath $item.FullName -Raw
                    if ($content -like '*planted finding*') {
                        [PSCustomObject]@{
                            RuleName = 'Planted'
                            ScriptPath = $item.FullName
                            Severity = $Severity
                        }
                    }
                    # Only the layout settings report a layout finding, as only they enable the rules.
                    if ($Settings -and $content -like '*planted layout*') {
                        [PSCustomObject]@{
                            RuleName = 'PlantedLayout'
                            ScriptPath = $item.FullName
                            Severity = $Severity
                            Settings = $Settings
                        }
                    }
                }
            }
        }

        $script:plant = {
            param([string]$Relative, [string]$Text = '# planted finding')
            $path = Join-Path -Path $script:root -ChildPath $Relative
            $null = New-Item -Path (Split-Path -Path $path -Parent) -ItemType Directory -Force
            Set-Content -LiteralPath $path -Value $Text -Encoding ascii
        }
    }

    BeforeEach {
        $script:analyzerCalls = 0
        $script:layoutCalls = 0
        $script:root = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        & $script:plant 'Public/Get-Thing.ps1' '# clean'
    }

    Context 'Core Functionality' {

        It 'stays clean when only a checkout nested in the folder has a finding' {
            & $script:plant '.claude/worktrees/other/Public/Get-Thing.ps1'
            & $script:plant '.claude/worktrees/other/.git' 'gitdir: elsewhere'

            $run = Invoke-RepositoryAnalysis -Path $script:root

            $run.Completed | Should-BeTrue
            @($run.Findings) | Should-BeCollection -Count 0
            $script:analyzerCalls | Should-Be 1
        }

        It 'reports a finding in <Relative>' -ForEach @(
            @{ Relative = 'Public/Get-Other.ps1' }
            @{ Relative = 'sub/a[1]/Get-Other.ps1' }
            @{ Relative = 'en-US/about_Root.help.txt' }
        ) {
            & $script:plant $Relative

            $run = Invoke-RepositoryAnalysis -Path $script:root

            @($run.Findings) | Should-BeCollection -Count 1
            $reported = @($run.Findings)[0].ScriptPath.Replace('\', '/')
            $reported.EndsWith("/$Relative") | Should-BeTrue
            @($run.Findings)[0].Severity | Should-ContainCollection 'ParseError'
        }

        It 'holds the module code to the layout rules of the settings file' {
            & $script:plant 'Public/Get-Other.ps1' '# planted layout'
            & $script:plant 'LayoutRules.psd1' '@{}'
            $layoutPath = Join-Path -Path $script:root -ChildPath 'LayoutRules.psd1'

            $run = Invoke-RepositoryAnalysis -Path $script:root -LayoutSettings $layoutPath

            @($run.Findings) | Should-BeCollection -Count 1
            @($run.Findings)[0].RuleName | Should-Be 'PlantedLayout'
            @($run.Findings)[0].Settings | Should-Be $layoutPath
            @($run.Findings)[0].Severity | Should-ContainCollection 'ParseError'
        }

        It 'leaves the test suites out of the layout pass' {
            & $script:plant 'Tests/Unit/Get-Thing.Tests.ps1' '# planted layout'
            & $script:plant 'Public/Get-Other.ps1' '# clean'
            & $script:plant 'LayoutRules.psd1' '@{}'
            $layoutPath = Join-Path -Path $script:root -ChildPath 'LayoutRules.psd1'

            $run = Invoke-RepositoryAnalysis -Path $script:root -LayoutSettings $layoutPath

            @($run.Findings) | Should-BeCollection -Count 0
            $script:layoutCalls | Should-Be 3
        }

        It 'leaves the test suites out when the folder is given as a relative path' {
            # The root was once resolved against the process directory, which Set-Location does
            # not move, so a relative path missed the Tests folder and held the suites to layout.
            & $script:plant 'Tests/Unit/Get-Thing.Tests.ps1' '# planted layout'
            & $script:plant 'Public/Get-Other.ps1' '# clean'
            & $script:plant 'LayoutRules.psd1' '@{}'

            Push-Location -LiteralPath $script:root
            try {
                $run = Invoke-RepositoryAnalysis -Path '.' -LayoutSettings './LayoutRules.psd1'
            } finally {
                Pop-Location
            }

            @($run.Findings) | Should-BeCollection -Count 0
            $script:layoutCalls | Should-Be 3
        }

        It 'runs no layout pass without -LayoutSettings' {
            & $script:plant 'Public/Get-Other.ps1' '# planted layout'

            $run = Invoke-RepositoryAnalysis -Path $script:root

            @($run.Findings) | Should-BeCollection -Count 0
            $script:layoutCalls | Should-Be 0
        }

        It 'does not run the analyzer, or try again, when there is nothing to analyze' {
            $empty = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $empty -ItemType Directory

            { Invoke-RepositoryAnalysis -Path $empty } |
                Should-Throw -FullyQualifiedErrorId 'AnalyzerTargetNotFound,*'
            $script:analyzerCalls | Should-Be 0
        }

        It 'ends before the analyzer when the layout settings file does not exist' {
            $missing = Join-Path -Path $script:root -ChildPath 'absent.psd1'

            { Invoke-RepositoryAnalysis -Path $script:root -LayoutSettings $missing } |
                Should-Throw -FullyQualifiedErrorId 'PathNotFound,*'
            $script:analyzerCalls | Should-Be 0
        }

        It 'refuses a layout settings path of only white space before the analyzer' {
            & $script:plant 'Public/Get-Other.ps1' '# planted layout'

            { Invoke-RepositoryAnalysis -Path $script:root -LayoutSettings '  ' } |
                Should-Throw -FullyQualifiedErrorId 'LayoutSettingsEmpty,*'
            $script:analyzerCalls | Should-Be 0
        }

        It 'gives Invoke-ScriptAnalysis.ps1 the layout settings beside it' {
            $testsRoot = Split-Path -Path $PSScriptRoot -Parent
            $scriptPath = Join-Path -Path $testsRoot -ChildPath 'Invoke-ScriptAnalysis.ps1'
            $scriptText = [System.IO.File]::ReadAllText($scriptPath)
            $call = [regex]::Escape(
                "LayoutSettings = Join-Path -Path `$PSScriptRoot -ChildPath 'LayoutRules.psd1'")

            $scriptText | Should-MatchString $call
            Test-Path -LiteralPath (Join-Path -Path $testsRoot -ChildPath 'LayoutRules.psd1') | Should-BeTrue
        }

        It 'is the only way Invoke-ScriptAnalysis.ps1 reaches the analyzer' {
            $testsRoot = Split-Path -Path $PSScriptRoot -Parent
            $scriptPath = Join-Path -Path $testsRoot -ChildPath 'Invoke-ScriptAnalysis.ps1'
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
            $names = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) |
                    ForEach-Object { $_.GetCommandName() })

            $names | Should-ContainCollection 'Invoke-RepositoryAnalysis'
            $names | Should-NotContainCollection 'Invoke-ScriptAnalyzer'
        }
    }
}
