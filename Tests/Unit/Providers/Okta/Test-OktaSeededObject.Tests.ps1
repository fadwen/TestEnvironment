#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Okta deletes a policy, a zone, a hook or a user type for good, and nothing but a name says who
    made most of them. This suite pins the second proof of each type on its own: the object the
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
            'Groups' {
                '{"id":"g1","type":"OKTA_GROUP","profile":{"name":"ZZ-TEST-Engineering",' +
                '"description":"Engineering [ZZ-TEST-seed]"}}'
            }
            'Apps' {
                '{"id":"a1","name":"bookmark","label":"ZZ-TEST-Intranet Portal","profile":null,' +
                '"settings":{"app":{"url":"https://intranet.zz-test.example.com/"}}}'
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

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Tenant'
        )
    }
}

Describe 'Test-OktaSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Tenant = @{
                Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]'; EmailDomain = 'zz-test.example.com'
            }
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
            @{ Type = 'Groups' }
            @{ Type = 'Apps' }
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
            @{ Type = 'GroupRules'; Case = 'it fills no group and its expression is not in the seed data'
                Change = {
                    $args[0].actions.assignUserToGroups.groupIds = @()
                    $args[0].conditions.expression.value = 'user.title == "CEO"'
                }
            }
            @{ Type = 'GroupRules'; Case = 'its group is gone and the seed data has no such rule'
                Change = {
                    $args[0].actions.assignUserToGroups.groupIds = @('g9')
                    $args[0].name = 'ZZ-TEST-Rule-Payroll'
                }
            }
            @{ Type = 'GroupRules'; Case = 'the name lacks -Rule-'
                Change = { $args[0].name = 'ZZ-TEST-Contractors' }
            }
            @{ Type = 'Groups'; Case = 'the description has no marker'
                Change = { $args[0].profile.description = 'A real group' }
            }
            @{ Type = 'Groups'; Case = 'it was imported from an app'
                Change = { $args[0].type = 'APP_GROUP' }
            }
            @{ Type = 'Apps'; Case = 'its address is a real one'
                Change = { $args[0].settings.app.url = 'https://real.contoso.com' }
            }
            @{ Type = 'Apps'; Case = 'the seed domain ends its host, and not at a dot'
                Change = { $args[0].settings.app.url = 'https://notzz-test.example.com' }
            }
            @{ Type = 'Apps'; Case = 'the label has no prefix'
                Change = { $args[0].label = 'Intranet Portal' }
            }
        ) {
            $changed = Get-TestOktaObject -Type $Type
            & $Change $changed

            InModuleScope TestEnvironment -Parameters @{ Kind = $Type; Item = $changed } {
                param($Kind, $Item)
                Test-OktaSeededObject -Type $Kind -InputObject $Item -Connection $script:Tenant
            } | Should-BeFalse
        }

        It 'answers <Expected> for an OIDC app <Case>' -ForEach @(
            @{
                Case = 'without the tag that redirects under the seed domain'; Tag = $null
                Redirect = 'https://analytics.zz-test.example.com/cb'; Expected = $true
            }
            @{
                Case = 'without the tag that redirects to a real address'; Tag = $null
                Redirect = 'https://real.contoso.com/cb'; Expected = $false
            }
            @{
                # The tag says who made the app, whatever it points at now.
                Case = 'with the tag that redirects to a real address'; Tag = 'ZZ-TEST-seed'
                Redirect = 'https://real.contoso.com/cb'; Expected = $true
            }
        ) {
            $app = [PSCustomObject]@{
                id = 'a2'; label = 'ZZ-TEST-Analytics Console'; profile = $null
                settings = [PSCustomObject]@{
                    oauthClient = [PSCustomObject]@{ redirect_uris = @($Redirect) }
                }
            }
            if ($Tag) { $app.profile = [PSCustomObject]@{ labSeedTag = $Tag } }

            InModuleScope TestEnvironment -Parameters @{ Item = $app } {
                param($Item)
                Test-OktaSeededObject -Type Apps -InputObject $Item -Connection $script:Tenant
            } | Should-Be $Expected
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

        It 'proves a trusted origin that Okta gives back with a slash at its end' {
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject -Type TrustedOrigins) } {
                param($Item)
                $Item.origin = $Item.origin.TrimEnd('/') + '/'
                Test-OktaSeededObject -Type TrustedOrigins -InputObject $Item -Connection $script:Tenant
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
