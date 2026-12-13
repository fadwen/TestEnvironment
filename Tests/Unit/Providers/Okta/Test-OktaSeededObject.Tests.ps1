#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Okta deletes a policy, a zone, a hook or a user type for good, and nothing but a name says who
    made most of them. These suites pin the second proof of each type on its own: the object the
    seed creates is proved, and the same object with one thing changed to somebody else's is not.

    Everything is mocked. The org is never reached.
#>

BeforeAll {
    $testsRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        $moduleRoot = Split-Path -Path $testsRoot -Parent
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }

    function Get-TestOktaObject {
        # One object of a type as Okta lists it after the seed made it.
        param([string]$Type)

        $json = switch ($Type) {
            'Policies' {
                '{"id":"p1","name":"ZZ-TEST-Admin-Session","description":"Administrators only [ZZ-TEST-seed]"}'
            }
            'UserTypes' {
                '{"id":"t1","name":"zztestContractor","displayName":"ZZ-TEST-Lab Contractor","default":false,' +
                '"description":"A second user type. [ZZ-TEST-seed]"}'
            }
            'EventHooks' {
                '{"id":"h1","name":"ZZ-TEST-Group-Watcher",' +
                '"channel":{"config":{"uri":"https://example.com/oktalab/groups"}}}'
            }
            'TrustedOrigins' {
                '{"id":"o1","name":"ZZ-TEST-Lab-Portal","origin":"https://portal.example.com"}'
            }
            'NetworkZones' {
                '{"id":"z1","name":"ZZ-TEST-Corporate-Egress","usage":"POLICY","proxies":null,"gateways":' +
                '[{"type":"CIDR","value":"203.0.113.0/24"},{"type":"CIDR","value":"198.51.100.0/24"}]}'
            }
            'GroupRules' {
                '{"id":"r1","name":"ZZ-TEST-Rule-Contractors",' +
                '"conditions":{"expression":{"value":"user.labIsContractor == true"}},' +
                '"actions":{"assignUserToGroups":{"groupIds":["g1"]}}}'
            }
        }
        $json | ConvertFrom-Json
    }
}

