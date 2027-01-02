#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Role eligibility is the second thing this module creates that touches privilege, after the
    custom role definitions themselves - so like the Conditional Access tests, these are about
    what the function refuses to do rather than what it produces.

    Two invariants carry the whole safety argument:

    - Eligible, never active. An eligible schedule grants nothing until a human activates it,
      which is the same bargain a report-only policy strikes. The active counterpart lives at a
      different endpoint and this must never post to it.
    - Seeded custom roles only. The role is resolved through Get-EntraSeededObject, which
      returns prefixed custom definitions and refuses built-ins, so there is no path from a seed
      row to eligibility for Global Administrator.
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
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'SentRequests', 'Withdrawn'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraRoleEligibility' -Tag 'Unit', 'Safety' {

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

            # Every request the function would send, captured rather than sent, with its path so
            # the endpoint assertions can tell the eligible collection from the active one.
            $script:SentRequests = [System.Collections.Generic.List[object]]::new()

            Mock Get-EntraSeededObject { @() }

            # The three seeded custom roles, named exactly as the function builds the name:
            # prefix plus the DisplayName from EntraDirectoryRoles.csv.
            Mock Get-EntraSeededObject {
                @([PSCustomObject]@{ id = 'role-gr'; displayName = 'ENTRALAB-Lab Group Reader'; isBuiltIn = $false }
                    [PSCustomObject]@{ id = 'role-uw'; displayName = 'ENTRALAB-Lab User Attribute Writer'; isBuiltIn = $false }
                    [PSCustomObject]@{ id = 'role-ar'; displayName = 'ENTRALAB-Lab Application Reader'; isBuiltIn = $false })
            } -ParameterFilter { $Type -eq 'DirectoryRoles' }

            Mock Get-EntraSeededObject {
                @([PSCustomObject]@{ id = 'au-users'; displayName = 'ENTRALAB-Users' }
                    [PSCustomObject]@{ id = 'au-groups'; displayName = 'ENTRALAB-Groups' })
            } -ParameterFilter { $Type -eq 'AdministrativeUnits' }

            Mock Resolve-EntraSeededId { "principal-$Key" }

            Mock Invoke-EntraRequest {
                $script:SentRequests.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })

                # Nothing already eligible, so every row is a create.
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = "req-$($script:SentRequests.Count)" }
            }
        }
    }

    Context 'Parameter Validation' {

        Context 'Eligible, never active' {

            It 'exposes no parameter that could make an eligibility active' {
                # The safety property is that this is not configurable, exactly as with the
                # Conditional Access state. A -Permanent or -Active appearing later would turn a
                # seeding script into something that grants standing privilege.
                $command = Get-Command New-EntraRoleEligibility
                $command.Parameters.Keys | Should-NotContainCollection @('Active')
                $command.Parameters.Keys | Should-NotContainCollection @('AssignmentType')
                $command.Parameters.Keys | Should-NotContainCollection @('Permanent')
                $command.Parameters.Keys | Should-NotContainCollection @('Assign')
            }
        }
    }

    Context 'Core Functionality' {

        Context 'Eligible, never active' {

            It 'posts every request to the eligibility collection and never to the assignment one' {
                InModuleScope TestEnvironment {
                    New-EntraRoleEligibility | Out-Null

                    $posts = @($script:SentRequests | Where-Object { $_.Method -eq 'POST' })
                    $posts.Count | Should-BeGreaterThan 0

                    foreach ($post in $posts) {
                        $post.Path | Should-Be '/roleManagement/directory/roleEligibilityScheduleRequests'
                    }

                    # The active counterpart. Naming it explicitly rather than asserting on the
                    # eligible path alone, because a future edit that adds it would otherwise pass.
                    @($script:SentRequests | Where-Object { $_.Path -like '*roleAssignmentScheduleRequests*' }).Count |
                        Should-Be 0
                }
            }

            It 'asks only for adminAssign' {
                InModuleScope TestEnvironment {
                    New-EntraRoleEligibility | Out-Null

                    $postItems = @($script:SentRequests | Where-Object { $_.Method -eq 'POST' })
                    $postItems.Count | Should-BeGreaterThan 0
                    foreach ($post in $postItems) {
                        $post.Body.action | Should-Be 'adminAssign'
                    }
                }
            }

            It 'bounds every eligibility with an expiry rather than leaving it standing' {
                InModuleScope TestEnvironment {
                    New-EntraRoleEligibility | Out-Null

                    $postItems = @($script:SentRequests | Where-Object { $_.Method -eq 'POST' })
                    $postItems.Count | Should-BeGreaterThan 0
                    foreach ($post in $postItems) {
                        $post.Body.scheduleInfo.expiration.type | Should-Be 'afterDuration'
                        $post.Body.scheduleInfo.expiration.duration | Should-MatchString '^P\d+D$'
                    }
                }
            }
        }

        Context 'Only what this module created' {

            It 'refuses a row naming a role it did not create' {
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeedData {
                        Import-Csv -LiteralPath (Join-Path -Path $script:TestEnvironmentProvider['Entra'].DataPath -ChildPath "$Name.csv") -Encoding UTF8
                    }

                    # A row pointing at a built-in role by name. It has no seed definition, so it
                    # cannot resolve to a prefixed custom role - and the function must skip it
                    # rather than fall back to anything.
                    Mock Get-EntraSeedData {
                        @([PSCustomObject]@{
                                Key = 'elig-escalate'; RoleKey = 'Global Administrator'
                                PrincipalKey = 'talvarez'; PrincipalKind = 'User'
                                ScopeKind = 'Directory'; ScopeUnit = ''; DurationDays = '30'
                                Purpose = 'an escalation attempt'
                            })
                    } -ParameterFilter { $Name -eq 'EntraRoleEligibilities' }

                    $output = @(New-EntraRoleEligibility -ErrorAction Continue 2>&1)

                    @($script:SentRequests | Where-Object { $_.Method -eq 'POST' }).Count | Should-Be 0
                    $output | Should-BeCollection -Count 1
                    $output[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraEligibilityRoleNotDefined,*'
                }
            }

            It 'writes an error for a row whose <Kind> does not exist, at the end, under <Preference>' -ForEach @(
                foreach ($preference in 'Continue', 'Stop') {
                    @{ Kind = 'role'; Preference = $preference; Id = 'EntraEligibilityRoleNotFound' }
                    @{ Kind = 'principal'; Preference = $preference; Id = 'EntraEligibilityPrincipalNotFound' }
                    @{ Kind = 'unit'; Preference = $preference; Id = 'EntraEligibilityUnitNotFound' }
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Kind = $Kind; Preference = $Preference; Id = $Id } {
                    param($Kind, $Preference, $Id)
                    # Each takes away the one thing that the unit-scoped row needs.
                    if ($Kind -eq 'role') {
                        Mock Get-EntraSeededObject {
                            [PSCustomObject]@{ id = 'role-gr'; displayName = 'ENTRALAB-Lab Group Reader' }
                            [PSCustomObject]@{ id = 'role-ar'; displayName = 'ENTRALAB-Lab Application Reader' }
                        } -ParameterFilter { $Type -eq 'DirectoryRoles' }
                    } elseif ($Kind -eq 'principal') {
                        $absentKey = @(Get-EntraSeedData -Name EntraRoleEligibilities |
                                Where-Object { $_.Key -eq 'elig-userwriter-au' })[0].PrincipalKey
                        Mock Resolve-EntraSeededId { } -ParameterFilter { $Key -eq $absentKey }
                    } else {
                        Mock Get-EntraSeededObject { } -ParameterFilter { $Type -eq 'AdministrativeUnits' }
                    }

                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-EntraRoleEligibility -PassThru -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    $received | Should-BeCollection -Count 3
                    $received[0..1] | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                    $received[2].FullyQualifiedErrorId | Should-BeLikeString "$Id,*"
                    $received[2].TargetObject | Should-Be 'elig-userwriter-au'
                }
            }

            It 'writes an error for each row of a tenant without a seeded role' {
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeededObject { } -ParameterFilter { $Type -eq 'DirectoryRoles' }

                    $output = @(New-EntraRoleEligibility -ErrorAction Continue 2>&1)
                    $output | Should-BeCollection -Count 3
                    $output | Should-All { "$_" -like '*It was not created. Run New-EntraDirectoryRole first.*' }
                }
            }

            It 'warns under -WhatIf of each thing not seeded yet, and goes on to preview every eligibility' {
                InModuleScope TestEnvironment {
                    # One for each filter that the setup has, because a mock with a filter goes first.
                    Mock Get-EntraSeededObject { } -ParameterFilter { $Type -eq 'DirectoryRoles' }
                    Mock Get-EntraSeededObject { } -ParameterFilter { $Type -eq 'AdministrativeUnits' }
                    Mock Resolve-EntraSeededId { }

                    $warnArgs = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                    $runArgs = @{ WhatIf = $true; Verbose = $true; ErrorAction = 'Continue' }
                    $output = @(New-EntraRoleEligibility @runArgs @warnArgs 4>&1 2>&1)

                    # The preview comes to the question for each row, right after it says the eligibility.
                    $said = @($output | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] })
                    $output | Should-BeCollection -Count $said.Count
                    $rows = @($said | Where-Object { "$_" -like "Eligibility '*': *" })
                    $rows | Should-BeCollection -Count 3
                    "$($rows[1])" | Should-Be ("Eligibility 'elig-userwriter-au': hkobayashi eligible for " +
                        'ENTRALAB-Lab User Attribute Writer at administrative unit ENTRALAB-Users')
                    # Three roles, three principals and the one unit.
                    $warnings | Should-BeCollection -Count 7
                    $warnings | Should-All {
                        "$_" -like "Eligibility '*which does not exist*. The eligibility is created only when *"
                    }
                    @($script:SentRequests | Where-Object { $_.Method -eq 'POST' }) | Should-BeCollection -Count 0
                }
            }

            It 'skips an administrative-unit row whose unit is missing rather than widening the scope' {
                # The failure that matters. Falling back to '/' when the unit cannot be found turns a
                # deliberately narrow grant into a directory-wide one, silently.
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeededObject { @() } -ParameterFilter { $Type -eq 'AdministrativeUnits' }

                    New-EntraRoleEligibility -ErrorAction Continue 2>$null | Out-Null

                    $postItems = @($script:SentRequests | Where-Object { $_.Method -eq 'POST' })
                    $postItems.Count | Should-BeGreaterThan 0
                    foreach ($post in $postItems) {
                        # Whatever survived must be a row that asked for the directory scope in the
                        # first place, never a unit-scoped row that lost its unit.
                        $post.Body.directoryScopeId | Should-Be '/'
                    }
                }
            }

            It 'does not say that a unit without the tag in its description is missing' {
                InModuleScope TestEnvironment {
                    $listing = (Get-Command -Name Get-EntraSeededObject -CommandType Function).ScriptBlock
                    Mock Get-EntraSeededObject -ParameterFilter { $Type -eq 'AdministrativeUnits' } -MockWith {
                        & $listing @PesterBoundParameters
                    }
                    $unit = [PSCustomObject]@{
                        id = 'au-users'; displayName = 'ENTRALAB-Users'; description = 'People'
                    }
                    $isUnits = { $Path -eq '/directory/administrativeUnits' }
                    Mock Invoke-EntraRequest -ParameterFilter $isUnits -MockWith { $unit }

                    $runArgs = @{ ErrorAction = 'Continue'; WarningAction = 'SilentlyContinue' }
                    $output = @(New-EntraRoleEligibility @runArgs 2>&1)

                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter $isUnits
                    $output | Should-BeCollection -Count 1
                    "$($output[0])" | Should-Be ("Eligibility 'elig-userwriter-au' is scoped to administrative " +
                        "unit 'ENTRALAB-Users', which does not exist, or is not one the seed may use. It was " +
                        'not created. The whole directory would be a wider scope.')
                }
            }

            It 'scopes to the administrative unit by id when the unit does exist' {
                InModuleScope TestEnvironment {
                    New-EntraRoleEligibility | Out-Null

                    $scoped = @($script:SentRequests |
                            Where-Object { $_.Method -eq 'POST' -and $_.Body.directoryScopeId -ne '/' })

                    $scoped.Count | Should-BeGreaterThan 0
                    foreach ($post in $scoped) {
                        $post.Body.directoryScopeId | Should-Be '/administrativeUnits/au-users'
                    }
                }
            }
        }

        Context 'Idempotence' {

            It 'reports the schedule id rather than the id of the request that made it' {
                # The two address different objects at different endpoints. Returning the request id
                # would make Id mean one thing on a first run and another on a re-run.
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        if ($Method -eq 'GET') { return @() }
                        return [PSCustomObject]@{ id = 'request-id'; targetScheduleId = 'schedule-id' }
                    }

                    $result = @(New-EntraRoleEligibility -PassThru)

                    $result.Count | Should-BeGreaterThan 0
                    foreach ($item in $result) { $item.Id | Should-Be 'schedule-id' }
                }
            }

            It 'creates nothing when the eligibility already exists' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:SentRequests.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })

                        if ($Method -eq 'GET') {
                            # Every seeded row, already in place. principal-<key> matches what the
                            # Resolve-EntraSeededId mock returns.
                            return @(
                                [PSCustomObject]@{ id = 'sched-1'; principalId = 'principal-talvarez'; roleDefinitionId = 'role-gr'; directoryScopeId = '/' }
                                [PSCustomObject]@{ id = 'sched-2'; principalId = 'principal-hkobayashi'; roleDefinitionId = 'role-uw'; directoryScopeId = '/administrativeUnits/au-users' }
                                [PSCustomObject]@{ id = 'sched-3'; principalId = 'principal-role-support'; roleDefinitionId = 'role-ar'; directoryScopeId = '/' }
                            )
                        }
                        return [PSCustomObject]@{ id = 'req' }
                    }

                    New-EntraRoleEligibility | Out-Null

                    @($script:SentRequests | Where-Object { $_.Method -eq 'POST' }).Count | Should-Be 0
                }
            }

            It 'makes the eligibilities again that a teardown of this session withdrew and Entra still lists' {
                InModuleScope TestEnvironment {
                    $script:Withdrawn = [PSCustomObject]@{
                        id = 'sched-1'; displayName = 'Eligibility'
                        roleDefinitionId = 'role-gr'; directoryScopeId = '/'; principalId = 'principal-talvarez'
                    }
                    Mock Get-EntraSeededObject -ParameterFilter { $Type -eq 'RoleEligibilities' } {
                        $script:Withdrawn
                    }
                    Mock Get-EntraTeardownCapability { $null }
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/roleEligibilitySchedules' } {
                        $script:Withdrawn
                    }
                    $teardownArgs = @{
                        Keep = @(
                            'ConditionalAccessPolicies', 'AuthenticationStrengths', 'NamedLocations'
                            'DirectoryRoles', 'Licenses', 'Applications', 'Devices', 'Groups', 'Users'
                            'AdministrativeUnits'
                        )
                        Force = $true; PassThru = $true; InformationAction = 'SilentlyContinue'
                    }
                    $script:EntraDeletedObject.Clear()
                    try {
                        $gone = Remove-EntraEnvironment @teardownArgs
                        $made = @(New-EntraRoleEligibility -PassThru)
                    } finally {
                        $script:EntraDeletedObject.Clear()
                    }

                    @($gone.Removed).Id | Should-BeCollection @('sched-1')
                    $posts = @($script:SentRequests | Where-Object { $_.Method -eq 'POST' })
                    $actions = @($posts | ForEach-Object { $_.Body.action })
                    $actions | Should-BeCollection @('adminRemove', 'adminAssign', 'adminAssign', 'adminAssign')
                    @($made.Id) | Should-NotContainCollection @('sched-1')
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'makes the other rows when <Kind> <Principal> cannot be looked up, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Preference = $preference
                    Kind = 'user'
                    Principal = 'talvarez'
                    Row = 'elig-groupreader-user'
                }
                @{
                    Preference = $preference
                    Kind = 'group'
                    Principal = 'role-support'
                    Row = 'elig-appreader-group'
                }
            }
        ) {
            $parameters = @{ Kind = $Kind; Principal = $Principal; Row = $Row; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Kind, $Principal, $Row, $Preference)
                $refusedKey = $Principal
                Mock Resolve-EntraSeededId { throw 'HTTP 503 from Graph' } -ParameterFilter {
                    $Key -eq $refusedKey
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraRoleEligibility @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                $others = @('elig-groupreader-user', 'elig-userwriter-au', 'elig-appreader-group' |
                        Where-Object { $_ -ne $Row })
                @($received[0..1].Key) | Should-BeCollection $others
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraEligibilityPrincipalLookupFailed,*'
                "$($received[2])" | Should-Be ("Could not look up $Kind '$Principal', so the eligibility " +
                    "'$Row' was not created: HTTP 503 from Graph")
                Should-Invoke Invoke-EntraRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'POST' }
            }
        }

        It 'goes on with the other rows when Graph refuses one, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraRequest { throw 'Authorization_RequestDenied' } -ParameterFilter {
                    $Method -eq 'POST' -and $Body.principalId -eq 'principal-talvarez'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraRoleEligibility @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                @($received[0..1].Key) | Should-BeCollection @('elig-userwriter-au', 'elig-appreader-group')
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraEligibilityNotCreated,*'
                "$($received[2])" | Should-Be ("Could not create the eligibility 'elig-groupreader-user': " +
                    'Authorization_RequestDenied')
            }
        }

        Context 'Refusals' {

            It 'reports an eligibility Graph refused as an error, which the seed counts as a failed step' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        if ($Method -eq 'GET') { return @() }
                        throw 'Authorization_RequestDenied: Insufficient privileges to complete the operation.'
                    }

                    $output = @(New-EntraRoleEligibility -PassThru -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                    # Three seeded rows, each refused.
                    $output | Should-BeCollection -Count 3
                    $output | Should-All { $_ -is [System.Management.Automation.ErrorRecord] }
                    "$($output[0])" | Should-BeLikeString "Could not create the eligibility '*': Authorization_RequestDenied*"
                    $warnings | Should-BeCollection -Count 0
                }
            }

            It 'warns, and writes no error, when the refusal is the tenant having neither P2 nor Governance' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        if ($Method -eq 'GET') { return @() }
                        throw 'The tenant needs to have Microsoft Entra ID P2 or Microsoft Entra ID Governance license.'
                    }

                    $output = @(New-EntraRoleEligibility -PassThru -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                    $output | Should-BeCollection -Count 0
                    $warnings | Should-BeCollection -Count 3
                    $named = "Could not create the eligibility '*'*Governance license. Privileged Identity * requires *"
                    "$($warnings[0])" | Should-BeLikeString $named
                }
            }
        }

        Context 'Idempotence' {

            It 'treats an already-exists conflict as the ordinary answer, not a failure' {
                # Reached whenever the pre-read of existing schedules fails - a throttle is enough -
                # because every row then looks new and is re-posted. A correctly seeded tenant must
                # not report three failures for being correctly seeded.
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        if ($Method -eq 'GET') { throw 'TooManyRequests' }
                        throw 'RoleAssignmentExists: The Role assignment already exists.'
                    }

                    $warnings = @()
                    $output = @(New-EntraRoleEligibility -WarningVariable warnings -WarningAction SilentlyContinue -ErrorAction Continue 2>&1)

                    @($warnings | Where-Object { $_ -match 'Could not create' }).Count | Should-Be 0
                    @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                        Should-BeCollection -Count 0
                }
            }
        }
    }
}
