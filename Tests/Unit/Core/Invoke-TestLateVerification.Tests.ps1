#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the function that decides whether a failed verification is worth another read, and which one.
    Repair-TestEnvironment asks it after a repair, and Test-TestEnvironment -Wait after a seed.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -Name 'LateMap', 'NewLateVerification' -ErrorAction SilentlyContinue
    }
}

Describe 'Invoke-TestLateVerification' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Start-Sleep { }
            Mock Write-TestMessage { }
            $script:LateMap = @{
                Step = @{ 'Groups' = 'Groups'; 'Memberships' = 'Groups'; 'People' = 'People' }
                LateReadDelay = @(5, 10)
                MembershipCheck = @('Memberships')
                MembershipOf = @{ 'Memberships' = 'People' }
            }
            # A verification in which the named checks fail for want of an object.
            $script:NewLateVerification = {
                param([string[]]$Missing, [string[]]$LeftOut)
                $checks = foreach ($name in 'Groups', 'Memberships', 'People', 'Unowned') {
                    if ($LeftOut -contains $name) { continue }
                    $found = if ($Missing -contains $name) { @() } else { 'a' }
                    New-TestEnvironmentCheck -Name $name -Expected 'a' -Found $found
                }
                New-TestEnvironmentVerification -Provider 'Entra' -Target 't' -Check $checks -Quiet
            }
            Mock Test-EntraEnvironment { & $script:NewLateVerification }
        }
    }

    Context 'Core Functionality' {

        It 'reads again and gives the answer that passes' {
            InModuleScope TestEnvironment {
                $first = & $script:NewLateVerification 'Groups'
                $lateArgs = @{ Command = 'Test-EntraEnvironment'; Map = $script:LateMap; Verification = $first }

                $result = Invoke-TestLateVerification @lateArgs

                $result | Should-HaveType 'TestLateCheckResult'
                $result.Verification.Passed | Should-BeTrue
                $result.Failure | Should-BeNull
                Should-Invoke Start-Sleep -Times 1 -Exactly -ExclusiveFilter { $Seconds -eq 5 }
                Should-Invoke Test-EntraEnvironment -Times 1 -Exactly -ExclusiveFilter {
                    $Quiet -and $SkipMembership
                }
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ExclusiveFilter {
                    $Message -like 'Still failing: Groups. Entra can answer from a copy*up to 15 seconds.'
                }
            }
        }

        It 'reads the memberships again when <Case>: <IsRead>' -ForEach @(
            @{ Case = 'they fail'; Missing = 'Memberships'; LeftOut = @(); IsRead = $true }
            @{ Case = 'the objects they belong to are missing'; Missing = 'People'; LeftOut = @(); IsRead = $true }
            @{ Case = 'something else fails'; Missing = 'Groups'; LeftOut = @(); IsRead = $false }
            @{ Case = 'they were left out'; Missing = 'People'; LeftOut = 'Memberships'; IsRead = $false }
        ) {
            $parameters = @{ Missing = $Missing; LeftOut = $LeftOut; Expected = -not $IsRead }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Missing, $LeftOut, $Expected)
                $lateArgs = @{
                    Command = 'Test-EntraEnvironment'
                    Map = $script:LateMap
                    Verification = & $script:NewLateVerification $Missing $LeftOut
                }
                $isSkipped = $Expected

                $null = Invoke-TestLateVerification @lateArgs

                Should-Invoke Test-EntraEnvironment -Times 1 -Exactly -ExclusiveFilter {
                    [bool]$SkipMembership -eq $isSkipped
                }
            }
        }

        It 'gives the verification back unread when <Case>' -ForEach @(
            @{ Case = 'every check passed'; Missing = @(); Settled = @(); Delay = $true }
            @{ Case = 'a step has settled what fails'; Missing = 'Groups'; Settled = 'Groups'; Delay = $true }
            @{ Case = 'no step owns what fails'; Missing = 'Unowned'; Settled = @(); Delay = $true }
            @{ Case = 'the provider is never behind'; Missing = 'Groups'; Settled = @(); Delay = $false }
        ) {
            $parameters = @{ Missing = $Missing; Settled = $Settled; HasDelay = $Delay }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Missing, $Settled, $HasDelay)
                if (-not $HasDelay) { $script:LateMap.Remove('LateReadDelay') }
                $first = & $script:NewLateVerification $Missing
                $lateArgs = @{
                    Command = 'Test-EntraEnvironment'
                    Map = $script:LateMap
                    Verification = $first
                    SettledCheck = $Settled
                }

                $result = Invoke-TestLateVerification @lateArgs

                $result.Verification | Should-BeSame $first
                $result.Failure | Should-BeNull
                Should-Invoke Test-EntraEnvironment -Times 0 -Exactly
                Should-Invoke Start-Sleep -Times 0 -Exactly
                Should-Invoke Write-TestMessage -Times 0 -Exactly
            }
        }

        It 'says nothing under -Quiet' {
            InModuleScope TestEnvironment {
                $first = & $script:NewLateVerification 'Groups'
                $lateArgs = @{ Command = 'Test-EntraEnvironment'; Map = $script:LateMap; Verification = $first }

                (Invoke-TestLateVerification @lateArgs -Quiet).Verification.Passed | Should-BeTrue

                Should-Invoke Write-TestMessage -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'gives what was known, and the error, when the further read fails' {
            InModuleScope TestEnvironment {
                Mock Test-EntraEnvironment { throw 'The service did not answer.' }
                $first = & $script:NewLateVerification 'Groups'
                $lateArgs = @{ Command = 'Test-EntraEnvironment'; Map = $script:LateMap; Verification = $first }

                $result = Invoke-TestLateVerification @lateArgs

                $result.Verification.Passed | Should-BeFalse
                "$($result.Failure)" | Should-Be 'The service did not answer.'
            }
        }
    }
}