Describe 'Test-OktaSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Tenant = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
            # g1 is seeded, g2 is somebody else's, g9 is gone and g5 may not be read.
            Mock Get-OktaSeededGroup { @([PSCustomObject]@{ id = 'g1' }) }
            Mock Invoke-OktaRequest {
                if ($Path -eq '/api/v1/groups/g9') { throw "Okta GET $Path failed with HTTP 404: Not found" }
                if ($Path -eq '/api/v1/groups/g5') { throw "Okta GET $Path failed with HTTP 403: Denied" }
                [PSCustomObject]@{ id = 'g2' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'proves the object of <Type> the seed created' -ForEach @(
            @{ Type = 'Policies' }
            @{ Type = 'UserTypes' }
            @{ Type = 'EventHooks' }
            @{ Type = 'TrustedOrigins' }
            @{ Type = 'NetworkZones' }
            @{ Type = 'GroupRules' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Kind = $Type; Item = (Get-TestOktaObject -Type $Type) } {
                param($Kind, $Item)
                Test-OktaSeededObject -Type $Kind -InputObject $Item -Connection $script:Tenant
            } | Should-BeTrue
        }

        It 'refuses an object of <Type> when <Case>' -ForEach @(
            @{ Type = 'Policies'; Case = 'the description has no marker'
                Change = { $args[0].description = 'Administrators' }
            }
            @{ Type = 'Policies'; Case = 'the marker is quoted mid-sentence'
                Change = { $args[0].description = 'Copied from a [ZZ-TEST-seed] policy' }
            }
            @{ Type = 'Policies'; Case = 'the name has no prefix'
                Change = { $args[0].name = 'Admin-Session' }
            }
            @{ Type = 'UserTypes'; Case = 'the description has no marker'
                Change = { $args[0].description = 'Our contractors' }
            }
            @{ Type = 'UserTypes'; Case = 'it is the default type'
                Change = { $args[0].default = $true }
            }
            @{ Type = 'UserTypes'; Case = 'the seed data has no such type'
                Change = { $args[0].name = 'zztestVendor' }
            }
            @{ Type = 'EventHooks'; Case = 'it posts somewhere else'
                Change = { $args[0].channel.config.uri = 'https://siem.contoso.com/okta' }
            }
            @{ Type = 'EventHooks'; Case = 'it has no address'
                Change = { $args[0].channel = $null }
            }
            @{ Type = 'EventHooks'; Case = 'the seed data has no such hook'
                Change = { $args[0].name = 'ZZ-TEST-Siem' }
            }
            @{ Type = 'TrustedOrigins'; Case = 'the origin is a real one'
                Change = { $args[0].origin = 'https://portal.contoso.com' }
            }
            @{ Type = 'TrustedOrigins'; Case = 'the origin only starts like the one in the seed data'
                Change = { $args[0].origin = 'https://portal.example.com.contoso.com' }
            }
            @{ Type = 'NetworkZones'; Case = 'it holds another gateway as well'
                Change = { $args[0].gateways += [PSCustomObject]@{ type = 'CIDR'; value = '20.1.2.0/24' } }
            }
            @{ Type = 'NetworkZones'; Case = 'one of its gateways is missing'
                Change = { $args[0].gateways = @($args[0].gateways[0]) }
            }
            @{ Type = 'NetworkZones'; Case = 'it has a proxy'
                Change = { $args[0].proxies = @([PSCustomObject]@{ type = 'CIDR'; value = '20.1.2.0/24' }) }
            }
            @{ Type = 'NetworkZones'; Case = 'its usage differs'
                Change = { $args[0].usage = 'BLOCKLIST' }
            }
            @{ Type = 'GroupRules'; Case = 'it fills a group of somebody else'
                Change = { $args[0].actions.assignUserToGroups.groupIds = @('g2') }
            }
            @{ Type = 'GroupRules'; Case = 'it fills a group of somebody else and a seeded one'
                Change = { $args[0].actions.assignUserToGroups.groupIds = @('g1', 'g2') }
            }
            @{ Type = 'GroupRules'; Case = 'its group is gone and its expression is not in the seed data'
                Change = {
                    $args[0].actions.assignUserToGroups.groupIds = @('g9')
                    $args[0].conditions.expression.value = 'user.title == "CEO"'
                }
            }
            @{ Type = 'GroupRules'; Case = 'the name lacks -Rule-'
                Change = { $args[0].name = 'ZZ-TEST-Contractors' }
            }
        ) {
            $changed = Get-TestOktaObject -Type $Type
            & $Change $changed

            InModuleScope TestEnvironment -Parameters @{ Kind = $Type; Item = $changed } {
                param($Kind, $Item)
                Test-OktaSeededObject -Type $Kind -InputObject $Item -Connection $script:Tenant
            } | Should-BeFalse
        }

        It 'still proves a rule when <Case>' -ForEach @(
            @{ Case = 'its expression was edited and it fills a seeded group'
                GroupId = @('g1'); Expression = 'user.city == "Oslo"'
            }
            @{ Case = 'the group it fills is gone'
                GroupId = @('g9'); Expression = 'user.labIsContractor == true'
            }
            @{ Case = 'Okta lists no group for it'
                GroupId = @(); Expression = 'user.labIsContractor == true'
            }
        ) {
            # A teardown that stopped after the groups leaves rules behind with nothing to fill.
            $rule = Get-TestOktaObject -Type GroupRules
            $rule.actions.assignUserToGroups.groupIds = $GroupId
            $rule.conditions.expression.value = $Expression

            InModuleScope TestEnvironment -Parameters @{ Item = $rule } {
                param($Item)
                Test-OktaSeededObject -Type GroupRules -InputObject $Item -Connection $script:Tenant
            } | Should-BeTrue
        }

        It 'proves a user type an earlier release made without the marker' {
            # It wrote the display name and the description straight from the data, word for word.
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject -Type UserTypes) } {
                param($Item)
                $row = Get-OktaSeedRow -Type UserTypes -Name 'zztestContractor' -Connection $script:Tenant
                $Item.description = $row.Description
                Test-OktaSeededObject -Type UserTypes -InputObject $Item -Connection $script:Tenant |
                    Should-BeTrue

                $Item.displayName = 'Contractor'
                Test-OktaSeededObject -Type UserTypes -InputObject $Item -Connection $script:Tenant |
                    Should-BeFalse
            }
        }

        It 'reads an object built from hashtables as it reads one from the API' {
            InModuleScope TestEnvironment {
                $hook = @{
                    name = 'ZZ-TEST-Group-Watcher'
                    channel = @{ config = @{ uri = 'https://example.com/oktalab/groups' } }
                }
                Test-OktaSeededObject -Type EventHooks -InputObject $hook -Connection $script:Tenant
            } | Should-BeTrue
        }

        It 'proves nothing when the connection has no marker' {
            # Every string ends with an empty one.
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject -Type Policies) } {
                param($Item)
                $unmarked = @{ Prefix = 'ZZ-TEST'; SeedMarker = '' }
                Test-OktaSeededObject -Type Policies -InputObject $Item -Connection $unmarked
            } | Should-BeFalse
        }
    }

    Context 'Error Handling' {

        It 'fails rather than guesses when it cannot tell whether the group of a rule is gone' {
            $rule = Get-TestOktaObject -Type GroupRules
            $rule.actions.assignUserToGroups.groupIds = @('g5')

            InModuleScope TestEnvironment -Parameters @{ Item = $rule } {
                param($Item)
                $proofArgs = @{ Type = 'GroupRules'; InputObject = $Item; Connection = $script:Tenant }
                { Test-OktaSeededObject @proofArgs } |
                    Should-Throw -ExceptionMessage '*HTTP 403*'
            }
        }
    }
}

