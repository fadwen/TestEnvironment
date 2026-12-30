#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    This is the function teardown deletes from, so these are the most important tests in the
    suite. Every one of them is really the same assertion from a different angle: an object
    this module did not create must never be claimed.

    Ownership now has two routes and they are tested separately, because they fail
    differently. Administrative unit membership is authoritative - the container was asked
    what it holds. The name-based fallback is a heuristic, and it is the one that has to be
    conservative, because it is what runs when the container is gone.

    The tenant this module is built for is in real use. It already contains groups named
    "Department Finance" and "IT", applications with ordinary names, and real external guest
    accounts. A prefix match alone would eventually claim one of them.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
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
            'Fallback', 'TestConnection', 'UnitMembers', 'Units'
        )
    }
}


Describe 'Get-EntraSeededObject' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            # The seeded administrative units, returned to any lookup of them. Individual
            # tests override the member and fallback responses around this.
            $script:Units = @(
                [PSCustomObject]@{ id = 'au-users'; displayName = 'ENTRALAB-Users'; description = 'Seeded. [ENTRALAB-seed]' }
                [PSCustomObject]@{ id = 'au-groups'; displayName = 'ENTRALAB-Groups'; description = 'Seeded. [ENTRALAB-seed]' }
                [PSCustomObject]@{ id = 'au-devices'; displayName = 'ENTRALAB-Devices'; description = 'Seeded. [ENTRALAB-seed]' }
                [PSCustomObject]@{ id = 'au-applications'; displayName = 'ENTRALAB-Applications'; description = 'Seeded. [ENTRALAB-seed]' }
            )
            $script:UnitMembers = @()
            $script:Fallback = @()

            # Path-aware, because the function now makes three different kinds of call and a
            # mock that answers them all identically would prove nothing about either route.
            Mock Invoke-EntraRequest {
                if ($Path -eq '/directory/administrativeUnits') { return $script:Units }
                if ($Path -like '/directory/administrativeUnits/*/members/*') { return $script:UnitMembers }
                if ($Path -like '/identity/conditionalAccess/*') { return [PSCustomObject]@{ value = $script:Fallback } }
                return $script:Fallback
            }
        }
    }

    Context 'Core Functionality' {

        Context 'The container is authoritative' {

            It 'claims whatever the administrative unit holds' {
                InModuleScope TestEnvironment {
                    # No name marker at all: membership of a unit this module created is proof on
                    # its own, because only this module puts things in it.
                    $script:UnitMembers = @([PSCustomObject]@{ id = 'u1'; displayName = 'Anything At All'; userPrincipalName = 'someone@contoso.com' })
                    $script:Fallback = @()

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)
                    $result.Count | Should-Be 1
                    $result[0].SeedProof | Should-Be 'unit'
                }
            }

            It 'records both routes when the container and the name agree' {
                InModuleScope TestEnvironment {
                    $object = [PSCustomObject]@{
                        id = 'u1'
                        displayName = 'ENTRALAB-Ada Whitfield'
                        userPrincipalName = 'ENTRALAB-awhitfield@contoso.onmicrosoft.com'
                        onPremisesExtensionAttributes = [PSCustomObject]@{ extensionAttribute15 = 'ENTRALAB-seed' }
                    }
                    $script:UnitMembers = @($object)
                    $script:Fallback = @($object)

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)
                    # Unioned by id, so one object is one result however many routes found it.
                    $result.Count | Should-Be 1
                    $result[0].SeedProof | Should-MatchString 'unit'
                    $result[0].SeedProof | Should-MatchString 'upn'
                }
            }

            It 'falls back to the name when the container has been deleted' {
                InModuleScope TestEnvironment {
                    # Without the fallback, deleting the unit would strand everything it held.
                    $script:Units = @()
                    $script:UnitMembers = @()
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'u1'
                            displayName = 'ENTRALAB-Ada Whitfield'
                            userPrincipalName = 'ENTRALAB-awhitfield@contoso.onmicrosoft.com'
                            onPremisesExtensionAttributes = [PSCustomObject]@{ extensionAttribute15 = 'ENTRALAB-seed' }
                        })

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)
                    $result.Count | Should-Be 1
                    $result[0].SeedProof | Should-Be 'upn+tag'
                }
            }

            It 'uses only the fallback when told to skip the container' {
                InModuleScope TestEnvironment {
                    $script:UnitMembers = @([PSCustomObject]@{ id = 'u-only-in-unit'; displayName = 'x'; userPrincipalName = 'x@y.com' })
                    $script:Fallback = @()

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection -SkipUnitLookup)
                    $result.Count | Should-Be 0
                }
            }
        }

        Context 'Administrative units themselves' {

            It 'claims a unit carrying the prefix and the seed tag' {
                InModuleScope TestEnvironment {
                    $result = @(Get-EntraSeededObject -Type AdministrativeUnits -Connection $script:TestConnection)
                    $result.Count | Should-Be 4
                }
            }

            It 'refuses a unit with the prefix but no tag' {
                InModuleScope TestEnvironment {
                    $script:Units = @([PSCustomObject]@{ id = 'real'; displayName = 'ENTRALAB-Something'; description = 'made by hand' })

                    $result = @(Get-EntraSeededObject -Type AdministrativeUnits -Connection $script:TestConnection -WarningAction SilentlyContinue)
                    $result.Count | Should-Be 0
                }
            }

            It 'leaves a real administrative unit alone' {
                InModuleScope TestEnvironment {
                    $script:Units = @([PSCustomObject]@{ id = 'real'; displayName = 'Regional Admins EMEA'; description = 'Real container' })

                    $result = @(Get-EntraSeededObject -Type AdministrativeUnits -Connection $script:TestConnection)
                    $result.Count | Should-Be 0
                }
            }
        }

        Context 'The name-based fallback stays conservative' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # The container is empty throughout this context, so every assertion is about
                    # the fallback and cannot pass because the unit happened to claim the object.
                    $script:UnitMembers = @()
                }
            }

            It 'asks which <Type> were deleted only under -SkipDeleted, and gives those that exist' -ForEach @(
                @{ Type = 'Devices' }
                @{ Type = 'ConditionalAccessPolicies' }
                @{ Type = 'AdministrativeUnits' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Type = $Type } {
                    param($Type)
                    $script:Fallback = @('kept', 'deleted' | ForEach-Object {
                            [PSCustomObject]@{
                                id = $_; displayName = "ENTRALAB-$_"; description = '[ENTRALAB-seed]'
                            }
                        })
                    if ($Type -eq 'AdministrativeUnits') { $script:Units = $script:Fallback }
                    Mock Select-EntraLiveObject { $InputObject | Where-Object { $_.id -eq 'kept' } }

                    $listArgs = @{ Type = $Type; Connection = $script:TestConnection }
                    @(Get-EntraSeededObject @listArgs) | Should-BeCollection -Count 2
                    Should-NotInvoke Select-EntraLiveObject

                    $live = @(Get-EntraSeededObject @listArgs -SkipDeleted)
                    $live.id | Should-BeCollection @('kept')
                    $expectedType = $Type
                    Should-Invoke Select-EntraLiveObject -Times 1 -Exactly -ParameterFilter {
                        $Type -eq $expectedType
                    }
                }
            }

            It 'asks the unit that exists when a deleted one of its name is listed <Place> it' -ForEach @(
                @{ Place = 'before'; Order = 'gone', 'au-users' }
                @{ Place = 'after'; Order = 'au-users', 'gone' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Order = $Order } {
                    param($Order)
                    $script:Units = @($Order | ForEach-Object {
                            [PSCustomObject]@{
                                id = $_; displayName = 'ENTRALAB-Users'; description = '[ENTRALAB-seed]'
                            }
                        })
                    # Neither its name nor a tag says that the seed made it. Only the unit does.
                    $script:UnitMembers = @([PSCustomObject]@{ id = 'u1'; displayName = 'Renamed' })
                    Mock Select-EntraLiveObject { $InputObject | Where-Object { $_.id -ne 'gone' } }
                    Mock Invoke-EntraRequest { throw 'HTTP 404' } -ParameterFilter {
                        $Path -like '/directory/administrativeUnits/gone/members/*'
                    }

                    $listArgs = @{ Type = 'Users'; SkipDeleted = $true; Connection = $script:TestConnection }
                    $output = @(Get-EntraSeededObject @listArgs 3>&1)

                    $output | Should-BeCollection -Count 1
                    $output[0].id | Should-Be 'u1'
                }
            }

            It 'asks for the eligibilities of the roles that exist' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleDefinitions' } {
                        'gone', 'role-new' | ForEach-Object {
                            [PSCustomObject]@{ id = $_; displayName = 'ENTRALAB-Reader'; isBuiltIn = $false }
                        }
                    }
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleEligibilitySchedules' } {
                        [PSCustomObject]@{ id = 's1'; roleDefinitionId = 'gone'; directoryScopeId = '/' }
                        [PSCustomObject]@{ id = 's2'; roleDefinitionId = 'role-new'; directoryScopeId = '/' }
                    }
                    Mock Select-EntraLiveObject { $InputObject | Where-Object { $_.id -ne 'gone' } }

                    $listArgs = @{ Type = 'RoleEligibilities'; Connection = $script:TestConnection }

                    @(Get-EntraSeededObject @listArgs -SkipDeleted).id | Should-BeCollection @('s2')
                    @(Get-EntraSeededObject @listArgs).id | Should-BeCollection @('s1', 's2') -IgnoreOrder
                }
            }

            It 'claims a user carrying only the seed tag, so an interrupted teardown can still find it' {
                InModuleScope TestEnvironment {
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'u1'
                            displayName = 'ENTRALAB-Renamed Later'
                            userPrincipalName = 'somethingelse@contoso.onmicrosoft.com'
                            onPremisesExtensionAttributes = [PSCustomObject]@{ extensionAttribute15 = 'ENTRALAB-seed' }
                        })

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)
                    $result.Count | Should-Be 1
                    $result[0].SeedProof | Should-Be 'tag'
                }
            }

            It 'refuses a user whose name matches the prefix but proves nothing' {
                InModuleScope TestEnvironment {
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'real1'
                            displayName = 'ENTRALAB-Looks Like Ours'
                            userPrincipalName = 'realperson@contoso.com'
                            onPremisesExtensionAttributes = [PSCustomObject]@{ extensionAttribute15 = $null }
                        })

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)
                    $result.Count | Should-Be 0
                }
            }

            It 'refuses a user with the prefix on the WRONG domain' {
                InModuleScope TestEnvironment {
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'other1'
                            displayName = 'ENTRALAB-Elsewhere'
                            userPrincipalName = 'ENTRALAB-someone@notourdomain.com'
                            onPremisesExtensionAttributes = [PSCustomObject]@{ extensionAttribute15 = $null }
                        })

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)
                    $result.Count | Should-Be 0
                }
            }

            It 'claims a group with both the name prefix and the tag in its description' {
                InModuleScope TestEnvironment {
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'g1'; displayName = 'ENTRALAB-Department Finance'
                            description = 'Seeded by EntraEnvironment. Safe to delete. [ENTRALAB-seed]'
                        })

                    $result = @(Get-EntraSeededObject -Type Groups -Connection $script:TestConnection)
                    $result.Count | Should-Be 1
                    $result[0].SeedProof | Should-Be 'name+description'
                }
            }

            It 'refuses a group with the prefix but no tag' {
                InModuleScope TestEnvironment {
                    # Groups require BOTH markers precisely because a real group could plausibly
                    # satisfy either one alone.
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'real-g'; displayName = 'ENTRALAB-Department Finance'
                            description = 'Created by hand by a colleague'
                        })

                    $result = @(Get-EntraSeededObject -Type Groups -Connection $script:TestConnection -WarningAction SilentlyContinue)
                    $result.Count | Should-Be 0
                }
            }

            It 'refuses an application with the prefix but no tag' {
                InModuleScope TestEnvironment {
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'real-a'; appId = 'app2'; displayName = 'ENTRALAB-Real App'; tags = @('SomeOtherTag')
                        })

                    $result = @(Get-EntraSeededObject -Type Applications -Connection $script:TestConnection -WarningAction SilentlyContinue)
                    $result.Count | Should-Be 0
                }
            }

            It 'refuses a service principal with the prefix but no tag' {
                InModuleScope TestEnvironment {
                    # Service principals cannot belong to an administrative unit at all, so the
                    # fallback is the only route they have and it has to hold.
                    $script:Fallback = @([PSCustomObject]@{
                            id = 'real-sp'; appId = 'app3'; displayName = 'ENTRALAB-Real SP'; tags = @()
                        })

                    $result = @(Get-EntraSeededObject -Type ServicePrincipals -Connection $script:TestConnection -WarningAction SilentlyContinue)
                    $result.Count | Should-Be 0
                }
            }

            It 'leaves a real Conditional Access policy alone' {
                InModuleScope TestEnvironment {
                    $script:Fallback = @(
                        [PSCustomObject]@{ id = 'p1'; displayName = 'ENTRALAB-Require MFA for Seeded Staff' }
                        [PSCustomObject]@{ id = 'p2'; displayName = 'REQUIRE - MFA for All Users' }
                        [PSCustomObject]@{ id = 'p3'; displayName = 'BLOCK - Legacy Authentication' }
                    )

                    $result = @(Get-EntraSeededObject -Type ConditionalAccessPolicies -Connection $script:TestConnection)
                    $result.Count | Should-Be 1
                    $result[0].id | Should-Be 'p1'
                }
            }

            It 'does not claim a name that merely starts with the same letters' {
                InModuleScope TestEnvironment {
                    # Why the prefix is validated to end in a separator. ENTRALABORATORY starts
                    # with ENTRALAB but not with ENTRALAB-.
                    $script:Fallback = @([PSCustomObject]@{ id = 'x1'; displayName = 'ENTRALABORATORY Production Policy' })

                    $result = @(Get-EntraSeededObject -Type ConditionalAccessPolicies -Connection $script:TestConnection)
                    $result.Count | Should-Be 0
                }
            }
        }

        Context 'An answer that holds more than was asked for' {

            # Each object that is refused here breaks one rule and no other, so a rule that is taken
            # out has a test that fails.

            It 'claims a user by its login or by its tag, and by neither when it is of another seed' {
                InModuleScope TestEnvironment {
                    $person = {
                        param($Id, $Upn, $Tag)
                        [PSCustomObject]@{
                            id = $Id; displayName = 'ENTRALAB-Person'; userPrincipalName = $Upn
                            onPremisesExtensionAttributes = [PSCustomObject]@{ extensionAttribute15 = $Tag }
                        }
                    }
                    $script:Fallback = @(
                        & $person 'login' 'ENTRALAB-ada@contoso.onmicrosoft.com' $null
                        & $person 'guest' 'ENTRALAB-kim_example.com#EXT#@tenant.onmicrosoft.com' $null
                        & $person 'tag' 'renamed@contoso.onmicrosoft.com' 'ENTRALAB-seed'
                        & $person 'real' 'someone@contoso.onmicrosoft.com' $null
                        & $person 'real guest' 'lee_example.com#EXT#@tenant.onmicrosoft.com' $null
                        & $person 'other seed' 'pat@contoso.onmicrosoft.com' 'CONTOSO-seed'
                        & $person 'prefix further on' 'not-ENTRALAB-ada@contoso.onmicrosoft.com' $null
                        & $person 'domain further on' 'ENTRALAB-ada@contoso.onmicrosoft.com.evil.test' $null
                    )

                    $result = @(Get-EntraSeededObject -Type Users -Connection $script:TestConnection)

                    $result.id | Should-BeCollection @('login', 'guest', 'tag') -IgnoreOrder
                }
            }

            It 'claims an administrative unit only with the prefix and the tag of this seed' {
                InModuleScope TestEnvironment {
                    $script:Units = @(
                        @('ours', 'ENTRALAB-Users', '[ENTRALAB-seed]'),
                        @('name', 'Not ENTRALAB-Users', '[ENTRALAB-seed]'),
                        @('seed', 'ENTRALAB-Groups', '[CONTOSO-seed]') | ForEach-Object {
                            [PSCustomObject]@{ id = $_[0]; displayName = $_[1]; description = $_[2] }
                        }
                    )
                    $listArgs = @{ Type = 'AdministrativeUnits'; WarningAction = 'SilentlyContinue' }

                    $result = @(Get-EntraSeededObject @listArgs -Connection $script:TestConnection)

                    $result.id | Should-BeCollection @('ours')
                }
            }

            It 'reads the members of the unit for <Type> and of no other' -ForEach @(
                @{ Type = 'Groups'; Unit = 'au-groups' }
                @{ Type = 'Devices'; Unit = 'au-devices' }
                @{ Type = 'Applications'; Unit = 'au-applications' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Type = $Type; Unit = $Unit } {
                    param($Type, $Unit)
                    $memberPath = "/directory/administrativeUnits/$Unit/members/*"
                    $null = Get-EntraSeededObject -Type $Type -Connection $script:TestConnection

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -like '*/members/*'
                    }
                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -like $memberPath
                    }
                }
            }

            It 'claims <Type> only with the tag of this seed' -ForEach @(
                @{ Type = 'Groups' }
                @{ Type = 'Applications' }
                @{ Type = 'ServicePrincipals' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Type = $Type } {
                    param($Type)
                    $script:Fallback = @('ENTRALAB-seed', 'CONTOSO-seed' | ForEach-Object {
                            [PSCustomObject]@{
                                id = $_; displayName = 'ENTRALAB-Portal'; description = "[$_]"; tags = @('Lab', $_)
                            }
                        })
                    $listArgs = @{ Type = $Type; WarningAction = 'SilentlyContinue' }

                    $result = @(Get-EntraSeededObject @listArgs -Connection $script:TestConnection)

                    $result.id | Should-BeCollection @('ENTRALAB-seed')
                }
            }

            It 'asks for <Type> by the prefix, since no rule here reads the name of one' -ForEach @(
                @{ Type = 'Groups'; Collection = '/groups' }
                @{ Type = 'Applications'; Collection = '/applications' }
                @{ Type = 'ServicePrincipals'; Collection = '/servicePrincipals' }
                @{ Type = 'Devices'; Collection = '/devices' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Type = $Type; Collection = $Collection } {
                    param($Type, $Collection)
                    $listPath = $Collection
                    $null = Get-EntraSeededObject -Type $Type -Connection $script:TestConnection

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Path -eq $listPath }
                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq $listPath -and $Query['$filter'] -eq "startswith(displayName,'ENTRALAB-')"
                    }
                }
            }

            It 'claims <Type> only with the prefix at the start of the name, and never a built-in one' -ForEach @(
                @{ Type = 'NamedLocations'; Expected = @('ours', 'built in') }
                @{ Type = 'ConditionalAccessPolicies'; Expected = @('ours', 'built in') }
                @{ Type = 'AuthenticationStrengths'; Expected = @('ours') }
                @{ Type = 'DirectoryRoles'; Expected = @('ours') }
            ) {
                # Entra ships no location and no policy, so there is nothing to tell apart there.
                InModuleScope TestEnvironment -Parameters @{ Type = $Type; Expected = $Expected } {
                    param($Type, $Expected)
                    $script:Fallback = @(
                        @('ours', 'ENTRALAB-One', 'custom'),
                        @('name', 'Not ENTRALAB-One', 'custom'),
                        @('built in', 'ENTRALAB-Two', 'builtIn') | ForEach-Object {
                            [PSCustomObject]@{
                                id = $_[0]
                                displayName = $_[1]
                                policyType = $_[2]
                                isBuiltIn = $_[2] -eq 'builtIn'
                            }
                        }
                    )
                    $listArgs = @{ Type = $Type; WarningAction = 'SilentlyContinue' }

                    $result = @(Get-EntraSeededObject @listArgs -Connection $script:TestConnection)

                    $result.id | Should-BeCollection $Expected -IgnoreOrder
                }
            }

            It 'claims an eligibility only when its role is seeded' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleDefinitions' } {
                        [PSCustomObject]@{ id = 'seeded'; displayName = 'ENTRALAB-Reader'; isBuiltIn = $false }
                        [PSCustomObject]@{ id = 'real'; displayName = 'Global Administrator'; isBuiltIn = $true }
                    }
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleEligibilitySchedules' } {
                        [PSCustomObject]@{ id = 's1'; roleDefinitionId = 'seeded'; directoryScopeId = '/' }
                        [PSCustomObject]@{ id = 's2'; roleDefinitionId = 'real'; directoryScopeId = '/' }
                    }

                    $result = @(Get-EntraSeededObject -Type RoleEligibilities -Connection $script:TestConnection)

                    $result.id | Should-BeCollection @('s1')
                }
            }

            It 'fails when the eligibilities may not be read, so that nobody takes them for none' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleDefinitions' } {
                        [PSCustomObject]@{ id = 'seeded'; displayName = 'ENTRALAB-Reader'; isBuiltIn = $false }
                    }
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleEligibilitySchedules' } {
                        throw 'HTTP 403: Denied'
                    }
                    $listArgs = @{ Type = 'RoleEligibilities'; Connection = $script:TestConnection }

                    { Get-EntraSeededObject @listArgs -ErrorAction Continue } |
                        Should-Throw -ExceptionMessage '*HTTP 403: Denied*'
                }
            }
        }

        Context 'Query construction' {

            It 'asks for the extra properties of <Type> on both routes, beside its own' -ForEach @(
                @{ Type = 'Users'; Requests = 3 }
                @{ Type = 'Groups'; Requests = 2 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Type = $Type; Requests = $Requests } {
                    param($Type, $Requests)
                    $readArgs = @{
                    Type = $Type; Property = 'extension_1_a', 'extension_1_b'; Connection = $script:TestConnection
                }
                $null = Get-EntraSeededObject @readArgs

                    Should-Invoke Invoke-EntraRequest -Times $Requests -Exactly -ParameterFilter {
                        $Query -and $Query['$select'] -like 'id,displayName,*,extension_1_a,extension_1_b'
                    }
                }
            }

            It 'asks the container before it asks the directory' {
                InModuleScope TestEnvironment {
                    Get-EntraSeededObject -Type Groups -Connection $script:TestConnection | Out-Null

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -like '/directory/administrativeUnits/*/members/microsoft.graph.group'
                    }
                }
            }

            It 'filters server-side on the prefix rather than listing the directory' {
                InModuleScope TestEnvironment {
                    # A client-side scan would make the blast radius of a filter bug the whole
                    # tenant rather than one prefix, quite apart from being slow at this volume.
                    Get-EntraSeededObject -Type Groups -Connection $script:TestConnection | Out-Null

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/groups' -and $Query['$filter'] -eq "startswith(displayName,'ENTRALAB-')"
                    }
                }
            }

            It 'queries users by userPrincipalName as well as displayName' {
                InModuleScope TestEnvironment {
                    Get-EntraSeededObject -Type Users -Connection $script:TestConnection | Out-Null

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/users' -and $Query['$filter'] -eq "startswith(userPrincipalName,'ENTRALAB-')"
                    }
                }
            }
        }

        Context 'The service app is never claimed' {

            It 'never returns the bootstrapped app from ordinary application discovery' {
                InModuleScope TestEnvironment {
                    # The regression this guards is catastrophic rather than merely wrong: teardown
                    # would delete its own credential partway through and strand the rest.
                    $connection = @{
                        TenantId = 't'; ClientId = 'c'; GraphBaseUri = 'https://graph.microsoft.com'
                        Prefix = 'ENTRALAB-'; UpnSuffix = 'contoso.onmicrosoft.com'
                        AccessToken = 'x'; TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1); TokenRoles = @()
                    }

                    Mock Invoke-EntraRequest {
                        if ($Path -eq '/directory/administrativeUnits') { return @() }
                        if ($Path -eq '/applications') {
                            return @(
                                [PSCustomObject]@{ id = 'seeded'; appId = 'a1'; displayName = 'ENTRALAB-Expense Portal'; tags = @('ENTRALAB-seed') }
                                [PSCustomObject]@{ id = 'bootstrap'; appId = 'a2'; displayName = 'ENTRALAB-ServiceApp'; tags = @('ENTRALAB-seed', 'EntraEnvironmentServiceApp') }
                            )
                        }
                        return @()
                    }

                    $found = @(Get-EntraSeededObject -Type Applications -Connection $connection)

                    $found.Count | Should-Be 1
                    $found[0].id | Should-Be 'seeded'
                }
            }

            It 'never returns the bootstrapped service principal either' {
                InModuleScope TestEnvironment {
                    $connection = @{
                        TenantId = 't'; ClientId = 'c'; GraphBaseUri = 'https://graph.microsoft.com'
                        Prefix = 'ENTRALAB-'; UpnSuffix = 'contoso.onmicrosoft.com'
                        AccessToken = 'x'; TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1); TokenRoles = @()
                    }

                    Mock Invoke-EntraRequest {
                        if ($Path -eq '/directory/administrativeUnits') { return @() }
                        if ($Path -eq '/servicePrincipals') {
                            return @(
                                [PSCustomObject]@{ id = 'seeded-sp'; appId = 'a1'; displayName = 'ENTRALAB-Expense Portal'; tags = @('ENTRALAB-seed') }
                                [PSCustomObject]@{ id = 'bootstrap-sp'; appId = 'a2'; displayName = 'ENTRALAB-ServiceApp'; tags = @('ENTRALAB-seed', 'EntraEnvironmentServiceApp') }
                            )
                        }
                        return @()
                    }

                    $found = @(Get-EntraSeededObject -Type ServicePrincipals -Connection $connection)

                    $found.Count | Should-Be 1
                    $found[0].id | Should-Be 'seeded-sp'
                }
            }
        }
    }
}
