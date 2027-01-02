#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A rule names its target by the CSV key, Okta knows that group by its prefixed display name,
    and the rule needs the id. Two translations, and a mistake in either produces a rule that is
    created successfully and never populates anything - which looks like a working environment
    until somebody counts members.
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

Describe 'New-OktaGroupRule' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-1.okta.com'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    SeedMarker = '[OktaEnvironment]'
                }
            }

            # The three rule-target groups exist, named the way Okta would know them.
            Mock Get-OktaSeededGroup {
                @('Automatic Contractors', 'Automatic High Clearance', 'Automatic Engineering' |
                        ForEach-Object {
                            [PSCustomObject]@{
                                id = "grp-$($_ -replace ' ', '')"
                                profile = [PSCustomObject]@{ name = "OKTALAB-$_" }
                            }
                        })
            }

            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = "rule-$($Body.name)"; name = $Body.name }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'throws on a rule name the CSV does not define' {
            InModuleScope TestEnvironment {
                { New-OktaGroupRule -RuleName Nonexistent -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*Nonexistent*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every rule and names it consistently' {
            InModuleScope TestEnvironment {
                $r = New-OktaGroupRule -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaGroupRuleResult'
                @($r.Rules)[0] | Should-HaveType 'OktaGroupRule'

                $r.TotalRules | Should-Be 3
                $r.CreatedRules | Should-Be 3
                @($r.Errors) | Should-BeCollection -Count 0
                @($r.Rules.Name) | Should-BeCollection @(
                    'OKTALAB-Rule-Contractors',
                    'OKTALAB-Rule-High-Clearance',
                    'OKTALAB-Rule-Engineering')
            }
        }

        It 'resolves the CSV target key through the display name to the group id' {
            # The rule is useless if it targets the wrong group, and a wrong-but-valid id
            # produces a rule Okta accepts. This is the seam worth pinning down.
            InModuleScope TestEnvironment {
                $null = New-OktaGroupRule -RuleName Contractors -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/groups/rules' -and
                    $Body.actions.assignUserToGroups.groupIds[0] -eq 'grp-AutomaticContractors'
                }
            }
        }

        It 'sends the expression verbatim, embedded quotes and all' {
            # Two of the three expressions contain doubled quotes in the CSV. Anything that
            # re-quotes or escapes them produces an expression Okta accepts and never matches.
            InModuleScope TestEnvironment {
                $null = New-OktaGroupRule -RuleName High-Clearance -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and
                    $Body.conditions.expression.value -eq 'user.labClearanceLevel == "High"' -and
                    $Body.conditions.expression.type -eq 'urn:okta:expression:1.0'
                }
            }
        }

        It 'deactivates an existing rule before updating it' {
            # Okta refuses to modify an active rule, so a missing deactivate turns every
            # re-run into a failure on exactly the rules that worked last time.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return @([PSCustomObject]@{
                                id = 'rule-existing'; name = 'OKTALAB-Rule-Contractors'
                                actions = @{ assignUserToGroups = @{ groupIds = @('grp-AutomaticContractors') } }
                            })
                    }
                    return [PSCustomObject]@{ id = 'rule-existing' }
                }

                $r = New-OktaGroupRule -RuleName Contractors -PassThru -Confirm:$false

                $r.UpdatedRules | Should-Be 1
                $r.CreatedRules | Should-Be 0
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/api/v1/groups/rules/rule-existing/lifecycle/deactivate'
                }
            }
        }

        Context 'Activation' {

            It 'activates the rules the CSV marks for activation' {
                InModuleScope TestEnvironment {
                    $r = New-OktaGroupRule -PassThru -Confirm:$false

                    $r.ActivatedRules | Should-Be 3
                    @($r.Rules | Where-Object { -not $_.Active }) | Should-BeCollection -Count 0
                }
            }

            It 'creates the rules inactive with -SkipActivation' {
                # An active rule starts moving real membership. Seeding without activating is how
                # you stage an environment before letting the rules loose on it.
                InModuleScope TestEnvironment {
                    $r = New-OktaGroupRule -SkipActivation -PassThru -Confirm:$false

                    $r.CreatedRules | Should-Be 3
                    $r.ActivatedRules | Should-Be 0
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Path -like '*lifecycle/activate'
                    }
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaGroupRule -WhatIf

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }
    }

    Context 'Error Handling' {

        It 'says that the target group is there and not proved, and creates no rule' {
            InModuleScope TestEnvironment {
                Mock Get-OktaSeededGroup { $UnprovenName.Add('OKTALAB-Automatic Contractors') }

                $r = New-OktaGroupRule -RuleName Contractors -PassThru -Confirm:$false -WarningAction SilentlyContinue

                @($r.Errors) | Should-BeCollection @(
                    "Rule 'OKTALAB-Rule-Contractors' targets group 'Auto-Contractors', which is there as " +
                    "'OKTALAB-Automatic Contractors' but is not proved to be the seed's. If it is, put " +
                    "'[OktaEnvironment]' back at the end of its description. If it is somebody else's, rename it. Then " +
                    'run New-OktaGroup and New-OktaGroupRule. Skipped.')
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }

        It 'sends no deactivation for a rule that Okta lists as inactive' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return @([PSCustomObject]@{
                                id = 'rule-existing'; name = 'OKTALAB-Rule-Contractors'; status = 'INACTIVE'
                                actions = @{ assignUserToGroups = @{ groupIds = @('grp-AutomaticContractors') } }
                            })
                    }
                    if ($Method -eq 'PUT') { throw 'Okta PUT failed with HTTP 403' }
                }

                $stepArgs = @{ RuleName = 'Contractors'; PassThru = $true; Confirm = $false }
                $output = @(New-OktaGroupRule @stepArgs -ErrorAction Continue 2>&1)
                $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -notin 'GET', 'PUT' }
                # It was inactive before the run, so the message does not say that the run did that.
                $failures | Should-BeCollection -Count 1
                $failures[0].Exception.Message |
                    Should-Be "Failed to update rule 'OKTALAB-Rule-Contractors': Okta PUT failed with HTTP 403"
            }
        }

        It 'names the refused deactivation when the update is refused too, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return @([PSCustomObject]@{
                                id = 'rule-existing'; name = 'OKTALAB-Rule-Contractors'; status = 'ACTIVE'
                                actions = @{ assignUserToGroups = @{ groupIds = @('grp-AutomaticContractors') } }
                            })
                    }
                    if ($Path -like '*lifecycle/deactivate') { throw 'Okta POST failed with HTTP 403' }
                    if ($Method -eq 'PUT') { throw 'Okta PUT failed with HTTP 400: the rule is active' }
                }

                $written = [System.Collections.Generic.List[object]]::new()
                $failure = $null
                try {
                    $stepArgs = @{ RuleName = 'Contractors'; PassThru = $true; Confirm = $false }
                    New-OktaGroupRule @stepArgs -ErrorAction $Preference 2>&1 | ForEach-Object { $written.Add($_) }
                } catch {
                    $failure = $_
                }

                $result = @($written | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })
                $result | Should-BeCollection -Count 1
                $result[0].UpdatedRules | Should-Be 0
                @($result[0].Errors) | Should-BeCollection -Count 1
                $result[0].Errors[0] | Should-Be ("Failed to update rule 'OKTALAB-Rule-Contractors': " +
                    'Okta PUT failed with HTTP 400: the rule is active. It could not be deactivated before ' +
                    'that: Okta POST failed with HTTP 403')
                ($null -ne $failure) | Should-Be ($Preference -eq 'Stop')
            }
        }

        It 'updates the rule when its deactivation is refused, because the reply may have been lost' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return @([PSCustomObject]@{
                                id = 'rule-existing'; name = 'OKTALAB-Rule-Contractors'
                                actions = @{ assignUserToGroups = @{ groupIds = @('grp-AutomaticContractors') } }
                            })
                    }
                    if ($Path -like '*lifecycle/deactivate') { throw 'HTTP 400 already inactive' }
                    return [PSCustomObject]@{ id = 'rule-existing' }
                }

                $r = New-OktaGroupRule -RuleName Contractors -PassThru -Confirm:$false

                $r.UpdatedRules | Should-Be 1
                @($r.Errors) | Should-BeCollection -Count 0
            }
        }

        It 'skips a rule whose target group is missing, and says which' {
            # This is the ordering trap: rules before groups leaves rules pointing at nothing.
            # It has to name the group and it must not throw, or a partial seed cannot recover.
            InModuleScope TestEnvironment {
                Mock Get-OktaSeededGroup { @() }

                $r = New-OktaGroupRule -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedRules | Should-Be 0
                @($r.Errors) | Should-BeCollection -Count 3
                $r.Errors[0] | Should-MatchString 'New-OktaGroup'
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
                            return [PSCustomObject]@{ id = 'x1'; name = 'ZZ-TEST-Rule-Contractors' }
                        }
                    }
                }
            }

            It 'leaves an object of somebody else as it is and says so' {
                # Select-OktaSeededObject refuses the name. Reusing the object would make it
                # teardown's to delete, and a rule would be overwritten.
                InModuleScope TestEnvironment {
                    $stepArgs = @{ RuleName = 'Contractors'; PassThru = $true; Confirm = $false }
                    $output = @(New-OktaGroupRule @stepArgs -ErrorAction Continue 2>&1)
                    $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                    $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                    Should-NotInvoke Invoke-OktaPendingCleanupRequest
                    $failures | Should-BeCollection -Count 1
                    $failures[0].ToString() |
                        Should-BeLikeString "*'ZZ-TEST-Rule-Contractors'*was not created by the seed*"
                    $result | Should-BeCollection -Count 1
                    @($result[0].Errors) | Should-BeCollection -Count 1
                }
            }
        }
    }
}
