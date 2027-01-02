#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A policy governs nothing until a binding attaches it to a target, and the target is the
    application's policy-binding UUID rather than the pk everything else uses. Bind to the
    wrong identifier and the policy is created, reported, and enforces nothing. These tests
    pin the target, the placeholder substitution that lets an expression name a seeded group,
    and that a re-run does not stack a second binding on the first. The typed policies -
    password, reputation, GeoIP, event matcher - each go to their own endpoint with their
    settings typed the way the API demands, and a policy with no target is created unbound
    without that being an error.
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
            'BindingBodies', 'PolicyBodies', 'PolicyPaths', 'TestExisting', 'TestBoundTo'
        )
    }
}


Describe 'New-AuthentikPolicy' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Applications') {
                    return @(
                        [PSCustomObject]@{ slug = 'zz-test-payroll'; pbm_uuid = 'pbm-payroll' }
                        [PSCustomObject]@{ slug = 'zz-test-expenses'; pbm_uuid = 'pbm-expenses' }
                        [PSCustomObject]@{ slug = 'zz-test-intranet'; pbm_uuid = 'pbm-intranet' }
                    )
                }
                @()
            }

            $script:PolicyBodies = [System.Collections.Generic.List[object]]::new()
            $script:PolicyPaths = [System.Collections.Generic.List[string]]::new()
            $script:BindingBodies = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'GET' -and $Path -eq '/policies/bindings/') { return @() }
                if ($Method -eq 'POST' -and $Path -like '/policies/*/' -and $Path -ne '/policies/bindings/') {
                    $script:PolicyBodies.Add($Body)
                    $script:PolicyPaths.Add($Path)
                    return [PSCustomObject]@{ pk = "pol-$($script:PolicyBodies.Count)"; name = $Body.name }
                }
                if ($Method -eq 'POST' -and $Path -eq '/policies/bindings/') { $script:BindingBodies.Add($Body); return [PSCustomObject]@{ pk = 'b' } }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every policy and binds the targeted ones to the application by its policy-binding UUID' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikPolicy -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikPolicyResult'
                @($r.Policies) | Should-All { $_ | Should-HaveType 'AuthentikPolicy' }

                $r.CreatedPolicies | Should-Be 7
                $r.BindingsCreated | Should-Be 5
                $r.Errors | Should-BeCollection -Count 0
                @($script:BindingBodies | Where-Object { $_.target -notlike 'pbm-*' }) | Should-BeCollection -Count 0
                ($script:BindingBodies | Where-Object { $_.policy -eq 'pol-1' }).target | Should-Be 'pbm-payroll'
            }
        }

        It 'sends each typed policy to its own endpoint with its settings typed' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikPolicy -PolicyName 'Strong Password', 'Reputation Guard', 'Allowed Countries', 'Login Failures' -Confirm:$false

                $script:PolicyPaths | Should-BeCollection @('/policies/password/', '/policies/reputation/', '/policies/geoip/', '/policies/event_matcher/')

                $password = $script:PolicyBodies[0]
                $password.length_min | Should-Be 12
                ($password.length_min -is [int]) | Should-BeTrue
                $password.check_zxcvbn | Should-BeTrue
                $password.error_message | Should-MatchString ','
                $password.ContainsKey('expression') | Should-BeFalse

                $script:PolicyBodies[1].threshold | Should-Be -5
                @($script:PolicyBodies[2].countries) | Should-BeCollection @('US', 'GB', 'DE', 'CH', 'ES', 'JP')
                $script:PolicyBodies[3].action | Should-Be 'login_failed'
            }
        }

        It 'creates a policy with no target unbound, and that is not an error' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikPolicy -PolicyName 'Strong Password', 'Login Failures' -PassThru -Confirm:$false

                $r.BindingsCreated | Should-Be 0
                $r.Errors | Should-BeCollection -Count 0
                @($r.Policies | Where-Object -Property Bound) | Should-BeCollection -Count 0
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Path -eq '/policies/bindings/' }
            }
        }

        It 'updates an existing policy at the endpoint its own type owns' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Policies') { return @([PSCustomObject]@{ pk = 'pol-geo'; name = 'ZZ-TEST-Allowed Countries'; meta_model_name = 'authentik_policies_geoip.geoippolicy' }) }
                    @()
                }
                Mock Invoke-AuthentikRequest { if ($Method -eq 'PATCH') { return [PSCustomObject]@{ pk = 'pol-geo' } }; return @() }

                $r = New-AuthentikPolicy -PolicyName 'Allowed Countries' -SkipBinding -PassThru -Confirm:$false

                $r.UpdatedPolicies | Should-Be 1
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Path -eq '/policies/geoip/pol-geo/' }
            }
        }

        It 'substitutes the prefix into an expression that names a seeded group' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikPolicy -PolicyName 'Finance Only' -Confirm:$false
                $script:PolicyBodies[0].expression | Should-MatchString 'name="ZZ-TEST-Department Finance"'
                $script:PolicyBodies[0].expression | Should-NotMatchString '\{prefix\}'
            }
        }

        It 'turns the literal line break in the CSV into a real one' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikPolicy -PolicyName 'Business Hours' -Confirm:$false
                $script:PolicyBodies[0].expression | Should-MatchString "import datetime`nreturn"
            }
        }

        It 'binds the business-hours policy disabled' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikPolicy -PolicyName 'Business Hours' -Confirm:$false
                $script:BindingBodies[0].enabled | Should-BeFalse
                $script:BindingBodies[0].target | Should-Be 'pbm-expenses'
            }
        }

        It 'does not stack a second binding on a re-run' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/policies/bindings/') { return @([PSCustomObject]@{ pk = 'existing' }) }
                    if ($Method -eq 'POST' -and $Path -eq '/policies/expression/') { return [PSCustomObject]@{ pk = 'pol-1' } }
                    if ($Method -eq 'POST' -and $Path -eq '/policies/bindings/') { $script:BindingBodies.Add($Body) }
                    return $null
                }

                $r = New-AuthentikPolicy -PolicyName 'Deny Contractors' -PassThru -Confirm:$false

                $r.BindingsCreated | Should-Be 0
                $r.Policies[0].Bound | Should-BeTrue
            }
        }

        It 'creates no bindings under -SkipBinding' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikPolicy -SkipBinding -PassThru -Confirm:$false
                $r.BindingsCreated | Should-Be 0
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Path -eq '/policies/bindings/' }
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to turn an existing policy into a different type' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Policies') { return @([PSCustomObject]@{ pk = 'pol-x'; name = 'ZZ-TEST-Allowed Countries'; meta_model_name = 'authentik_policies_expression.expressionpolicy' }) }
                    @()
                }

                $r = New-AuthentikPolicy -PolicyName 'Allowed Countries' -SkipBinding -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                $r.UpdatedPolicies | Should-Be 0
                @($r.Errors).Count | Should-Be 1
                $r.Errors[0] | Should-MatchString 'Expression policy'
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -in 'PATCH', 'POST' }
            }
        }

        It 'reports a missing target, and that a policy bound to <BoundTo> object(s) <Outcome>' -ForEach @(
            @{ BoundTo = 0; Existing = @(); Bound = $false; Outcome = 'is not bound to anything.' }
            @{
                BoundTo = 1
                Existing = [PSCustomObject]@{
                    pk = 'pol-1'
                    name = 'ZZ-TEST-Deny Contractors'
                    meta_model_name = 'authentik_policies_expression.expressionpolicy'
                }
                Bound = $true
                Outcome = 'keeps the bindings it had.'
            }
        ) {
            $caseArgs = @{ BoundTo = $BoundTo; Existing = $Existing; Bound = $Bound; Outcome = $Outcome }
            InModuleScope TestEnvironment -Parameters $caseArgs {
                param($BoundTo, $Existing, $Bound, $Outcome)
                $script:TestExisting = $Existing
                $script:TestBoundTo = $BoundTo
                Mock Get-AuthentikSeededObject { if ($Type -eq 'Policies') { $script:TestExisting } }
                Mock Invoke-AuthentikRequest { [PSCustomObject]@{ pk = 'pol-1'; bound_to = $script:TestBoundTo } }

                $policyArgs = @{ PolicyName = 'Deny Contractors'; PassThru = $true; Confirm = $false }
                $r = New-AuthentikPolicy @policyArgs -WarningAction SilentlyContinue

                $r.BindingsCreated | Should-Be 0
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString ("*'zz-test-payroll', which does not exist, or is not one " +
                    "the seed may use. It $Outcome")
                $r.Policies | Should-BeCollection -Count 1
                $r.Policies[0].Bound | Should-Be $Bound
            }
        }

        It 'keeps a policy in the result when its binding is refused after the <Action>' -ForEach @(
            @{ Action = 'create'; Existing = @() }
            @{
                Action = 'update'
                Existing = [PSCustomObject]@{
                    pk = 'pol-1'
                    name = 'ZZ-TEST-Deny Contractors'
                    meta_model_name = 'authentik_policies_expression.expressionpolicy'
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Action = $Action; Existing = $Existing } {
                param($Action, $Existing)
                $script:TestExisting = $Existing
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Policies') { return $script:TestExisting }
                    [PSCustomObject]@{ slug = 'zz-test-payroll'; pbm_uuid = 'pbm-payroll' }
                }
                Mock Invoke-AuthentikRequest {
                    if ($Path -ne '/policies/bindings/') { return [PSCustomObject]@{ pk = 'pol-1'; bound_to = 0 } }
                    if ($Method -eq 'POST') { throw 'HTTP 400' }
                }

                $policyArgs = @{ PolicyName = 'Deny Contractors'; PassThru = $true; Confirm = $false }
                $output = New-AuthentikPolicy @policyArgs -ErrorAction Continue 2>&1
                $written = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $r = $output | Where-Object { $_.PSObject.TypeNames[0] -eq 'AuthentikPolicyResult' }

                $written | Should-BeCollection -Count 1
                $r.Errors | Should-BeCollection -Count 1
                $expected = "Policy 'ZZ-TEST-Deny Contractors' was ${Action}d, but could not be bound to " +
                "'zz-test-payroll': HTTP 400"
                $r.Errors[0] | Should-Be $expected
                $r.CreatedPolicies + $r.UpdatedPolicies | Should-Be 1
                $r.Policies | Should-BeCollection -Count 1
                $r.Policies[0].Bound | Should-BeFalse
                $r.Policies[0].Target | Should-BeNull
            }
        }

        It 'says of a refused <Action> that the policy was not <Action>d' -ForEach @(
            @{ Action = 'create'; Existing = @() }
            @{
                Action = 'update'
                Existing = [PSCustomObject]@{
                    pk = 'pol-1'
                    name = 'ZZ-TEST-Deny Contractors'
                    meta_model_name = 'authentik_policies_expression.expressionpolicy'
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Action = $Action; Existing = $Existing } {
                param($Action, $Existing)
                $script:TestExisting = $Existing
                Mock Get-AuthentikSeededObject { if ($Type -eq 'Policies') { $script:TestExisting } }
                Mock Invoke-AuthentikRequest { throw 'HTTP 400' }

                $policyArgs = @{ PolicyName = 'Deny Contractors'; PassThru = $true; Confirm = $false }
                $output = New-AuthentikPolicy @policyArgs -ErrorAction Continue 2>&1
                $r = $output | Where-Object { $_.PSObject.TypeNames[0] -eq 'AuthentikPolicyResult' }

                $r.Errors | Should-BeCollection @("Failed to $Action policy 'ZZ-TEST-Deny Contractors': HTTP 400")
                $r.Policies | Should-BeCollection -Count 0
            }
        }
    }
}
