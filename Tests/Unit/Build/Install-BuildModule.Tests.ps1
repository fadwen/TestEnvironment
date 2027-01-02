#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The script that the workflows install their modules with. The install itself is mocked, so nothing
    here reaches the Gallery and nothing waits.
#>

BeforeAll {
    $repositoryRoot = $PSScriptRoot
    foreach ($level in 1..3) { $repositoryRoot = Split-Path -Path $repositoryRoot -Parent }
    $script:ScriptPath = Join-Path -Path $repositoryRoot -ChildPath 'Build/Install-BuildModule.ps1'
    # The script loads the function itself. The mock needs the command to be there before that.
    . (Join-Path -Path $repositoryRoot -ChildPath 'Core/Install-TestRequiredModule.ps1')
}

Describe 'Install-BuildModule' -Tag 'Unit', 'Build' {

    BeforeEach {
        # One table, because $script: in a mock that the script calls is the scope of that script.
        $state = @{ Attempt = 0; FailedAttempt = 0; Pause = [System.Collections.Generic.List[int]]::new() }
        Mock Start-Sleep { $state.Pause.Add($Seconds) }
        Mock Get-Module { [PSCustomObject]@{ Name = 'Example.Module' } }
        Mock Install-TestRequiredModule {
            $state.Attempt++
            if ($state.Attempt -le $state.FailedAttempt) { throw 'The Gallery answered 502 (Bad Gateway).' }
        }
    }

    Context 'Core Functionality' {

        It 'installs the exact version once when nothing fails' {
            $output = @(& $script:ScriptPath -Name 'Example.Module' -Version '1.0.4' 6>&1)

            "$output" | Should-Be 'Installed Example.Module 1.0.4.'
            Should-Invoke Install-TestRequiredModule -Times 1 -Exactly -ParameterFilter {
                $Name -eq 'Example.Module' -and $RequiredVersion -eq '1.0.4' -and $SkipPublisherCheck
            }
            Should-Invoke Get-Module -Times 1 -Exactly -ParameterFilter {
                $ListAvailable -and "$($FullyQualifiedName.RequiredVersion)" -eq '1.0.4'
            }
            $state.Pause | Should-BeCollection @()
        }

        It 'tries again after a failure, and waits twice as long each time' {
            $state.FailedAttempt = 3

            $output = @(& $script:ScriptPath -Name 'Example.Module' -Version '1.0.4' 3>&1 6>&1)

            $state.Attempt | Should-Be 4
            $state.Pause | Should-BeCollection @(10, 20, 40)
            $warned = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
            $warned | Should-BeCollection -Count 3
            "$($warned[0])" | Should-Be ('Attempt 1 of 4 to install Example.Module 1.0.4 failed: The Gallery ' +
                'answered 502 (Bad Gateway). The next one is in 10 seconds.')
        }
    }

    Context 'Error Handling' {

        It 'ends with the error of the last attempt, and does not wait after it' {
            $state.FailedAttempt = 99

            {
                & $script:ScriptPath -Name 'Example.Module' -Version '1.0.4' -MaximumAttempt 2 -PauseSeconds 5 3>$null
            } | Should-Throw -ExceptionMessage 'The Gallery answered 502 (Bad Gateway).'

            $state.Attempt | Should-Be 2
            $state.Pause | Should-BeCollection @(5)
        }

        It 'takes a module that is not there afterwards for a failure' {
            Mock Get-Module { }

            {
                & $script:ScriptPath -Name 'Example.Module' -Version '1.0.4' -MaximumAttempt 2 3>$null
            } | Should-Throw -ExceptionMessage 'Example.Module 1.0.4 is not there after the install.'

            $state.Attempt | Should-Be 2
        }
    }
}
