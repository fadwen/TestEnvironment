#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Test-TestLateCheck' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'answers <Expected> for <Case>' -ForEach @(
            @{ Case = 'a missing object'; Check = @{ Expected = 'a', 'b'; Found = 'a' }; Expected = $true }
            @{ Case = 'a missing object beside a stray one'
                Check = @{ Expected = 'a'; Found = 'stray' }; Expected = $true
            }
            @{ Case = 'a stray object alone'
                Check = @{ Expected = 'a'; Found = 'a', 'stray' }; Expected = $false
            }
            @{ Case = 'a check that passed'; Check = @{ Expected = 'a'; Found = 'a' }; Expected = $false }
            @{ Case = 'a value that is not there'
                Check = @{ Compared = 2; Mismatch = 'a: none' }; Expected = $true
            }
            @{ Case = 'a count that is too low'; Check = @{ FoundCount = 3; ExpectedCount = 4 }; Expected = $true }
            @{ Case = 'a count that is too high'
                Check = @{ FoundCount = 5; ExpectedCount = 4 }; Expected = $false
            }
            @{ Case = 'a count without a verdict'; Check = @{ FoundCount = 5 }; Expected = $false }
            @{ Case = 'what could not be read'; Check = @{ Unread = $true }; Expected = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ CheckArgs = $Check; Expected = $Expected } {
                param($CheckArgs, $Expected)
                $check = New-TestEnvironmentCheck -Name 'Groups' @CheckArgs

                Test-TestLateCheck -Check $check -SettledCheck 'Users' | Should-Be $Expected
                # Something else has decided it.
                Test-TestLateCheck -Check $check -SettledCheck 'Users', 'Groups' | Should-BeFalse
            }
        }
    }
}
