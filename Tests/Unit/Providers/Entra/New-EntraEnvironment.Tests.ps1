#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The orchestrator's job is ordering and isolation, so that is what these test.

    Two steps bracket the rest and both matter. Administrative units are created first because
    nothing can be placed in a container that does not exist yet, and the containment
    reconciliation runs last because placement loses races with replication and an object that
    exists but was never contained looks entirely healthy until teardown.

    The backstop in the final Context is the important one, and it is there because of a defect
    in the Okta module's suite: a step was added to the orchestrator without a mock, and those
    tests quietly made real network calls for a while. A suite whose central promise is "this
    reaches no tenant" has to enforce that promise rather than assert it in a comment.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/CommandAst.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'StepOrder'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraEnvironment' -Tag 'Unit' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            $script:StepOrder = [System.Collections.Generic.List[string]]::new()

            Mock New-EntraAdministrativeUnit { $script:StepOrder.Add('AdministrativeUnits'); @([PSCustomObject]@{ Key = 'au' }) }
            Mock New-EntraUser { $script:StepOrder.Add('Users'); @([PSCustomObject]@{ Key = 'u' }) }
            Mock New-EntraGroup { $script:StepOrder.Add('Groups'); @([PSCustomObject]@{ Key = 'g' }) }
            Mock New-EntraGuestUser { $script:StepOrder.Add('GuestUsers'); @([PSCustomObject]@{ Key = 'gu' }) }
            Mock Set-EntraLicense { $script:StepOrder.Add('Licenses'); @([PSCustomObject]@{ Target = 'l' }) }
            Mock New-EntraDevice { $script:StepOrder.Add('Devices'); @([PSCustomObject]@{ Key = 'd' }) }
            Mock New-EntraApplication { $script:StepOrder.Add('Applications'); @([PSCustomObject]@{ Key = 'a' }) }
            Mock New-EntraNamedLocation { $script:StepOrder.Add('NamedLocations'); @([PSCustomObject]@{ Key = 'n' }) }
            Mock New-EntraConditionalAccessPolicy { $script:StepOrder.Add('ConditionalAccessPolicies'); @([PSCustomObject]@{ Key = 'p' }) }
            Mock New-EntraDirectoryExtension { $script:StepOrder.Add('DirectoryExtensions'); @([PSCustomObject]@{ Key = 'x' }) }
            Mock New-EntraDirectoryRole { $script:StepOrder.Add('DirectoryRoles'); @([PSCustomObject]@{ Key = 'r' }) }
            Mock New-EntraRoleEligibility { $script:StepOrder.Add('RoleEligibilities'); @([PSCustomObject]@{ Key = 'e' }) }
            Mock New-EntraAuthenticationStrength { $script:StepOrder.Add('AuthenticationStrengths'); @([PSCustomObject]@{ Key = 's' }) }
            Mock Update-EntraContainment { $script:StepOrder.Add('Containment'); @([PSCustomObject]@{ ObjectType = 'Users' }) }
        }
    }

    Context 'Parameter Validation' {

        Context 'Skip' {

            It 'rejects a step name it does not know' {
                InModuleScope TestEnvironment {
                    { New-EntraEnvironment -Skip 'NotAStep' } | Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,New-EntraEnvironment'
                }
            }
        }
    }

    Context 'Core Functionality' {

        Context 'Ordering' {

            It 'runs the steps in the only order their dependencies allow' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment | Out-Null

                    @($script:StepOrder) | Should-BeCollection @(
                        'AdministrativeUnits', 'Users', 'Groups', 'GuestUsers', 'Licenses', 'Devices',
                        'Applications', 'DirectoryExtensions', 'DirectoryRoles', 'RoleEligibilities',
                        'NamedLocations', 'AuthenticationStrengths', 'ConditionalAccessPolicies',
                        'Containment')
                }
            }

            It 'is described by the README, step by step and in the same order' {
                # The list says that it is the whole order, and people run the steps one at a time from it.
                $fileName = 'Providers/Entra/Public/New-EntraEnvironment.ps1'
                $file = Join-Path -Path $script:ModuleRoot -ChildPath $fileName
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
                $steps = @(Get-TestSeedStep -Ast $ast)
                $steps.Count | Should-BeGreaterThan 5
                # A step whose block calls no command, or two, has no one name to look for.
                $unclear = @($steps | Where-Object { @($_.Command).Count -ne 1 } | ForEach-Object { $_.Name })
                ($unclear -join ', ') | Should-Be ''
                # The provider's own command is not exported; the shared one that calls it is.
                $run = @($steps | ForEach-Object { $_.Command } | ForEach-Object {
                        if ($_ -eq 'Update-EntraContainment') { 'Update-TestContainment' } else { $_ }
                    })

                $readmePath = Join-Path -Path $script:ModuleRoot -ChildPath 'Providers/Entra/README.md'
                $readme = [System.IO.File]::ReadAllText($readmePath)
                $section = [regex]::Match($readme, '(?s)\n### Components\r?\n(.*?)\n### ').Groups[1].Value
                $listed = @([regex]::Matches($section, '(?m)^- \*\*`([\w-]+)`\*\*') |
                        ForEach-Object { $_.Groups[1].Value })

                ($listed -join ', ') | Should-Be ($run -join ', ')
            }

            It 'creates the containers before anything that goes in them' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment | Out-Null
                    $script:StepOrder.IndexOf('AdministrativeUnits') | Should-Be 0
                }
            }

            It 'reconciles containment last, once everything has been created' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment | Out-Null
                    $script:StepOrder.IndexOf('Containment') | Should-Be ($script:StepOrder.Count - 1)
                }
            }

            It 'creates users before groups, because membership needs them' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment | Out-Null
                    $script:StepOrder.IndexOf('Users') | Should-BeLessThan $script:StepOrder.IndexOf('Groups')
                }
            }

            It 'creates the guests after the groups, because they join them rather than being listed by them' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment | Out-Null
                    $script:StepOrder.IndexOf('Groups') | Should-BeLessThan $script:StepOrder.IndexOf('GuestUsers')
                }
            }

            It 'creates the role definitions before anything is made eligible for them' {
                InModuleScope TestEnvironment {
                    # The other way round, the eligibility step has nothing to point at and skips
                    # every row - which looks like success, because skipping is how it handles a
                    # role it did not create.
                    New-EntraEnvironment | Out-Null
                    $script:StepOrder.IndexOf('DirectoryRoles') |
                        Should-BeLessThan $script:StepOrder.IndexOf('RoleEligibilities')
                }
            }

            It 'creates named locations before the policies that condition on them' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment | Out-Null
                    $script:StepOrder.IndexOf('NamedLocations') |
                        Should-BeLessThan $script:StepOrder.IndexOf('ConditionalAccessPolicies')
                }
            }
        }

        Context 'Skip' {

            It 'leaves out a skipped step' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment -Skip Devices | Out-Null

                    @($script:StepOrder) | Should-NotContainCollection @('Devices')
                    Should-NotInvoke New-EntraDevice
                }
            }

            It 'leaves out several skipped steps and still runs the rest in order' {
                InModuleScope TestEnvironment {
                    New-EntraEnvironment -Skip NamedLocations, ConditionalAccessPolicies | Out-Null

                    @($script:StepOrder) | Should-BeCollection @(
                        'AdministrativeUnits', 'Users', 'Groups', 'GuestUsers', 'Licenses', 'Devices',
                        'Applications', 'DirectoryExtensions', 'DirectoryRoles', 'RoleEligibilities',
                        'AuthenticationStrengths', 'Containment')
                }
            }

            It 'reports a skipped step as skipped rather than omitting it from the result' {
                InModuleScope TestEnvironment {
                    $result = New-EntraEnvironment -Skip Devices -PassThru

                    $devices = $result.Steps | Where-Object { $_.Step -eq 'Devices' }
                    $devices.Status | Should-Be 'Skipped'
                    $devices.Count | Should-Be 0
                }
            }
        }

        Context 'Licence' {

            It 'skips the two licence-gated steps with one message when the connect read that the tenant lacks P1 and P2' {
                InModuleScope TestEnvironment {
                    $script:EntraConnection.Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $false; EntraP2 = $false; Plans = @() }

                    $result = New-EntraEnvironment -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                    @($script:StepOrder) | Should-NotContainCollection @('ConditionalAccessPolicies', 'RoleEligibilities')
                    Should-NotInvoke New-EntraConditionalAccessPolicy
                    Should-NotInvoke New-EntraRoleEligibility
                    $policies = $result.Steps | Where-Object { $_.Step -eq 'ConditionalAccessPolicies' }
                    $policies.Status | Should-Be 'Skipped'
                    $policies.Reason | Should-MatchString 'P1'
                    ($result.Steps | Where-Object { $_.Step -eq 'RoleEligibilities' }).Reason | Should-MatchString 'P2'
                    # One message for both, not one per refused object.
                    @($warnings | Where-Object { $_ -like '*not licensed*' }).Count | Should-Be 1
                    [string]@($warnings)[0] | Should-MatchString 'ConditionalAccessPolicies'
                    [string]@($warnings)[0] | Should-MatchString 'RoleEligibilities'
                }
            }

            It 'skips only the eligibilities on a P1 tenant, and nothing on a P2 one' {
                InModuleScope TestEnvironment {
                    $script:EntraConnection.Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $true; EntraP2 = $false; Plans = @('AAD_PREMIUM') }
                    New-EntraEnvironment -WarningAction SilentlyContinue | Out-Null
                    Should-Invoke New-EntraConditionalAccessPolicy -Times 1 -Exactly
                    Should-NotInvoke New-EntraRoleEligibility

                    $script:StepOrder.Clear()
                    $script:EntraConnection.Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $true; EntraP2 = $true; Plans = @('AAD_PREMIUM_P2') }
                    New-EntraEnvironment -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
                    Should-Invoke New-EntraRoleEligibility -Times 1 -Exactly
                    @($warnings) | Should-BeCollection -Count 0
                }
            }

            It 'attempts every step when the licences could not be read, and under -IncludeUnlicensed' {
                InModuleScope TestEnvironment {
                    $script:EntraConnection.Capabilities = [PSCustomObject]@{ Known = $false; EntraP1 = $false; EntraP2 = $false; Plans = @() }
                    New-EntraEnvironment | Out-Null
                    Should-Invoke New-EntraConditionalAccessPolicy -Times 1 -Exactly
                    Should-Invoke New-EntraRoleEligibility -Times 1 -Exactly

                    $script:EntraConnection.Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $false; EntraP2 = $false; Plans = @() }
                    New-EntraEnvironment -IncludeUnlicensed -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
                    Should-Invoke New-EntraConditionalAccessPolicy -Times 2 -Exactly
                    Should-Invoke New-EntraRoleEligibility -Times 2 -Exactly
                    @($warnings) | Should-BeCollection -Count 0
                }
            }

            It 'does not name a step in the licence message that -Skip already left out' {
                InModuleScope TestEnvironment {
                    $script:EntraConnection.Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $false; EntraP2 = $false; Plans = @() }
                    $result = New-EntraEnvironment -Skip RoleEligibilities -PassThru -WarningVariable warnings -WarningAction SilentlyContinue
                    [string]@($warnings)[0] | Should-NotMatchString 'RoleEligibilities'
                    ($result.Steps | Where-Object { $_.Step -eq 'RoleEligibilities' }).Reason | Should-Be 'Skipped by -Skip'
                }
            }
        }

        Context 'Result' {

            It 'names the tenant it seeded and the namespace it used' {
                InModuleScope TestEnvironment {
                    $result = New-EntraEnvironment -PassThru

                    $result.TenantName | Should-Be 'Contoso'
                    $result.Prefix | Should-Be 'ENTRALAB-'
                    $result.UpnSuffix | Should-Be 'contoso.onmicrosoft.com'
                }
            }

            It 'returns nothing without -PassThru' {
                InModuleScope TestEnvironment {
                    $result = New-EntraEnvironment
                    $result | Should-BeNull
                }
            }
        }

        Context 'The suite reaches no tenant' {

            It 'makes no HTTP call, whatever steps the orchestrator gains later' {
                InModuleScope TestEnvironment {
                    # The backstop. If a step is added to the orchestrator and its mock is
                    # forgotten, this fails loudly here instead of silently seeding somebody's
                    # directory during a unit test run.
                    Mock Invoke-WebRequest { throw 'A unit test attempted a real HTTP request.' }
                    Mock Invoke-RestMethod { throw 'A unit test attempted a real HTTP request.' }

                    New-EntraEnvironment -PassThru | Out-Null

                    Should-NotInvoke Invoke-WebRequest
                    Should-NotInvoke Invoke-RestMethod
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'Failure isolation' {

            It 'continues after a failing step rather than abandoning a half-seeded tenant' {
                InModuleScope TestEnvironment {
                    Mock New-EntraGroup { throw 'Graph said no' }

                    $result = New-EntraEnvironment -PassThru -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                    # Everything downstream of the failure still ran, including the containment
                    # pass, which is what makes a partially failed seed still cleanable.
                    @($script:StepOrder) | Should-ContainCollection @('Containment')

                    $groups = $result.Steps | Where-Object { $_.Step -eq 'Groups' }
                    $groups.Status | Should-Be 'Failed'
                    $groups.Error | Should-MatchString 'Graph said no'
                }
            }

            It 'reports the total across the steps that succeeded' {
                InModuleScope TestEnvironment {
                    Mock New-EntraGroup { throw 'Graph said no' }

                    $result = New-EntraEnvironment -PassThru -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                    # Fourteen steps returning one object each, less the one that failed.
                    $result.TotalCount | Should-Be 13
                }
            }
        }

        Context 'A step that writes errors' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Two devices refused and one created, as New-EntraDevice reports a refusal.
                    Mock New-EntraDevice {
                        $script:StepOrder.Add('Devices')
                        Write-Error "Could not create device 'd2': Graph said no"
                        [PSCustomObject]@{ Key = 'd1' }
                        # The id as a step's error has it, with the name of the command behind it.
                        $errorId = 'EntraTestRefusal,New-EntraDevice'
                        Write-Error "Could not create device 'd3': Graph said no" -ErrorId $errorId
                    }
                }
            }

            It 'calls the step failed, keeps what it created, and records every error' {
                InModuleScope TestEnvironment {
                    $result = New-EntraEnvironment -PassThru -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                    $devices = @($result.Steps | Where-Object { $_.Step -eq 'Devices' })
                    $devices | Should-BeCollection -Count 1
                    $devices[0].Status | Should-Be 'Failed'
                    $devices[0].Count | Should-Be 1
                    @($devices[0].Errors) | Should-BeCollection -Count 2
                    $devices[0].Error | Should-BeLikeString "*'d2'*"
                    # In the order of Errors, without the command that wrote each.
                    @($devices[0].ErrorId) | Should-BeCollection -Count 2
                    $devices[0].ErrorId[1] | Should-Be 'EntraTestRefusal'
                    @($script:StepOrder) | Should-ContainCollection @('Containment')
                }
            }

            It 'passes the errors on and names the step in the closing warning' {
                InModuleScope TestEnvironment {
                    $output = @(New-EntraEnvironment -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors | Should-BeCollection -Count 2
                    $closing = @($warnings | Where-Object { "$_" -like '*step(s) failed*' })
                    $closing | Should-BeCollection -Count 1
                    "$($closing[0])" | Should-BeLikeString '*Devices (2 error(s))*'
                }
            }

            It 'runs every step under -ErrorAction Stop and stops only once they have run' {
                # Stopping at the first refused device would leave a half-seeded tenant.
                InModuleScope TestEnvironment {
                    { New-EntraEnvironment -ErrorAction Stop -WarningAction SilentlyContinue } |
                        Should-Throw -ExceptionMessage "*'d2'*"
                    @($script:StepOrder) | Should-ContainCollection @('Devices', 'Containment')
                }
            }
        }

        Context 'A step that writes an error and then throws' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock New-EntraDevice {
                        $script:StepOrder.Add('Devices')
                        Write-Error "Could not create device 'd1': Graph said no"
                        [PSCustomObject]@{ Key = 'd2' }
                        throw 'The device seed file went missing'
                    }
                }
            }

            It 'keeps the object and the error it wrote before it threw' {
                InModuleScope TestEnvironment {
                    $result = New-EntraEnvironment -PassThru -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                    $devices = @($result.Steps | Where-Object { $_.Step -eq 'Devices' })
                    $devices | Should-BeCollection -Count 1
                    $devices[0].Status | Should-Be 'Failed'
                    $devices[0].Count | Should-Be 1
                    $devices[0].Items[0].Key | Should-Be 'd2'
                    @($devices[0].Errors) | Should-BeCollection -Count 2
                    $devices[0].Errors[0] | Should-BeLikeString "*'d1'*"
                    $devices[0].Errors[1] | Should-BeLikeString '*seed file went missing*'
                    $devices[0].Error | Should-BeLikeString "*'d1'*"
                }
            }

            It 'passes on the error it wrote and the error it threw, in that order' {
                InModuleScope TestEnvironment {
                    $output = @(New-EntraEnvironment -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors | Should-BeCollection -Count 2
                    "$($errors[0])" | Should-BeLikeString "*'d1'*"
                    "$($errors[1])" | Should-BeLikeString '*seed file went missing*'
                    $closing = @($warnings | Where-Object { "$_" -like '*step(s) failed*' })
                    "$($closing[0])" | Should-BeLikeString '*Devices (2 error(s))*'
                }
            }

            It 'writes the result before the errors, so a pipeline has it when -ErrorAction Stop ends the command' {
                InModuleScope TestEnvironment {
                    $received = [System.Collections.Generic.List[object]]::new()

                    {
                        New-EntraEnvironment -PassThru -ErrorAction Stop -WarningAction SilentlyContinue |
                            ForEach-Object { $received.Add($_) }
                    } | Should-Throw -ExceptionMessage "*'d1'*"

                    $received | Should-BeCollection -Count 1
                    $received[0] | Should-HaveType 'EntraEnvironmentResult'
                    $devices = @($received[0].Steps | Where-Object { $_.Step -eq 'Devices' })
                    $devices | Should-BeCollection -Count 1
                    $devices[0].Status | Should-Be 'Failed'
                    @($devices[0].Errors) | Should-BeCollection -Count 2
                }
            }

            It 'fills -OutVariable with the result when -ErrorAction Stop ends the command, and leaves an assigned variable as it was' {
                InModuleScope TestEnvironment {
                    $assigned = 'the previous run'

                    $kept = $null
                    $caught = $null
                    try {
                        $assigned = New-EntraEnvironment -PassThru -ErrorAction Stop -OutVariable kept -WarningAction SilentlyContinue
                    } catch {
                        $caught = $_
                    }

                    "$caught" | Should-BeLikeString "*'d1'*"
                    $assigned | Should-Be 'the previous run'
                    @($kept) | Should-BeCollection -Count 1
                    $kept[0] | Should-HaveType 'EntraEnvironmentResult'
                    @($kept[0].Steps | Where-Object { $_.Status -eq 'Failed' }) | Should-BeCollection -Count 1
                }
            }

            It 'gives the result to a pipeline through the dispatcher too, before -ErrorAction Stop ends it' {
                # New-EntraEnvironment is not exported: every user reaches it through
                # New-TestEnvironment, which has to write what it is given as it arrives. A
                # dispatcher that collected the output first would lose the result again.
                InModuleScope TestEnvironment {
                    $savedProvider = $script:ActiveProvider
                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        $script:ActiveProvider = 'Entra'
                        {
                            New-TestEnvironment -PassThru -ErrorAction Stop -WarningAction SilentlyContinue |
                                ForEach-Object { $received.Add($_) }
                        } | Should-Throw -ExceptionMessage "*'d1'*"
                    } finally {
                        $script:ActiveProvider = $savedProvider
                    }

                    $received | Should-BeCollection -Count 1
                    $received[0] | Should-HaveType 'EntraEnvironmentResult'
                    @($received[0].Steps | Where-Object { $_.Step -eq 'Devices' -and $_.Status -eq 'Failed' }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'writes the result first and then each error under -ErrorAction Continue' {
                InModuleScope TestEnvironment {
                    $output = @(New-EntraEnvironment -PassThru -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                    $output | Should-BeCollection -Count 3
                    $output[0] | Should-HaveType 'EntraEnvironmentResult'
                    $output[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                    $output[2] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                    @($output[0].Steps | Where-Object { $_.Status -eq 'Failed' }) | Should-BeCollection -Count 1
                }
            }

            It 'ends the command under -ErrorAction Stop, and only after the last step has run' {
                InModuleScope TestEnvironment {
                    { New-EntraEnvironment -ErrorAction Stop -WarningAction SilentlyContinue } |
                        Should-Throw -ExceptionMessage "*'d1'*"
                    $script:StepOrder.IndexOf('Devices') | Should-BeLessThan $script:StepOrder.IndexOf('Containment')
                    $script:StepOrder.IndexOf('Containment') | Should-Be ($script:StepOrder.Count - 1)
                }
            }

            It 'ends the command under -ErrorAction Stop for a step that only threw' {
                # A step that ends in a terminating error, as Set-EntraLicense does for a SKU
                # with no free units, is a failure the caller asked to be stopped for.
                InModuleScope TestEnvironment {
                    Mock Set-EntraLicense { $script:StepOrder.Add('Licenses'); throw 'SKU has no free units' }
                    Mock New-EntraDevice { $script:StepOrder.Add('Devices'); @([PSCustomObject]@{ Key = 'd' }) }

                    { New-EntraEnvironment -ErrorAction Stop -WarningAction SilentlyContinue } |
                        Should-Throw -ExceptionMessage '*no free units*'
                    @($script:StepOrder) | Should-ContainCollection @('Devices', 'Containment')
                }
            }
        }

        Context 'A step that only warns' {

            It 'still calls the step completed' {
                # A tenant with no free licence warns, and that is not a failure.
                InModuleScope TestEnvironment {
                    Mock Set-EntraLicense {
                        $script:StepOrder.Add('Licenses')
                        Write-Warning 'No subscribed SKU has a free unit, so no licence can be assigned.'
                    }

                    $result = New-EntraEnvironment -PassThru -WarningAction SilentlyContinue

                    $licences = @($result.Steps | Where-Object { $_.Step -eq 'Licenses' })
                    $licences[0].Status | Should-Be 'Completed'
                    @($licences[0].Errors) | Should-BeCollection -Count 0
                    @($result.Steps | Where-Object { $_.Status -eq 'Failed' }) | Should-BeCollection -Count 0
                }
            }
        }
    }
}


<#
    The same judgement with two step functions left real, because a mocked step cannot show
    that the -ErrorAction Continue each step is called with governs the step itself, or that
    -WhatIf reaches it. New-EntraDevice is the step whose refusals started this, and
    Update-EntraContainment is the one that reported a placement nobody attempted. Graph is
    mocked at Invoke-EntraBatch and Invoke-EntraRequest, below both.
#>
Describe 'New-EntraEnvironment with real step functions' -Tag 'Unit' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            Mock New-EntraAdministrativeUnit { @([PSCustomObject]@{ Key = 'au' }) }
            Mock New-EntraUser { @([PSCustomObject]@{ Key = 'u' }) }
            Mock New-EntraGroup { @([PSCustomObject]@{ Key = 'g' }) }
            Mock New-EntraGuestUser { @([PSCustomObject]@{ Key = 'gu' }) }
            Mock Set-EntraLicense { @([PSCustomObject]@{ Target = 'l' }) }
            Mock New-EntraApplication { @([PSCustomObject]@{ Key = 'a' }) }
            Mock New-EntraNamedLocation { @([PSCustomObject]@{ Key = 'n' }) }
            Mock New-EntraConditionalAccessPolicy { @([PSCustomObject]@{ Key = 'p' }) }
            Mock New-EntraDirectoryExtension { @([PSCustomObject]@{ Key = 'x' }) }
            Mock New-EntraDirectoryRole { @([PSCustomObject]@{ Key = 'r' }) }
            Mock New-EntraRoleEligibility { @([PSCustomObject]@{ Key = 'e' }) }
            Mock New-EntraAuthenticationStrength { @([PSCustomObject]@{ Key = 's' }) }

            Mock Write-TestProgress { }
            Mock Get-EntraSeedData {
                foreach ($key in 'd1', 'd2', 'd3') {
                    [PSCustomObject]@{
                        Key = $key; DisplayName = "Device $key"; OperatingSystem = 'Windows'
                        OperatingSystemVersion = '10.0.26100'; IsCompliant = 'TRUE'; IsManaged = 'TRUE'
                        AccountEnabled = 'TRUE'; RegisteredOwner = "o$key"; Tier = 'Core'; Purpose = 'x'
                    }
                }
            }

            # The devices exist, because the module cannot create one, and the seeded users that
            # own them sit outside their unit, so the containment step has placements to make.
            Mock Get-EntraSeededObject {
                switch ($Type) {
                    'AdministrativeUnits' {
                        [PSCustomObject]@{ id = 'au-users'; displayName = 'ENTRALAB-Users' }
                        [PSCustomObject]@{ id = 'au-devices'; displayName = 'ENTRALAB-Devices' }
                    }
                    'Users' {
                        foreach ($key in 'd1', 'd2', 'd3') {
                            [PSCustomObject]@{ id = "user-o$key"; userPrincipalName = "ENTRALAB-o$key@contoso.onmicrosoft.com" }
                        }
                    }
                    'Devices' {
                        foreach ($key in 'd1', 'd2', 'd3') {
                            [PSCustomObject]@{ id = "id-$key"; displayName = "ENTRALAB-Device $key" }
                        }
                    }
                }
            }
            Mock Invoke-EntraRequest { }

            # Graph refuses the owners of the first two devices and sets the third's; every
            # placement succeeds.
            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    $refused = $item.Url -like '*/registeredOwners/*' -and $item.Reference -ne 'd3'
                    [PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $item.Reference
                        Success = -not $refused
                        Status = if ($refused) { 403 } else { 201 }
                        Body = if ($refused) { $null } else { [PSCustomObject]@{ id = "id-$($item.Reference)" } }
                        Error = if ($refused) { 'Authorization_RequestDenied' } else { $null }
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'leaves no step failed and writes no error under -WhatIf' {
            # The seeded user outside its unit is a placement -WhatIf declines, not one that failed.
            InModuleScope TestEnvironment {
                $output = @(New-EntraEnvironment -WhatIf -PassThru -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $result | Should-BeCollection -Count 1
                $result[0].Steps | Should-BeCollection -Count 14
                @($result[0].Steps | Where-Object { $_.Status -ne 'Completed' }) | Should-BeCollection -Count 0
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'counts the errors a real step writes, whatever -ErrorAction the caller passed' {
            InModuleScope TestEnvironment {
                $result = New-EntraEnvironment -PassThru -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                $devices = @($result.Steps | Where-Object { $_.Step -eq 'Devices' })
                $devices[0].Status | Should-Be 'Failed'
                $devices[0].Count | Should-Be 3
                @($devices[0].Errors) | Should-BeCollection -Count 1
                $devices[0].Errors[0] | Should-Be '2 device owner(s) could not be set. First error: Authorization_RequestDenied'
                ($result.Steps | Where-Object { $_.Step -eq 'Containment' }).Status | Should-Be 'Completed'
            }
        }

        It 'lets a real step finish under -ErrorAction Stop, and stops once the last step has run' {
            # Under the caller's Stop the step's refusal would end it, and the run with it. It
            # goes on to place the devices, and containment still runs.
            InModuleScope TestEnvironment {
                { New-EntraEnvironment -ErrorAction Stop -WarningAction SilentlyContinue } |
                    Should-Throw -ExceptionMessage '2 device owner(s) could not be set. First error: Authorization_RequestDenied'

                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    $Activity -eq 'Placing devices in their administrative unit'
                }
                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    $Activity -eq 'Placing Users in ENTRALAB-Users'
                }
            }
        }
    }
}
