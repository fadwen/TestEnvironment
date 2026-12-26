#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A command that writes its result and then an error for what failed ends on that error under Stop,
    and an assignment from the call never happens. What has to hold is that the result is kept in
    every case, and that the error is handed back when it ended the call and passed on when it did not.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Calls'
        )
    }
}


Describe 'Invoke-TestResultCall' -Tag 'Unit', 'Private' {

    BeforeAll {
        InModuleScope TestEnvironment {
            # Written in the module, as the calls of its commands are: a block from this file would
            # run under the error preference of the test session and not under that of the call.
            $script:Calls = @{
                'a result and then an error' = { 'the result'; Write-Error -Message 'One object failed.' }
                'an error and no result' = { Write-Error -Message 'One object failed.' }
                'a result and then a throw' = { 'the result'; throw 'One object failed.' }
                'two results' = { 'the first'; 'the result' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'keeps what a call gives that writes <Case>, under <Preference>' -ForEach @(
            @{
                Case = 'a result and then an error'
                Preference = 'Stop'
                Result = 'the result'
                ErrorIn = 'Failure'
            }
            @{
                Case = 'a result and then an error'
                Preference = 'Continue'
                Result = 'the result'
                ErrorIn = 'stream'
            }
            @{ Case = 'an error and no result'; Preference = 'Stop'; Result = $null; ErrorIn = 'Failure' }
            @{ Case = 'an error and no result'; Preference = 'Continue'; Result = $null; ErrorIn = 'stream' }
            @{
                Case = 'a result and then a throw'
                Preference = 'Stop'
                Result = 'the result'
                ErrorIn = 'Failure'
            }
            @{
                Case = 'a result and then a throw'
                Preference = 'Continue'
                Result = 'the result'
                ErrorIn = 'Failure'
            }
            @{ Case = 'two results'; Preference = 'Stop'; Result = 'the result'; ErrorIn = 'nowhere' }
            @{ Case = 'two results'; Preference = 'Continue'; Result = 'the result'; ErrorIn = 'nowhere' }
        ) {
            $caseArgs = @{ Case = $Case; Preference = $Preference; Result = $Result; ErrorIn = $ErrorIn }
            InModuleScope TestEnvironment -Parameters $caseArgs {
                param($Case, $Preference, $Result, $ErrorIn)

                $output = @(Invoke-TestResultCall -Call $script:Calls[$Case] -ErrorAction $Preference 2>&1)

                $answer = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $answer | Should-BeCollection -Count 1
                $answer[0] | Should-HaveType 'TestResultCall'
                $answer[0].Result | Should-Be $Result
                $inStream = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $inStream | Should-BeCollection -Count ([int]($ErrorIn -eq 'stream'))
                if ($ErrorIn -eq 'Failure') {
                    $answer[0].Failure.Exception.Message | Should-Be 'One object failed.'
                } else {
                    $answer[0].Failure | Should-BeNull
                }
            }
        }
    }
}
