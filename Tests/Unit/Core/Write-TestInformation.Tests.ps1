#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Every line the module prints for a person goes through Write-TestInformation. What is pinned is
    the one decision it makes: a line is shown unless a command of the module up the call stack was
    given -InformationAction, the nearest one decides, and its value reaches Write-Information as
    it was given, because Windows PowerShell 5.1 refuses Ignore as a preference value. A
    preference set outside the module is not read, because module functions cannot see it.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    # Two commands of the module's own, so a call stack can hold a module command given
    # -InformationAction above another one. Defined in the module's scope, removed in AfterAll.
    & (Get-Module -Name TestEnvironment) {
        function script:Invoke-ZzInformationInner {
            [CmdletBinding()]
            param()
            Write-TestInformation 'inner'
        }

        function script:Invoke-ZzInformationOuter {
            [CmdletBinding()]
            param(
                [Parameter()]
                [string]$InnerAction
            )
            if ($InnerAction) {
                Invoke-ZzInformationInner -InformationAction $InnerAction
            } else {
                Invoke-ZzInformationInner
            }
        }
    }

    # A function of the test file, outside the module, given -InformationAction itself. The
    # module's own Write-TestMessage is private, so it is reached through the module.
    function Invoke-ZzCallerOutsideModule {
        [CmdletBinding()]
        param()
        & (Get-Module -Name TestEnvironment) { Write-TestMessage -Message 'from outside' }
    }
}

AfterAll {
    & (Get-Module -Name TestEnvironment) {
        Remove-Item -LiteralPath 'function:Invoke-ZzInformationInner', 'function:Invoke-ZzInformationOuter' -ErrorAction SilentlyContinue
    }
}


Describe 'Write-TestInformation' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        BeforeEach {
            Mock Write-Information -ModuleName TestEnvironment { }
        }

        It 'shows the line when no command of the module was given -InformationAction' {
            InModuleScope TestEnvironment { Write-TestMessage -Message 'Step 1' -ErrorAction Stop }

            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                $InformationAction -eq 'Continue' -and $MessageData.Message -eq 'Step 1'
            }
        }

        It 'passes on <Action>, the value the calling command was given' -ForEach @(
            @{ Action = 'SilentlyContinue' }
            @{ Action = 'Ignore' }
            @{ Action = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Action = $Action } {
                param($Action)
                Write-TestMessage -Message 'Step 1' -InformationAction $Action -ErrorAction Stop
            }

            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                "$InformationAction" -eq $Action
            }
        }

        It 'takes the value of the nearest command that was given one' {
            InModuleScope TestEnvironment {
                Invoke-ZzInformationOuter -InnerAction 'Continue' -InformationAction SilentlyContinue -ErrorAction Stop
                Invoke-ZzInformationOuter -InformationAction SilentlyContinue -ErrorAction Stop
            }

            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                $InformationAction -eq 'Continue'
            }
            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                $InformationAction -eq 'SilentlyContinue'
            }
        }

        It 'reads no -InformationAction given to a function outside the module' {
            # A module function cannot see a preference set in its caller's scope, so a value given
            # to the caller's own function is not one the module was given.
            Invoke-ZzCallerOutsideModule -InformationAction SilentlyContinue -ErrorAction Stop

            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                $InformationAction -eq 'Continue'
            }
        }

        It 'carries the colour it is given, and none when it is given none' {
            InModuleScope TestEnvironment {
                Write-TestInformation 'red' -ForegroundColor Red
                Write-TestInformation 'plain'
            }

            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                $MessageData.Message -eq 'red' -and $MessageData.ForegroundColor -eq [System.ConsoleColor]::Red
            }
            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                $MessageData.Message -eq 'plain' -and $null -eq $MessageData.ForegroundColor
            }
        }

        It 'writes one line for each object piped in, and an array as one line joined with spaces' {
            InModuleScope TestEnvironment {
                'first', 'second' | Write-TestInformation
                Write-TestInformation -MessageData @('a', 'b')
                Write-TestInformation
            }

            Should-Invoke Write-Information -ModuleName TestEnvironment -Times 4 -Exactly
            foreach ($expected in 'first', 'second', 'a b', '') {
                Should-Invoke Write-Information -ModuleName TestEnvironment -Times 1 -Exactly -ParameterFilter {
                    $MessageData.Message -eq $expected
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'writes a record the caller captures, without an error, under <Action>' -ForEach @(
            @{ Action = 'SilentlyContinue' }
            @{ Action = 'Continue' }
            @{ Action = 'Ignore' }
        ) {
            # Write-Information itself, not a mock: Windows PowerShell 5.1 refuses Ignore as the
            # value of a preference variable, so passing the value on is what keeps Ignore from
            # failing there. -InformationVariable on the command captures the record whatever its
            # action, which is how a caller that silenced the output still reads it.
            $captured = InModuleScope TestEnvironment -Parameters @{ Action = $Action } {
                param($Action)
                $records = $null
                Write-TestMessage -Message 'Step 1' -InformationAction $Action -InformationVariable records -ErrorAction Stop 6>$null
                $records
            }

            @($captured) | Should-BeCollection -Count 1
            "$($captured[0].MessageData)" | Should-Be 'Step 1'
        }
    }
}
