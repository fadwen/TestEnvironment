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
