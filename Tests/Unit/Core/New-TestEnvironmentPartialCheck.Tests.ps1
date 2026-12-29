#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A check that is put together from several reads must not call missing what a refused read would have
    shown, must still name what the other reads show to be missing, and must not pass on a part of the answer.
#>

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..3) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-TestEnvironmentPartialCheck' -Tag 'Unit', 'Core' {

    Context 'Core Functionality' {

        It '<Case>' -ForEach @(
            @{
                Case = 'passes when every read was answered and nothing is missing'
                Found = 'a', 'b', 'extra'; Unknown = @(); Kind = 'Identity'; Passed = $true; Missing = @()
            }
            @{
                Case = 'fails and names only what a read showed to be missing, beside a refused read'
                Found = @(); Unknown = @('b'); Kind = 'Identity'; Passed = $false; Missing = @('a')
            }
            @{
                Case = 'is Unread when only the refused read is missing'
                Found = @('a'); Unknown = @('b'); Kind = 'Unread'; Passed = $null; Missing = @()
            }
            @{
                Case = 'is Unread when every read was refused'
                Found = @(); Unknown = 'a', 'b'; Kind = 'Unread'; Passed = $null; Missing = @()
            }
            @{
                Case = 'takes the case of an identifier into account'
                Found = @('a'); Unknown = @('B'); Kind = 'Identity'; Passed = $false; Missing = @('b')
            }
        ) {
            $case = @{ Found = $Found; Unknown = $Unknown }
            $check = InModuleScope TestEnvironment -Parameters $case {
                param($Found, $Unknown)
                New-TestEnvironmentPartialCheck -Name 'Pairs' -Expected 'a', 'b' -Found $Found -Unknown $Unknown
            }

            $check.Name | Should-Be 'Pairs'
            $check.Kind | Should-Be $Kind
            $check.Passed | Should-Be $Passed
            @($check.Missing) | Should-BeCollection $Missing
        }

        It 'compares without regard to case under -IgnoreCase' {
            $check = InModuleScope TestEnvironment {
                $pairs = @{ Expected = 'a', 'b'; Found = 'A'; Unknown = 'B'; IgnoreCase = $true }
                New-TestEnvironmentPartialCheck -Name 'Pairs' @pairs
            }

            $check.Kind | Should-Be 'Unread'
        }
    }
}
