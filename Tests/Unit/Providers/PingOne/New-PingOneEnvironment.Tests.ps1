#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The orchestrator's job is ordering and honesty. Attributes must exist before users carry
    them, populations and groups before users join them, and resources before applications are
    granted their scopes, so the order is asserted rather than assumed. A step that returned an
    object full of errors has not succeeded, whatever the absence of an exception suggests, so
    the failure count is asserted against the Errors property. The backstop mock is the reason
    this suite can never reach an environment: a step added later and left unmocked throws
    rather than calling out.

    Every call is mocked. This suite must never reach an environment.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Changed', 'Held', 'StepOrder'
        )
    }
}


Describe 'New-PingOneEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-PingOneConnection {
                @{ EnvironmentId = '11111111-1111-1111-1111-111111111111'; EnvironmentName = 'Sandbox'; Prefix = 'ZZ-TEST-'; EmailDomain = 'pingonelab.example.com' }
            }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }

            $script:StepOrder = [System.Collections.Generic.List[string]]::new()
            Mock New-PingOneProfileAttribute { $script:StepOrder.Add('Attributes'); [PSCustomObject]@{ Created = @(1, 2, 3, 4, 5); Errors = @() } }
            Mock New-PingOnePopulation { $script:StepOrder.Add('Populations'); [PSCustomObject]@{ Created = @(1, 2, 3, 4); Errors = @() } }
            Mock New-PingOneGroup { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ Created = @(1..11); Errors = @() } }
            Mock New-PingOneUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ Created = @(1..19); Errors = @() } }
            Mock New-PingOneResource { $script:StepOrder.Add('Resources'); [PSCustomObject]@{ Created = @(1, 2); Errors = @() } }
            Mock New-PingOneApplication { $script:StepOrder.Add('Applications'); [PSCustomObject]@{ Created = @(1..6); Errors = @() } }

            # The backstop. A step added later and not mocked here throws rather than reaching
            # whatever environment the developer is connected to.
            Mock Invoke-PingOneRequest { throw "A network call escaped the mocks: $Method $Path" }
        }
    }

    Context 'Core Functionality' {

        It 'runs the steps in dependency order' {
            InModuleScope TestEnvironment {
                $null = New-PingOneEnvironment -Confirm:$false
                $script:StepOrder | Should-BeCollection @('Attributes', 'Populations', 'Groups', 'Users', 'Resources', 'Applications')
            }
        }

        It 'skips what it is told to and attempts the rest' {
            InModuleScope TestEnvironment {
                $r = New-PingOneEnvironment -Skip Resources, Applications -PassThru -Confirm:$false

                $script:StepOrder | Should-BeCollection @('Attributes', 'Populations', 'Groups', 'Users')
                $r | Should-HaveType 'PingOneEnvironmentResult'
                $r.Summary | Should-HaveType 'PingOneEnvironmentSummary'
                @($r.Steps | ForEach-Object { $_.PSObject.TypeNames[0] }) | Should-All { $_ -eq 'PingOneEnvironmentStep' }
                @($r.Steps | Where-Object -Property Name -EQ -Value 'Resources').Attempted | Should-BeFalse
                $r.Summary.TotalSteps | Should-Be 6
                $r.Summary.AttemptedSteps | Should-Be 4
                $r.Summary.SuccessfulSteps | Should-Be 4
            }
        }

        It 'passes -Tier and -ShowProgress to the users step and nowhere else' {
            InModuleScope TestEnvironment {
                $null = New-PingOneEnvironment -Tier Core -ShowProgress -Confirm:$false

                Should-Invoke New-PingOneUser -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' -and $ShowProgress }
                Should-Invoke New-PingOneGroup -Times 1 -Exactly -ParameterFilter { -not $PSBoundParameters.ContainsKey('Tier') }
            }
        }

        It 'returns nothing without -PassThru' {
            InModuleScope TestEnvironment {
                @(New-PingOneEnvironment -Confirm:$false) | Should-BeCollection -Count 0
            }
        }

        It 'makes no HTTP call, whatever steps the orchestrator gains later' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest { throw 'A unit test attempted a real HTTP request.' }
                Mock Invoke-RestMethod { throw 'A unit test attempted a real HTTP request.' }

                $null = New-PingOneEnvironment -PassThru -Confirm:$false

                Should-NotInvoke Invoke-WebRequest
                Should-NotInvoke Invoke-RestMethod
                Should-NotInvoke Invoke-PingOneRequest
            }
        }
    }

    Context 'Error Handling' {

        It 'writes its result, and then one error for each failure, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-PingOneGroup { throw 'plan limit' }
                Mock New-PingOneUser { [PSCustomObject]@{ Errors = @('one was refused', 'two was refused') } }
                $seedArgs = @{
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = $Preference
                    WarningAction = 'SilentlyContinue'
                }

                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $null
                try {
                    New-PingOneEnvironment @seedArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $_
                }

                # The result is the first thing out, and the same under both.
                $received[0] | Should-HaveType 'PingOneEnvironmentResult'
                $received[0].Summary.AttemptedSteps | Should-Be 6
                $received[0].Summary.FailedSteps | Should-Be 2
                $errors = @($received | Select-Object -Skip 1)
                if ($Preference -eq 'Stop') {
                    $errors = @($ended)
                } else {
                    $ended | Should-BeNull
                    $errors | Should-BeCollection -Count 3
                    $errors[1].Exception.Message | Should-Be 'Step Users: one was refused'
                    $errors[2].Exception.Message | Should-Be 'Step Users: two was refused'
                }
                $errors[0].Exception.Message | Should-Be 'Step Groups failed: plan limit'
                $errors[0].FullyQualifiedErrorId | Should-BeLikeString 'PingOneEnvironmentStepFailed*'
            }
        }

        It 'writes the errors without -PassThru too, and none when every step worked' {
            InModuleScope TestEnvironment {
                @(New-PingOneEnvironment -Confirm:$false -ErrorAction Continue 2>&1) | Should-BeCollection -Count 0

                Mock New-PingOneGroup { [PSCustomObject]@{ Errors = @('one was refused') } }
                $written = @(New-PingOneEnvironment -Confirm:$false -ErrorAction Continue 2>&1)

                $written | Should-BeCollection -Count 1
                $written[0] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            }
        }

        It 'counts a step that returned errors as failed, even though it did not throw' {
            InModuleScope TestEnvironment {
                Mock New-PingOneUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ Created = @(1..17); Errors = @('two users failed') } }

                $r = New-PingOneEnvironment -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                @($r.Steps | Where-Object -Property Name -EQ -Value 'Users').Success | Should-BeFalse
                $r.Summary.FailedSteps | Should-Be 1
                $r.Summary.SuccessfulSteps | Should-Be 5
                Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter {
                    "$MessageData" -eq '  ! Users: 1 failure(s)'
                }
            }
        }

        It 'keeps going when a step throws, and records what stopped it' {
            InModuleScope TestEnvironment {
                Mock New-PingOneGroup { $script:StepOrder.Add('Groups'); throw 'population missing' }

                $quiet = @{ ErrorAction = 'SilentlyContinue'; WarningAction = 'SilentlyContinue' }
                $r = New-PingOneEnvironment -PassThru -Confirm:$false @quiet

                $groups = @($r.Steps | Where-Object -Property Name -EQ -Value 'Groups')[0]
                $groups.Attempted | Should-BeTrue
                $groups.Success | Should-BeFalse
                $groups.Errors[0] | Should-MatchString 'population missing'
                $script:StepOrder | Should-ContainCollection @('Users', 'Resources', 'Applications')
                $r.Summary.FailedSteps | Should-Be 1
            }
        }
    }
}


