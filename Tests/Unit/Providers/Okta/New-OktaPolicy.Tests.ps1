#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Policies are the only seeded object that changes how people sign in, so the tests here are
    weighted towards what happens when something does not resolve rather than towards the happy
    path.

    The one that matters most: an Okta policy with no group condition applies to the WHOLE ORG.
    So a group lookup that quietly fails must not fall through to creating an unscoped policy -
    that is how a lab seeding script locks real people out of a shared tenant.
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
    # The variables these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @('Listed', 'Seeded')
    }
}


Describe 'New-OktaPolicy' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-1.okta.com'
                    AuthorizationHeader = 'SSWS test'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    SeedMarker = '[OKTALAB-seed]'
                    SeedTag = 'OKTALAB-seed'
                }
            }

            Mock Get-OktaSeededGroup {
                $groupRows = Import-Csv -Path (Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv') -Encoding UTF8
                @($groupRows | ForEach-Object {
                        [PSCustomObject]@{
                            id = "00g$($_.Name)"
                            type = 'OKTA_GROUP'
                            profile = [PSCustomObject]@{
                                name = "OKTALAB-$($_.DisplayName)"
                                description = 'x [seed:OKTALAB]'
                            }
                        }
                    })
            }

            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/zones') {
                    return @([PSCustomObject]@{
                            id = 'nzo1'; name = 'OKTALAB-Corporate-Egress'; usage = 'POLICY'
                            gateways = @(@{ value = '198.51.100.0/24' }, @{ value = '203.0.113.0/24' })
                        })
                }
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/policies') { return @() }
                if ($Method -eq 'GET' -and $Path -like '*/rules') { return @() }
                if ($Method -eq 'POST' -and $Path -eq '/api/v1/policies') {
                    return [PSCustomObject]@{ id = "00p$($Body.name)"; name = $Body.name; priority = 1 }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every seeded policy' {
            InModuleScope TestEnvironment {
                $r = New-OktaPolicy -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaPolicyResult'
                @($r.Policies)[0] | Should-HaveType 'OktaPolicy'
                $r.CreatedPolicies | Should-Be 3
            }
        }

        It 'scopes every policy to at least one group' {
            # The safety property. An Okta policy without a group condition applies org-wide.
            InModuleScope TestEnvironment {
                $null = New-OktaPolicy -PassThru -Confirm:$false

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/policies' -and
                    @($Body.conditions.people.groups.include).Count -eq 0
                }
            }
        }

        It 'attaches the network zone to the rule that names one' {
            InModuleScope TestEnvironment {
                $null = New-OktaPolicy -PolicyName Admin-Session -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/rules' -and
                    $Body.conditions.network.connection -eq 'ZONE' -and
                    $Body.conditions.network.include -contains 'nzo1'
                }
            }
        }

        It 'falls back to ANYWHERE for a rule that names no zone' {
            InModuleScope TestEnvironment {
                $null = New-OktaPolicy -PolicyName Standard-Session -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/rules' -and
                    $Body.conditions.network.connection -eq 'ANYWHERE'
                }
            }
        }

        It 'sends password settings only for the password policy' {
            InModuleScope TestEnvironment {
                $null = New-OktaPolicy -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/policies' -and
                    $Body.type -eq 'PASSWORD' -and $Body.settings.password.complexity.minLength -eq 14
                }
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/policies' -and
                    $Body.type -eq 'OKTA_SIGN_ON' -and $Body.settings
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaPolicy -WhatIf

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/policies'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to create a policy when its groups do not resolve' {
            # Rather than creating an unscoped one that applies to everybody.
            InModuleScope TestEnvironment {
                Mock Get-OktaSeededGroup { @() }

                $r = New-OktaPolicy -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedPolicies | Should-Be 0
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/policies'
                }
                (@($r.Errors) -join ' ') | Should-MatchString 'whole org'
            }
        }

        It 'names in the result the groups a policy is scoped to, when it <State>' -ForEach @(
            @{ State = 'is created without the group that does not exist' }
            @{ State = 'existed and is reused as it is' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ IsReused = $State -like 'existed*' } {
                param($IsReused)
                # No policy of the seed names two groups, so the data here is a copy in which one does.
                $keys = 'App-Admins', 'All-Employees'
                $source = Get-OktaDataPath
                $null = New-Item -Path 'TestDrive:\okta' -ItemType Directory -Force
                Get-ChildItem -LiteralPath $source -Filter '*.csv' |
                    Copy-Item -Destination 'TestDrive:\okta' -Force
                $policyFile = Join-Path -Path $source -ChildPath 'OktaPolicies.csv'
                $row = Import-Csv -LiteralPath $policyFile -Encoding UTF8 | Select-Object -First 1
                $row.Groups = $keys -join ';'
                $row | Export-Csv -LiteralPath 'TestDrive:\okta\OktaPolicies.csv' -Encoding UTF8
                $groupFile = Join-Path -Path $source -ChildPath 'OktaGroups.csv'
                Mock Get-OktaDataPath { 'TestDrive:\okta' }
                $script:Seeded = @(
                    foreach ($group in (Import-Csv -LiteralPath $groupFile -Encoding UTF8)) {
                        if (-not $IsReused -and $group.Name -eq $keys[1]) { continue }
                        [PSCustomObject]@{
                            id = "00g$($group.Name)"
                            profile = [PSCustomObject]@{ name = "OKTALAB-$($group.DisplayName)" }
                        }
                    }
                )
                Mock Get-OktaSeededGroup { $script:Seeded }
                $script:Listed = @(
                    if ($IsReused) {
                        $groups = [PSCustomObject]@{ include = @("00g$($keys[1])", '00gForeign') }
                        $people = [PSCustomObject]@{ groups = $groups }
                        [PSCustomObject]@{
                            id = '00pOld'
                            name = "OKTALAB-$($row.Name)"
                            description = 'x [OKTALAB-seed]'
                            priority = 1
                            conditions = [PSCustomObject]@{ people = $people }
                        }
                    }
                )
                $isListing = { $Method -eq 'GET' -and $Path -eq '/api/v1/policies' }
                Mock Invoke-OktaRequest -ParameterFilter $isListing -MockWith { $script:Listed }

                $runArgs = @{ PolicyName = $row.Name; PassThru = $true; Confirm = $false }
                $r = New-OktaPolicy @runArgs -WarningAction SilentlyContinue

                $r.Policies | Should-BeCollection -Count 1
                if ($IsReused) {
                    $r.ExistingPolicies | Should-Be 1
                    $r.Policies[0].Groups | Should-BeCollection @($keys[1], '00gForeign')
                } else {
                    $r.CreatedPolicies | Should-Be 1
                    $r.Policies[0].Groups | Should-BeCollection @($keys | Where-Object { $_ -ne $keys[1] })
                }
            }
        }

        It 'says that a group is there and not proved, and creates no policy for it' {
            InModuleScope TestEnvironment {
                Mock Get-OktaSeededGroup { $UnprovenName.Add('OKTALAB-Application Administrators') }

                $runArgs = @{ PolicyName = 'Admin-Session'; PassThru = $true; Confirm = $false }
                $r = New-OktaPolicy @runArgs -WarningAction SilentlyContinue

                @($r.Errors) | Should-BeCollection -Count 2
                $r.Errors[0] | Should-Be ("Policy 'OKTALAB-Admin-Session' scopes to group 'App-Admins', which is " +
                    "there as 'OKTALAB-Application Administrators' but is not proved to be the seed's. Delete it " +
                    'by hand if it is, and run New-OktaGroup. Skipped.')
                $r.CreatedPolicies | Should-Be 0
            }
        }

        It 'says that the zone of a rule is there and not proved' {
            InModuleScope TestEnvironment {
                Mock Get-OktaSeededObject { $UnprovenName.Add('OKTALAB-Corporate-Egress') }

                $runArgs = @{ PolicyName = 'Admin-Session'; PassThru = $true; Confirm = $false }
                $r = New-OktaPolicy @runArgs -WarningAction SilentlyContinue

                @($r.Errors) | Should-BeCollection @(
                    "Policy 'OKTALAB-Admin-Session' rule references seeded zone 'Corporate-Egress', which is " +
                    "there as 'OKTALAB-Corporate-Egress' but is not proved to be the seed's. Delete it by hand " +
                    'if it is, and run New-OktaNetworkZone. The rule was created for ANYWHERE instead.')
                $r.RulesCreated | Should-Be 1
            }
        }

        It 'still creates the rule when the named zone is missing, and says so' {
            # A missing zone should not cost you the policy; it should cost you the restriction,
            # loudly. Silently creating an ALLOW-from-anywhere rule that was meant to be
            # zone-restricted is the dangerous version of this.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/zones') { return @() }
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/policies') { return @() }
                    if ($Method -eq 'GET' -and $Path -like '*/rules') { return @() }
                    if ($Method -eq 'POST' -and $Path -eq '/api/v1/policies') {
                        return [PSCustomObject]@{ id = '00pX'; name = $Body.name; priority = 1 }
                    }
                    return $null
                }

                $r = New-OktaPolicy -PolicyName Admin-Session -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.RulesCreated | Should-Be 1
                (@($r.Errors) -join ' ') | Should-MatchString 'does not exist'
            }
        }

        Context 'A name that belongs to somebody else' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-OktaConnection {
                        @{
                            OrgUrl = 'https://trial-1.okta.com'; Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]'
                        }
                    }
                    Mock Get-OktaSeededGroup {
                        $groupFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv'
                        foreach ($row in (Import-Csv -LiteralPath $groupFile -Encoding UTF8)) {
                            [PSCustomObject]@{
                                id = "g-$($row.Name)"
                                profile = [PSCustomObject]@{ name = "ZZ-TEST-$($row.DisplayName)" }
                            }
                        }
                    }
                    Mock Invoke-OktaPendingCleanupRequest { }
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET') {
                            return [PSCustomObject]@{ id = 'x1'; name = 'ZZ-TEST-Standard-Session' }
                        }
                    }
                }
            }

            It 'leaves an object of somebody else as it is and says so' {
                # Select-OktaSeededObject refuses the name. Reusing the object would make it
                # teardown's to delete, and its rule would be overwritten.
                InModuleScope TestEnvironment {
                    $stepArgs = @{ PolicyName = 'Standard-Session'; PassThru = $true; Confirm = $false }
                    $output = @(New-OktaPolicy @stepArgs -ErrorAction Continue 2>&1)
                    $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                    $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                    Should-NotInvoke Invoke-OktaPendingCleanupRequest
                    $failures | Should-BeCollection -Count 1
                    $failures[0].ToString() |
                        Should-BeLikeString "*'ZZ-TEST-Standard-Session'*was not created by the seed*"
                    $result | Should-BeCollection -Count 1
                    @($result[0].Errors) | Should-BeCollection -Count 1
                }
            }
        }
    }
}
