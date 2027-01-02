#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The orchestrator's job is ordering and honesty. Groups must exist before users join them,
    host groups before hosts join them, and the directory before every access layer that
    names it, so the order is asserted rather than assumed. And a step that returned an
    object full of errors has not succeeded, whatever the absence of an exception suggests,
    so the failure count is asserted against the Errors property. The backstop mock is the
    reason this suite can never reach a realm: a step added later and left unmocked throws
    rather than calling out.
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
            'StepOrder'
        )
    }
}


Describe 'New-FreeIPAEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Test-FreeIPAPrerequisite { $true }

            $script:StepOrder = [System.Collections.Generic.List[string]]::new()
            Mock New-FreeIPAGroup { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ CreatedGroups = 102; UpdatedGroups = 0; NestingsApplied = 40; Errors = @() } }
            Mock New-FreeIPAIdentityProvider { $script:StepOrder.Add('IdentityProviders'); [PSCustomObject]@{ CreatedProxies = 2; CreatedIdps = 2; Errors = @() } }
            Mock New-FreeIPAUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ CreatedUsers = 333; UpdatedUsers = 0; MembershipsApplied = 100; Errors = @() } }
            Mock New-FreeIPAHostgroup { $script:StepOrder.Add('Hostgroups'); [PSCustomObject]@{ CreatedHostgroups = 30; UpdatedHostgroups = 0; NestingsApplied = 8; Errors = @() } }
            Mock New-FreeIPADnsZone { $script:StepOrder.Add('Dns'); [PSCustomObject]@{ DnsEnabled = $true; ZonesCreated = 2; RecordsCreated = 11; Errors = @() } }
            Mock New-FreeIPAHost { $script:StepOrder.Add('Hosts'); [PSCustomObject]@{ CreatedHosts = 413; UpdatedHosts = 0; MembershipsApplied = 30; Errors = @() } }
            Mock New-FreeIPANetgroup { $script:StepOrder.Add('Netgroups'); [PSCustomObject]@{ CreatedNetgroups = 4; MembershipsApplied = 6; Errors = @() } }
            Mock New-FreeIPAHbacRule { $script:StepOrder.Add('HbacRules'); [PSCustomObject]@{ CreatedRules = 7; ServicesCreated = 3; ServiceGroupsCreated = 3; Errors = @() } }
            Mock New-FreeIPASudoRule { $script:StepOrder.Add('SudoRules'); [PSCustomObject]@{ CreatedRules = 7; CommandsCreated = 8; CommandsReused = 0; Errors = @() } }
            Mock New-FreeIPARole { $script:StepOrder.Add('Roles'); [PSCustomObject]@{ CreatedRoles = 4; PrivilegesCreated = 3; PermissionsCreated = 3; Errors = @() } }
            Mock New-FreeIPAPasswordPolicy { $script:StepOrder.Add('PasswordPolicies'); [PSCustomObject]@{ CreatedPolicies = 3; UpdatedPolicies = 0; Errors = @() } }
            Mock New-FreeIPAService { $script:StepOrder.Add('Services'); [PSCustomObject]@{ CreatedServices = 4; DelegationRulesCreated = 1; DelegationTargetsCreated = 2; Errors = @() } }
            Mock New-FreeIPAIdView { $script:StepOrder.Add('IdViews'); [PSCustomObject]@{ CreatedViews = 2; OverridesCreated = 4; HostsApplied = 1; Errors = @() } }
            Mock New-FreeIPAOtpToken { $script:StepOrder.Add('OtpTokens'); [PSCustomObject]@{ CreatedTokens = 4; UpdatedTokens = 0; Errors = @() } }
            Mock New-FreeIPAAutomemberRule { $script:StepOrder.Add('AutomemberRules'); [PSCustomObject]@{ CreatedRules = 5; ConditionsApplied = 6; EntriesRebuilt = 744; Errors = @() } }
            Mock New-FreeIPAAutomount { $script:StepOrder.Add('Automount'); [PSCustomObject]@{ LocationsCreated = 1; MapsCreated = 2; KeysCreated = 3; Errors = @() } }
            Mock New-FreeIPASelinuxUserMap { $script:StepOrder.Add('SelinuxUserMaps'); [PSCustomObject]@{ CreatedMaps = 3; MembershipsApplied = 4; Errors = @() } }
            Mock New-FreeIPACertMapRule { $script:StepOrder.Add('CertMapRules'); [PSCustomObject]@{ CreatedRules = 3; UpdatedRules = 0; Errors = @() } }
            Mock New-FreeIPACaAcl { $script:StepOrder.Add('CaAcls'); [PSCustomObject]@{ CreatedAcls = 4; MembershipsApplied = 8; Errors = @() } }
            Mock New-FreeIPACertificate { $script:StepOrder.Add('Certificates'); [PSCustomObject]@{ Issued = 10; Revoked = 3; Existing = 0; Errors = @() } }

            # The backstop. A step added later and not mocked here throws rather than reaching
            # whatever realm the developer is pointed at.
            Mock Invoke-FreeIPARequest { throw "A network call escaped the mocks: $Method" }
            Mock Send-FreeIPAHttpRequest { throw "A network call escaped the mocks: $Path" }
        }
    }

    Context 'Core Functionality' {

        It 'runs the steps in dependency order' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAEnvironment -Confirm:$false
                $script:StepOrder | Should-BeCollection @('Groups', 'IdentityProviders', 'Users', 'Hostgroups', 'Dns', 'Hosts', 'Netgroups', 'HbacRules', 'SudoRules', 'Roles', 'PasswordPolicies', 'Services', 'IdViews', 'OtpTokens', 'AutomemberRules', 'Automount', 'SelinuxUserMaps', 'CertMapRules', 'CaAcls', 'Certificates')
            }
        }

        It 'skips what it is told to and attempts the rest' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAEnvironment -Skip Hosts, Hostgroups, Dns, IdentityProviders, Services, IdViews, OtpTokens, AutomemberRules, Automount, SelinuxUserMaps, CertMapRules, CaAcls, Certificates -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAEnvironmentResult'
                $script:StepOrder | Should-BeCollection @('Groups', 'Users', 'Netgroups', 'HbacRules', 'SudoRules', 'Roles', 'PasswordPolicies')
                $r.Operations.Hosts.Attempted | Should-BeFalse
                $r.Summary.TotalOperations | Should-Be 7
                $r.Summary.SuccessfulOperations | Should-Be 7
            }
        }

        It 'forwards the account password and progress switch to the users step only' {
            InModuleScope TestEnvironment {
                $password = [System.Security.SecureString]::new()
                $null = New-FreeIPAEnvironment -AccountPassword $password -ShowProgress -Confirm:$false
                Should-Invoke New-FreeIPAUser -Times 1 -Exactly -ParameterFilter { $null -ne $AccountPassword -and $ShowProgress }
                Should-Invoke New-FreeIPAGroup -Times 1 -Exactly -ParameterFilter { $ShowProgress }
            }
        }
    }

    Context 'Error Handling' {

        It 'closes <Case>' -ForEach @(
            @{
                Case = 'a preview by saying that nothing was created'; Preview = $true; Refused = $false
                Said = 'This was a preview. Nothing was created.'
            }
            @{
                Case = 'a run with a failed step by counting it'; Preview = $false; Refused = $true
                Said = 'Test environment creation finished with 1 failed step(s).'
            }
            @{
                Case = 'a run without one as complete'; Preview = $false; Refused = $false
                Said = 'Test environment creation complete.'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preview = $Preview; Refused = $Refused; Said = $Said } {
                param($Preview, $Refused, $Said)
                if ($Refused) {
                    Mock New-FreeIPAUser { [PSCustomObject]@{ CreatedUsers = 0; UpdatedUsers = 0; Errors = @('refused') } }
                }

                $runArgs = @{ WhatIf = $Preview; Confirm = $false; WarningAction = 'SilentlyContinue' }
                $closing = $Said
                $null = New-FreeIPAEnvironment @runArgs -ErrorAction Continue 2>&1

                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Message -eq $closing }
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                    $Message -like 'Test environment creation *' -or $Message -like 'This was a preview*'
                }
            }
        }

        It 'counts a step that reported errors as failed, and a step that threw, and still runs the rest' {
            InModuleScope TestEnvironment {
                Mock New-FreeIPAUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ CreatedUsers = 300; UpdatedUsers = 0; MembershipsApplied = 0; Errors = @('Failed to create user ''x'': boom') } }
                Mock New-FreeIPAHostgroup { $script:StepOrder.Add('Hostgroups'); throw 'host groups exploded' }

                $r = New-FreeIPAEnvironment -PassThru -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                $script:StepOrder.Count | Should-Be 20
                $r.Summary.FailedOperations | Should-Be 2
                $r.Summary.SuccessfulOperations | Should-Be 18
                $r.Operations.Users.Success | Should-BeFalse
                $r.Operations.Hostgroups.Results | Should-Be 'Step Hostgroups failed: host groups exploded'
            }
        }

        It 'runs every step under <Preference>, and writes the result before the errors' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-FreeIPAGroup { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ Errors = @('one was refused') } }
                Mock New-FreeIPAUser { $script:StepOrder.Add('Users'); throw 'the listing was refused' }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    $seedArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
                    New-FreeIPAEnvironment @seedArgs -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $script:StepOrder.Count | Should-Be 20
                $received[0].Summary.FailedOperations | Should-Be 2
                $received[0].Operations.Users.Results | Should-Be 'Step Users failed: the listing was refused'
                $first = "Step Groups: one was refused"
                $second = "Step Users failed: the listing was refused"
                if ($Preference -eq 'Stop') {
                    $received | Should-BeCollection -Count 1
                    $caught.Exception.Message | Should-Be $first
                } else {
                    $caught | Should-BeNull
                    @($received | Select-Object -Skip 1 | ForEach-Object { $_.Exception.Message }) |
                        Should-BeCollection @($first, $second)
                }
            }
        }

        It 'refuses to start when the prerequisites are not met' {
            InModuleScope TestEnvironment {
                Mock Test-FreeIPAPrerequisite { $false }
                { New-FreeIPAEnvironment -Confirm:$false } | Should-Throw -ExceptionMessage '*Prerequisites not met*'
                $script:StepOrder.Count | Should-Be 0
            }
        }
    }
}