Describe 'Get-OktaSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Seeded = (Get-TestOktaObject -Type EventHooks) } {
            param($Seeded)
            $script:Tenant = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
            $script:Listed = @(
                $Seeded
                [PSCustomObject]@{ id = 'h2'; name = 'ZZ-TEST-Lifecycle-Watcher'
                    channel = @{ config = @{ uri = 'https://siem.contoso.com' } }
                }
                [PSCustomObject]@{ id = 'h3'; name = 'Production SIEM Feed' }
            )
            Mock Invoke-OktaRequest { $script:Listed }
        }
    }

    Context 'Core Functionality' {

        It 'emits what is proved, and warns about the one that only has the name' {
            InModuleScope TestEnvironment {
                $output = @(Get-OktaSeededObject -Type EventHooks -Connection $script:Tenant -WarnUnproven 3>&1)
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $found = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })

                $found | Should-BeCollection -Count 1
                $found[0].id | Should-Be 'h1'
                $warnings | Should-BeCollection -Count 1
                $warnings[0].Message | Should-BeLikeString "*event hook 'ZZ-TEST-Lifecycle-Watcher'*left alone*"
            }
        }

        It 'says nothing about an unproved object unless asked' {
            InModuleScope TestEnvironment {
                $output = @(Get-OktaSeededObject -Type EventHooks -Connection $script:Tenant 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].id | Should-Be 'h1'
            }
        }

        It 'asks for both kinds of policy, since there is no listing of all of them' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    [PSCustomObject]@{ name = "ZZ-TEST-$($Query.type)"; description = 'x [ZZ-TEST-seed]' }
                }

                $found = @(Get-OktaSeededObject -Type Policies -Connection $script:Tenant)

                $found.name | Should-BeCollection @('ZZ-TEST-OKTA_SIGN_ON', 'ZZ-TEST-PASSWORD')
            }
        }

        It 'asks for every policy type the seed data creates' {
            InModuleScope TestEnvironment {
                $dataFolder = Join-Path -Path $TestDrive -ChildPath 'data'
                $null = New-Item -ItemType Directory -Path $dataFolder -Force
                $rows = '"Name","Type"', '"A","OKTA_SIGN_ON"', '"B","MFA_ENROLL"', '"C","MFA_ENROLL"'
                Set-Content -LiteralPath (Join-Path -Path $dataFolder -ChildPath 'OktaPolicies.csv') -Value $rows
                $script:DataFolder = $dataFolder
                Mock Get-OktaDataPath { $script:DataFolder }
                Mock Invoke-OktaRequest { }

                $null = @(Get-OktaSeededObject -Type Policies -Connection $script:Tenant)

                Should-Invoke Invoke-OktaRequest -Times 2 -Exactly
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Query.type -eq 'MFA_ENROLL'
                }
            }
        }

        It 'lists the seeded groups once for all the group rules it proves' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    foreach ($ruleName in 'ZZ-TEST-Rule-Contractors', 'ZZ-TEST-Rule-Engineering') {
                        $targets = [PSCustomObject]@{ groupIds = @('g1') }
                        [PSCustomObject]@{ id = $ruleName; name = $ruleName
                            actions = [PSCustomObject]@{ assignUserToGroups = $targets }
                        }
                    }
                }
                Mock Get-OktaSeededGroup { @([PSCustomObject]@{ id = 'g1' }) }

                $found = @(Get-OktaSeededObject -Type GroupRules -Connection $script:Tenant)

                $found | Should-BeCollection -Count 2
                Should-Invoke Get-OktaSeededGroup -Times 1 -Exactly
            }
        }
    }
}

