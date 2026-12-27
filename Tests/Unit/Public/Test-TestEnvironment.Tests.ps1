#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The verification dispatcher. Two things matter: that it reaches the connected provider's own
    command with the caller's parameters intact, and that every provider on disk has such a
    command - a provider that seeds and tears down but cannot be verified would make
    Test-TestEnvironment fail at run time for the one provider somebody happened to connect to.
    The second is driven off the Providers folder rather than a list, so a seventh provider is
    held to it the day its folder appears.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent)
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -Name 'WaitReads', 'WaitAnswers' -ErrorAction SilentlyContinue
    }
}

Describe 'Test-TestEnvironment' -Tag 'Unit', 'Public' {

    AfterEach {
        InModuleScope TestEnvironment { $script:ActiveProvider = $null }
    }

    Context 'Parameter Validation' {

        It 'rejects a parameter the provider does not have at binding' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'Okta'
                Mock Test-OktaEnvironment { }
                { Test-TestEnvironment -NoSuchSwitch } | Should-Throw -FullyQualifiedErrorId 'NamedParameterNotFound,Test-TestEnvironment'
                Should-NotInvoke Test-OktaEnvironment
            }
        }
    }

    Context 'Core Functionality' {

        It 'forwards to the connected provider with the mirrored parameters bound' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'Okta'
                Mock Test-OktaEnvironment { [PSCustomObject]@{ PSTypeName = 'TestEnvironmentVerification'; Provider = 'Okta'; Passed = $true } }

                $result = Test-TestEnvironment -SkipMembership -Quiet
                $result.Provider | Should-Be 'Okta'
                Should-Invoke Test-OktaEnvironment -Times 1 -Exactly -ParameterFilter { $SkipMembership -and $Quiet }
            }
        }

        Context 'Right after a seed' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:ActiveProvider = 'Entra'
                    Mock Start-Sleep { }
                    Mock Write-TestMessage { }
                    # What the group check of each read finds. The last answer is repeated.
                    $script:WaitReads = 0
                    $script:WaitAnswers = @(@(), @(), 'a')
                    Mock Test-EntraEnvironment {
                        $last = $script:WaitAnswers.Count - 1
                        $answer = $script:WaitAnswers[[Math]::Min($script:WaitReads, $last)]
                        $script:WaitReads++
                        if ($answer -eq 'fail') { throw 'The service did not answer.' }
                        $check = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found $answer
                        New-TestEnvironmentVerification -Provider 'Entra' -Target 't' -Check $check -Quiet:$Quiet
                    }
                }
            }

            It 'reads once without -Wait, and fails a tenant that Entra does not show yet' {
                InModuleScope TestEnvironment {
                    $result = @(Test-TestEnvironment -Quiet)

                    $result | Should-BeCollection -Count 1
                    $result[0].Passed | Should-BeFalse
                    Should-Invoke Test-EntraEnvironment -Times 1 -Exactly
                    Should-Invoke Start-Sleep -Times 0 -Exactly
                }
            }

            It 'passes with -Wait once a later read shows what was missing' {
                InModuleScope TestEnvironment {
                    $result = @(Test-TestEnvironment -Wait -Quiet)

                    $result | Should-BeCollection -Count 1
                    $result[0] | Should-HaveType 'TestEnvironmentVerification'
                    $result[0].Passed | Should-BeTrue
                    $result[0].Target | Should-Be 't'
                    Should-Invoke Test-EntraEnvironment -Times 3 -Exactly
                    Should-Invoke Write-TestMessage -Times 0 -Exactly
                }
            }

            It 'prints one verdict with -Wait, the last one' {
                InModuleScope TestEnvironment {
                    $null = Test-TestEnvironment -Wait

                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Type -eq 'Header' }
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq 'Verified: all 1 checks passed.'
                    }
                    Should-Invoke Write-TestMessage -Times 0 -Exactly -ParameterFilter {
                        $Message -like 'Not verified*'
                    }
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -like 'Still failing*'
                    }
                }
            }

            It 'passes -SkipMembership on to every read' {
                InModuleScope TestEnvironment {
                    $null = Test-TestEnvironment -Wait -Quiet -SkipMembership

                    Should-Invoke Test-EntraEnvironment -Times 3 -Exactly -ExclusiveFilter { $SkipMembership }
                }
            }

            It 'reads a provider that is never behind once, also with -Wait' {
                InModuleScope TestEnvironment {
                    $script:ActiveProvider = 'Okta'
                    Mock Test-OktaEnvironment {
                        $check = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()
                        New-TestEnvironmentVerification -Provider 'Okta' -Target 'o' -Check $check -Quiet:$Quiet
                    }

                    (Test-TestEnvironment -Wait -Quiet).Passed | Should-BeFalse

                    Should-Invoke Test-OktaEnvironment -Times 1 -Exactly
                    Should-Invoke Start-Sleep -Times 0 -Exactly
                }
            }

            It 'writes what was known, then the error of a later read that failed, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $script:WaitAnswers = @(@(), 'fail')
                    $received = [System.Collections.Generic.List[object]]::new()
                    $ended = $false
                    try {
                        Test-TestEnvironment -Wait -Quiet -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $ended = $true
                        $received.Add($_)
                    }

                    $ended | Should-Be ($Preference -eq 'Stop')
                    $received | Should-BeCollection -Count 2
                    $received[0].Passed | Should-BeFalse
                    "$($received[1])" | Should-Be 'The service did not answer.'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to run before anything is connected' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = $null
                { Test-TestEnvironment } | Should-Throw -ExceptionMessage '*Not connected*'
            }
        }
    }
}


Describe 'The verifiers' -Tag 'Unit', 'Contract' {

    BeforeDiscovery {
        $script:Provider = @(Get-ChildItem -Path (Join-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -ChildPath 'Providers') -Directory |
                ForEach-Object { @{ Name = $_.Name } })
    }

    It 'the <Name> provider implements Test-<Name>Environment with -SkipMembership and -Quiet' -ForEach $script:Provider {
        InModuleScope TestEnvironment -Parameters @{ Provider = $Name } {
            param($Provider)
            $command = Get-Command -Name ('Test-{0}Environment' -f $Provider) -ErrorAction SilentlyContinue
            $command | Should-NotBeNull
            $command.Parameters.Keys | Should-ContainCollection @('SkipMembership', 'Quiet')
        }
    }
}
