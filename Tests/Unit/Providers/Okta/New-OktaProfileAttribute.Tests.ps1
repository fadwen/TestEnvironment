#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Custom profile attributes, which are the module's least obvious piece of logic.

    An Okta user type's schema is independent rather than an extension of the default one, so a
    shared attribute has to be written to EVERY type's schema. Getting that wrong does not fail
    loudly: the seed creates the attribute on the default schema, every contractor rejects it,
    and labSeedTag - which teardown keys off - is missing on exactly the users a partial
    teardown would then leave behind.

    The other half is property construction. Okta returns 400 for a minLength on a boolean or a
    null maxLength on a string, so the constraints have to be omitted rather than sent empty,
    and enum and oneOf have to agree exactly. These are the cases the CSV rows were chosen to
    exercise, so the tests assert per-type rather than counting calls.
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


Describe 'New-OktaProfileAttribute' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' }
            }

            # The default schema and the Contractor type's schema are different endpoints,
            # which is the whole point of the fan-out being tested here.
            Mock Get-OktaSchemaPath {
                if ($UserTypeKey) { return "/api/v1/meta/schemas/user/osc-$UserTypeKey" }
                return '/api/v1/meta/schemas/user/default'
            }

            Mock Invoke-OktaPendingCleanupRequest { $null }
        }
    }

    Context 'Parameter Validation' {

        It 'throws on an attribute the CSV does not define' {
            InModuleScope TestEnvironment {
                { New-OktaProfileAttribute -Attribute labNotReal -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*labNotReal*'
            }
        }
    }

    Context 'Core Functionality' {

        Context 'Schema Fan-Out' {

            It 'writes a schema update for the default type and for each named type' {
                InModuleScope TestEnvironment {
                    $r = New-OktaProfileAttribute -PassThru -Confirm:$false
                    $r | Should-HaveType 'OktaProfileAttributeResult'

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 2 -Exactly
                    @($r.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'sends every shared attribute to both schemas' {
                # labSeedTag is the one that matters most: teardown finds what it owns by it, so a
                # contractor whose schema lacks it cannot be marked and cannot be cleaned up.
                InModuleScope TestEnvironment {
                    $null = New-OktaProfileAttribute -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/api/v1/meta/schemas/user/default' -and
                        $Body.definitions.custom.properties.Contains('labSeedTag')
                    }
                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/api/v1/meta/schemas/user/osc-Contractor' -and
                        $Body.definitions.custom.properties.Contains('labSeedTag')
                    }
                }
            }

            It 'keeps a type-specific attribute off the default schema' {
                # labAgencyName being invisible to a default-schema export is the property the
                # Contractor type exists to give the lab. Leaking it onto the default schema would
                # quietly remove the thing under test.
                InModuleScope TestEnvironment {
                    $null = New-OktaProfileAttribute -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/api/v1/meta/schemas/user/osc-Contractor' -and
                        $Body.definitions.custom.properties.Contains('labAgencyName') -and
                        $Body.definitions.custom.properties.Contains('labPurchaseOrder')
                    }
                    Should-NotInvoke Invoke-OktaPendingCleanupRequest -ParameterFilter {
                        $Path -eq '/api/v1/meta/schemas/user/default' -and
                        $Body.definitions.custom.properties.Contains('labAgencyName')
                    }
                }
            }
        }

        Context 'Property Construction' {

            It 'generates oneOf from the same list as enum, so the two agree' {
                # Okta rejects the schema if they disagree, and they are easy to let drift apart
                # if oneOf is ever maintained separately.
                InModuleScope TestEnvironment {
                    $null = New-OktaProfileAttribute -Attribute labClearanceLevel -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 2 -Exactly -ParameterFilter {
                        $p = $Body.definitions.custom.properties['labClearanceLevel']
                        @($p.enum) -join ',' -eq 'Low,Standard,High' -and
                        (@($p.oneOf | ForEach-Object { $_.const }) -join ',') -eq 'Low,Standard,High' -and
                        (@($p.oneOf | ForEach-Object { $_.title }) -join ',') -eq 'Low,Standard,High'
                    }
                }
            }

            It 'gives an array attribute an item type and disables union' {
                InModuleScope TestEnvironment {
                    $null = New-OktaProfileAttribute -Attribute labEntitlements -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 2 -Exactly -ParameterFilter {
                        $p = $Body.definitions.custom.properties['labEntitlements']
                        $p.type -eq 'array' -and $p.items.type -eq 'string' -and $p.union -eq 'DISABLE'
                    }
                }
            }

            It 'sends length constraints only for the attribute that declares them' {
                # A minLength on a boolean is a 400, not a no-op, so "omitted" and "sent empty"
                # are very different outcomes.
                InModuleScope TestEnvironment {
                    $null = New-OktaProfileAttribute -Attribute labBadgeId, labIsContractor -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 2 -Exactly -ParameterFilter {
                        $badge = $Body.definitions.custom.properties['labBadgeId']
                        $flag = $Body.definitions.custom.properties['labIsContractor']
                        $badge.minLength -eq 4 -and $badge.maxLength -eq 12 -and
                        -not $flag.Contains('minLength') -and -not $flag.Contains('maxLength') -and
                        $flag.type -eq 'boolean'
                    }
                }
            }

            It 'reports each applied attribute once per schema it was written to' {
                InModuleScope TestEnvironment {
                    $r = New-OktaProfileAttribute -PassThru -Confirm:$false

                    # Eight shared attributes on the default schema, the same eight plus two
                    # contractor-only ones on the Contractor schema.
                    @($r.Applied) | Should-BeCollection -Count 18
                    @($r.Removed) | Should-BeCollection -Count 0
                }
            }
        }

        Context 'Removal' {

            It 'nulls each property out rather than sending its definition' {
                # Okta deletes a custom property when it is set to null; sending the definition
                # again would recreate exactly what teardown is trying to remove.
                InModuleScope TestEnvironment {
                    $r = New-OktaProfileAttribute -Remove -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 2 -Exactly -ParameterFilter {
                        $props = $Body.definitions.custom.properties
                        @($props.Keys).Count -gt 0 -and
                        @($props.Keys | Where-Object { $null -ne $props[$_] }).Count -eq 0
                    }
                    @($r.Removed) | Should-BeCollection -Count 18
                    @($r.Applied) | Should-BeCollection -Count 0
                }
            }
        }

        It 'changes no schema under -WhatIf, and reports what it would have done' {
            InModuleScope TestEnvironment {
                $r = New-OktaProfileAttribute -WhatIf -PassThru

                Should-NotInvoke Invoke-OktaPendingCleanupRequest
                @($r.Skipped) | Should-BeCollection -Count 18
                @($r.Applied) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        Context 'Missing User Type' {

            It 'treats a missing user type as already done when removing' {
                # Teardown runs after the type may already be gone. That is the desired end state,
                # so it must not be reported as a failure.
                InModuleScope TestEnvironment {
                    Mock Get-OktaSchemaPath {
                        if ($UserTypeKey) {
                            $missing = [System.InvalidOperationException]::new("No type '$UserTypeKey'")
                            throw [System.Management.Automation.ErrorRecord]::new(
                                $missing, 'OktaUserTypeNotSeeded', 'ObjectNotFound', $UserTypeKey)
                        }
                        return '/api/v1/meta/schemas/user/default'
                    }

                    $r = New-OktaProfileAttribute -Remove -PassThru -Confirm:$false

                    @($r.Errors) | Should-BeCollection -Count 0
                    @($r.Removed) | Should-BeCollection -Count 8
                    Should-Invoke Invoke-OktaPendingCleanupRequest -Times 1 -Exactly
                }
            }

            It 'reports a listing of the types that Okta refused when removing' {
                # Refused is not gone: the attributes of that type are still there.
                InModuleScope TestEnvironment {
                    Mock Get-OktaSchemaPath {
                        if ($UserTypeKey) { throw 'Okta refused the listing: HTTP 503' }
                        return '/api/v1/meta/schemas/user/default'
                    }

                    $removal = @{ Remove = $true; PassThru = $true; Confirm = $false; ErrorAction = 'Continue' }
                    $output = @(New-OktaProfileAttribute @removal 2>&1)

                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $refusal = 'Okta refused the listing: HTTP 503'
                    @($errors | ForEach-Object { "$_" }) | Should-BeCollection @($refusal)
                    $errors[0].FullyQualifiedErrorId | Should-Be 'OktaSchemaNotFound,New-OktaProfileAttribute'
                    $r = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                    $r | Should-BeCollection -Count 1
                    @($r[0].Errors) | Should-BeCollection @($refusal)
                    @($r[0].Removed) | Should-BeCollection -Count 8
                }
            }

            It 'reports a missing user type as an error when adding' {
                # Adding is the opposite case: the type should be there, and continuing silently
                # would leave contractors without the shared attributes.
                InModuleScope TestEnvironment {
                    Mock Get-OktaSchemaPath {
                        if ($UserTypeKey) { throw "User type '$UserTypeKey' was not found" }
                        return '/api/v1/meta/schemas/user/default'
                    }

                    $output = @(New-OktaProfileAttribute -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                    $output | Should-BeCollection -Count 2
                    @($output[0].Errors) | Should-BeCollection -Count 1
                    $output[0].Errors[0] | Should-MatchString 'Contractor'
                    $output[1].FullyQualifiedErrorId | Should-Be 'OktaSchemaNotFound,New-OktaProfileAttribute'
                }
            }
        }

        It 'records a schema update that fails and names the schema' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaPendingCleanupRequest { throw 'HTTP 400 invalid property' }

                $r = New-OktaProfileAttribute -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                @($r.Errors) | Should-BeCollection -Count 2
                @($r.Applied) | Should-BeCollection -Count 0
                $r.Errors[0] | Should-MatchString 'default user schema'
            }
        }
    }
}