Describe 'Select-OktaSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Tenant = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
        }
    }

    Context 'Core Functionality' {

        It 'returns the seeded object of that name, and nothing when the name is free' {
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject -Type TrustedOrigins) } {
                param($Item)
                $selectArgs = @{ Type = 'TrustedOrigins'; Existing = @($Item); Connection = $script:Tenant }

                (Select-OktaSeededObject -Name 'ZZ-TEST-Lab-Portal' @selectArgs).id | Should-Be 'o1'
                @(Select-OktaSeededObject -Name 'ZZ-TEST-Lab-Widget-Host' @selectArgs) |
                    Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'fails when the name belongs to an object of somebody else' {
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject -Type TrustedOrigins) } {
                param($Item)
                $Item.origin = 'https://portal.contoso.com'
                $selectArgs = @{ Type = 'TrustedOrigins'; Existing = @($Item); Connection = $script:Tenant }

                { Select-OktaSeededObject -Name 'ZZ-TEST-Lab-Portal' @selectArgs } |
                    Should-Throw -FullyQualifiedErrorId 'OktaObjectNotSeeded,*'
            }
        }
    }
}

Describe 'Okta seed steps that find their name taken' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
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
        }
    }

    Context 'Error Handling' {

        It '<Command> leaves an object of somebody else as it is and says so' -ForEach @(
            @{ Command = 'New-OktaEventHook'; Name = 'ZZ-TEST-Group-Watcher'
                Argument = @{ HookName = 'Group-Watcher' }
            }
            @{ Command = 'New-OktaTrustedOrigin'; Name = 'ZZ-TEST-Lab-Portal'
                Argument = @{ OriginName = 'Lab-Portal' }
            }
            @{ Command = 'New-OktaNetworkZone'; Name = 'ZZ-TEST-Suspect-Range'
                Argument = @{ ZoneName = 'Suspect-Range' }
            }
            @{ Command = 'New-OktaPolicy'; Name = 'ZZ-TEST-Standard-Session'
                Argument = @{ PolicyName = 'Standard-Session' }
            }
            @{ Command = 'New-OktaGroupRule'; Name = 'ZZ-TEST-Rule-Contractors'
                Argument = @{ RuleName = 'Contractors' }
            }
            @{ Command = 'New-OktaUserType'; Name = 'zztestContractor'
                Argument = @{ TypeName = 'Contractor' }
            }
        ) {
            # Reusing it would make it teardown's to delete, and a rule would be overwritten.
            $parameters = @{ Command = $Command; Name = $Name; Argument = $Argument }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Command, $Name, $Argument)
                $script:ForeignName = $Name
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') { return [PSCustomObject]@{ id = 'x1'; name = $script:ForeignName } }
                }

                $output = @(& $Command @Argument -PassThru -Confirm:$false -ErrorAction Continue 2>&1)
                $failures = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                Should-NotInvoke Invoke-OktaPendingCleanupRequest
                $failures | Should-BeCollection -Count 1
                $failures[0].ToString() | Should-BeLikeString "*'$Name'*was not created by the seed*"
                $result | Should-BeCollection -Count 1
                @($result[0].Errors) | Should-BeCollection -Count 1
            }
        }
    }
}

Describe 'Get-OktaSchemaPath' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject -Type UserTypes) } {
            param($Item)
            $href = 'https://trial-1.okta.com/api/v1/meta/schemas/user/osc1'
            $links = [PSCustomObject]@{ schema = [PSCustomObject]@{ href = $href } }
            $Item | Add-Member -NotePropertyName _links -NotePropertyValue $links
            $script:LiveType = $Item
            Mock Get-OktaConnection { @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' } }
            Mock Invoke-OktaRequest { $script:LiveType }
        }
    }

    Context 'Core Functionality' {

        It 'gives the schema of the seeded type' {
            InModuleScope TestEnvironment {
                Get-OktaSchemaPath -UserTypeKey Contractor |
                    Should-Be '/api/v1/meta/schemas/user/osc1'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses the schema of a type that only has the name' {
            # The caller adds attributes to the schema, and teardown deletes them from it.
            InModuleScope TestEnvironment {
                $script:LiveType.description = 'Our contractors'
                { Get-OktaSchemaPath -UserTypeKey Contractor } |
                    Should-Throw -ExceptionMessage "*No user type 'zztestContractor' is proved*"
            }
        }
    }
}
