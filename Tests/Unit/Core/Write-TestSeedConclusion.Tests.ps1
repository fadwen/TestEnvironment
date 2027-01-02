#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..3) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Write-TestSeedConclusion' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'says <Expected> after <FailedStep> failed steps when the preview is <Preview>' -ForEach @(
            @{ FailedStep = 0; Preview = $false; Expected = 'Test environment creation complete.'; Type = 'Success' }
            @{ FailedStep = 0; Preview = $true; Expected = 'This was a preview. Nothing was created.'; Type = 'Warning' }
            @{ FailedStep = 2; Preview = $false; Expected = 'Test environment creation finished with 2 failed step(s).'; Type = 'Error' }
            @{ FailedStep = 2; Preview = $true; Expected = 'Test environment creation finished with 2 failed step(s).'; Type = 'Error' }
        ) {
            $case = @{ FailedStep = $FailedStep; Preview = $Preview; Expected = $Expected; Type = $Type }
            InModuleScope TestEnvironment -Parameters $case {
                param($FailedStep, $Preview, $Expected, $Type)
                $script:ExpectedLine = @{ Message = $Expected; Type = $Type }
                Mock Write-TestMessage { }
                # As a seed that was given -WhatIf has it. The function reads what the scope around it holds.
                $WhatIfPreference = $Preview

                Write-TestSeedConclusion -FailedStep $FailedStep

                Should-Invoke Write-TestMessage -Times 1 -Exactly -ExclusiveFilter {
                    $Message -eq $script:ExpectedLine.Message -and $Type -eq $script:ExpectedLine.Type
                }
            }
        }
    }
}

AfterAll {
    # A variable these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -Name 'ExpectedLine' -ErrorAction SilentlyContinue
    }
}
