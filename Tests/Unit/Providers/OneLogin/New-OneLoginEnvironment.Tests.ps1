#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The orchestrator's job is ordering and honesty. Fields must exist before people carry the tag,
    roles before apps are granted to them and mappings add them, and mappings before people so an
    enabled one acts on each person as they are created; so the order is asserted rather than
    assumed. A step that returned errors has not succeeded. -Tier reaches every step that decides
    what exists, and a seed with no -Tier passes none - which is pinned because the first live seed
    passed $null, failed four ValidateSets and skipped roles, groups, apps and mappings entirely.

    The backstop mock is the reason this suite can never reach an account.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-OneLoginEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OneLoginConnection { @{ Subdomain = 'contoso'; Prefix = 'ZZ-TEST-'; EmailDomain = 'onelogin-lab.example.com' } }
            Mock Write-TestMessage { }
            Mock Write-Host { }

            $script:StepOrder = [System.Collections.Generic.List[string]]::new()
            Mock New-OneLoginCustomAttribute { $script:StepOrder.Add('Attributes'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginRole { $script:StepOrder.Add('Roles'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginGroup { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginApp { $script:StepOrder.Add('Apps'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginMapping { $script:StepOrder.Add('Mappings'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginPolicy { $script:StepOrder.Add('Policies'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginAppRule { $script:StepOrder.Add('AppRules'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginApiAuthorization { $script:StepOrder.Add('ApiAuthorizations'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginSmartHook { $script:StepOrder.Add('Hooks'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginSelfRegistration { $script:StepOrder.Add('SelfRegistration'); [PSCustomObject]@{ Errors = @() } }
            Mock New-OneLoginMfaFactor { $script:StepOrder.Add('Mfa'); [PSCustomObject]@{ Errors = @() } }

            # The backstop. A step added later and not mocked here throws rather than reaching
            # whatever account the developer is connected to.
            Mock Invoke-OneLoginRequest { throw "A network call escaped the mocks: $Method $Path" }
        }
    }

    Context 'Core Functionality' {

        It 'runs the steps in dependency order' {
            InModuleScope TestEnvironment {
                $null = New-OneLoginEnvironment -Confirm:$false
                $script:StepOrder | Should-BeCollection @('Attributes', 'Roles', 'Groups', 'Policies', 'Apps', 'AppRules', 'ApiAuthorizations', 'Mappings', 'Hooks', 'SelfRegistration', 'Users', 'Mfa')
            }
        }

        It 'skips what it is told to and attempts the rest' {
            InModuleScope TestEnvironment {
                $r = New-OneLoginEnvironment -Skip Apps, Mappings, Hooks -PassThru -Confirm:$false
                $script:StepOrder | Should-BeCollection @('Attributes', 'Roles', 'Groups', 'Policies', 'AppRules', 'ApiAuthorizations', 'SelfRegistration', 'Users', 'Mfa')
                $r | Should-HaveType 'OneLoginEnvironmentResult'
                @($r.Steps) | Should-BeCollection -Count 12
                # Attributes ran and Apps was skipped; each kind of step record carries the name.
                $r.Steps[0] | Should-HaveType 'OneLoginEnvironmentStep'
                $r.Steps[4] | Should-HaveType 'OneLoginEnvironmentStep'
                $r.Summary.TotalSteps | Should-Be 12
                $r.Summary.AttemptedSteps | Should-Be 9
                @($r.Skipped) | Should-BeCollection @('Apps', 'Mappings', 'Hooks')
            }
        }

        It 'passes -Tier to every step that decides what exists, and -ShowProgress to the users step' {
            InModuleScope TestEnvironment {
                $null = New-OneLoginEnvironment -Tier Core -ShowProgress -Confirm:$false
                foreach ($step in 'New-OneLoginRole', 'New-OneLoginGroup', 'New-OneLoginPolicy', 'New-OneLoginApp', 'New-OneLoginAppRule', 'New-OneLoginMapping', 'New-OneLoginSmartHook', 'New-OneLoginMfaFactor') {
                    Should-Invoke $step -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' }
                }
                # What a tier cannot change - an API and a sign-up profile exist for nobody in particular - takes none.
                Should-Invoke New-OneLoginApiAuthorization -Times 1 -Exactly
                Should-Invoke New-OneLoginSelfRegistration -Times 1 -Exactly
                Should-Invoke New-OneLoginUser -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' -and $ShowProgress }
                Should-Invoke New-OneLoginCustomAttribute -Times 1 -Exactly
            }
        }

        It 'passes no -Tier at all when none was given' {
            InModuleScope TestEnvironment {
                $null = New-OneLoginEnvironment -Confirm:$false
                foreach ($step in 'New-OneLoginRole', 'New-OneLoginGroup', 'New-OneLoginPolicy', 'New-OneLoginApp', 'New-OneLoginAppRule', 'New-OneLoginMapping', 'New-OneLoginSmartHook', 'New-OneLoginUser', 'New-OneLoginMfaFactor') {
                    Should-Invoke $step -Times 1 -Exactly -ParameterFilter { $null -eq $Tier }
                }
            }
        }

        It 'returns nothing without -PassThru' {
            InModuleScope TestEnvironment {
                @(New-OneLoginEnvironment -Confirm:$false) | Should-BeCollection -Count 0
            }
        }

        It 'makes no HTTP call, whatever steps the orchestrator gains later' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest { throw 'A unit test attempted a real HTTP request.' }
                Mock Invoke-RestMethod { throw 'A unit test attempted a real HTTP request.' }
                $null = New-OneLoginEnvironment -PassThru -Confirm:$false
                Should-NotInvoke Invoke-WebRequest
                Should-NotInvoke Invoke-RestMethod
                Should-NotInvoke Invoke-OneLoginRequest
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
                Mock New-OneLoginGroup { throw 'plan limit' }
                Mock New-OneLoginUser { [PSCustomObject]@{ Errors = @('one was refused', 'two was refused') } }
                $seedArgs = @{
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = $Preference
                    WarningAction = 'SilentlyContinue'
                }

                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $null
                try {
                    New-OneLoginEnvironment @seedArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $_
                }

                # The result is the first thing out, and the same under both.
                $received[0] | Should-HaveType 'OneLoginEnvironmentResult'
                $received[0].Summary.AttemptedSteps | Should-Be 12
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
                $errors[0].FullyQualifiedErrorId | Should-BeLikeString 'OneLoginEnvironmentStepFailed*'
            }
        }

        It 'writes the errors without -PassThru too, and none when every step worked' {
            InModuleScope TestEnvironment {
                $written = @(New-OneLoginEnvironment -Confirm:$false -ErrorAction Continue 2>&1)
                $written | Should-BeCollection -Count 0

                Mock New-OneLoginGroup { [PSCustomObject]@{ Errors = @('one was refused') } }
                $written = @(New-OneLoginEnvironment -Confirm:$false -ErrorAction Continue 2>&1)

                $written | Should-BeCollection -Count 1
                $written[0] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            }
        }

        It 'counts a step that returned errors as failed, and keeps going past one that throws' {
            InModuleScope TestEnvironment {
                Mock New-OneLoginUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ Errors = @('7 people were made Unlicensed') } }
                Mock New-OneLoginGroup { $script:StepOrder.Add('Groups'); throw 'plan limit' }

                $quiet = @{ ErrorAction = 'SilentlyContinue'; WarningAction = 'SilentlyContinue' }
                $r = New-OneLoginEnvironment -PassThru -Confirm:$false @quiet

                @($r.Steps | Where-Object Name -eq 'Users').Success | Should-BeFalse
                @($r.Steps | Where-Object Name -eq 'Groups')[0] | Should-HaveType 'OneLoginEnvironmentStep'
                @($r.Steps | Where-Object Name -eq 'Groups')[0].Errors[0] | Should-MatchString 'plan limit'
                $script:StepOrder | Should-ContainCollection @('Apps', 'Mappings', 'Users')
                $r.Summary.FailedSteps | Should-Be 2
                $r.Summary.SuccessfulSteps | Should-Be 10
            }
        }
    }
}