# The real steps. The preview makes nothing, so each step finds none of what the one before it would
# have made, and only the steps themselves can tell that from a failure. The suite above mocks them.
Describe 'New-PingOneEnvironment as a preview' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-PingOneConnection {
                @{
                    EnvironmentId = '11111111-1111-1111-1111-111111111111'
                    EnvironmentName = 'Sandbox'
                    Prefix = 'ZZ-TEST-'
                    EmailDomain = 'pingonelab.example.com'
                }
            }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Start-Sleep { }
            $script:Held = @{}
            $script:Changed = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-PingOneRequest {
                if ($Method -ne 'GET') { $script:Changed.Add("$Method $Path") }
                $script:Held[$Path]
            }
        }
    }

    Context 'Core Functionality' {

        It 'fails no step and changes nothing when the environment holds <Holds>' -ForEach @(
            @{ Holds = 'nothing'; Seeded = $false }
            @{ Holds = 'the users and applications alone'; Seeded = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Seeded = $Seeded } {
                param($Seeded)
                if ($Seeded) {
                    $script:Held['users'] = [PSCustomObject]@{ id = 'user-1'; username = 'example' }
                    $applicationFile = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOneApplications.csv'
                    $script:Held['applications'] = @(Import-Csv -LiteralPath $applicationFile -Encoding UTF8 |
                            ForEach-Object {
                                $name = Resolve-PingOneSeedName -Key $_.Name -Kind DisplayName -Connection (
                                    Get-PingOneConnection)
                                [PSCustomObject]@{ id = $_.Key; name = $name; protocol = $_.Protocol }
                            })
                }
                $previewArgs = @{ WhatIf = $true; PassThru = $true; ErrorAction = 'Continue' }

                $written = @(New-PingOneEnvironment @previewArgs 2>&1)

                # The result and nothing else: an error record would be a second object.
                $written | Should-BeCollection -Count 1
                $written[0] | Should-HaveType 'PingOneEnvironmentResult'
                $written[0].Summary.FailedSteps | Should-Be 0
                @($script:Changed) | Should-BeCollection -Count 0
                # A user row that ended at its missing population would never be looked up.
                $userCount = @($written[0].Steps |
                        Where-Object -Property Name -EQ -Value 'Users')[0].Result.TotalUsers
                Should-Invoke Invoke-PingOneRequest -Times $userCount -Exactly -ParameterFilter {
                    $Path -eq 'users'
                }
            }
        }

        It 'still reports a population that is missing in a run' {
            InModuleScope TestEnvironment {
                $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                $result = New-PingOneUser -Tier Core -PassThru -Confirm:$false @quiet

                @($result.Errors).Count | Should-Be $result.TotalUsers
                $result.Errors[0] | Should-BeLikeString '*does not exist; run New-PingOnePopulation first'
                @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                @($script:Changed) | Should-BeCollection -Count 0
            }
        }
    }
}
