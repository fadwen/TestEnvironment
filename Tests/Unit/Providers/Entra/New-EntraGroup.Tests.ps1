#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The dynamic membership guard is the reason this file exists.

    A dynamic group is the one object this module creates that reaches out and claims things
    the module did not create. On the first live run the rule was
    (user.userType -eq "Guest"), and Entra immediately put two real external accounts into a
    seeded group. Nothing was granted to them and nothing broke, but a seeded group silently
    containing real people is precisely the blast radius the module exists to avoid.

    The guard is belt and braces with the contract test: that one checks the shipped CSV, this
    one checks that the code refuses a rule regardless of where it came from.

    Creation is batched now, so the assertions read the request bodies handed to
    Invoke-EntraBatch rather than to Invoke-EntraRequest.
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
            'CreateBodies', 'MemberRefs', 'Placed', 'TestNested'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraGroup' -Tag 'Unit', 'Safety' {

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

            $script:CreateBodies = [System.Collections.Generic.List[object]]::new()
            $script:MemberRefs = [System.Collections.Generic.List[object]]::new()
            $script:Placed = [System.Collections.Generic.List[object]]::new()

            # Seeded users, so membership can resolve without reaching a tenant.
            Mock Get-EntraSeededObject {
                if ($Type -eq 'Users') {
                    return @('jnino', 'zmueller', 'mbell', 'ofitzgerald', 'praghunathan', 'talvarez',
                        'hkobayashi', 'awhitfield', 'svcreporting' | ForEach-Object {
                            [PSCustomObject]@{ id = "user-$_"; userPrincipalName = "ENTRALAB-$_@contoso.onmicrosoft.com" }
                        })
                }
                if ($Type -eq 'AdministrativeUnits') {
                    return @([PSCustomObject]@{ id = 'au-groups'; displayName = 'ENTRALAB-Groups' })
                }
                return @()
            }

            Mock Add-EntraUnitMember {
                foreach ($id in $ObjectId) { $script:Placed.Add($id) }
                return @($ObjectId).Count
            }

            # Batch is the seam now. Requests are recorded and answered with a synthetic id,
            # so nothing reaches a tenant and the bodies stay inspectable.
            Mock Invoke-EntraBatch {
                $index = 0
                @(foreach ($item in $Request) {
                        $index++
                        if ($item.Url -eq '/groups') {
                            $script:CreateBodies.Add($item.Body)
                        } elseif ($item.Url -like '*/members/$ref') {
                            $script:MemberRefs.Add($item)
                        }

                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = $true
                            Status = 201
                            Body = [PSCustomObject]@{ id = "created-$($item.Reference)" }
                            Error = $null
                        }
                    })
            }

            # A backstop: nothing in this file may reach the network.
            Mock Invoke-EntraRequest { throw "A unit test attempted a real Graph call: $Method $Path" }
        }
    }

    Context 'Core Functionality' {

        Context 'Dynamic membership' {

            It 'substitutes the connection prefix into the rule' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'dyn-engineering' -SkipMembership | Out-Null

                    $script:CreateBodies.Count | Should-Be 1
                    $script:CreateBodies[0].membershipRule | Should-MatchString 'ENTRALAB-'
                    $script:CreateBodies[0].membershipRule | Should-NotMatchString '\{Prefix\}'
                }
            }

            It 'marks the rule processing state On, so membership actually evaluates' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'dyn-engineering' -SkipMembership | Out-Null
                    $script:CreateBodies[0].membershipRuleProcessingState | Should-Be 'On'
                }
            }

            It 'adds DynamicMembership without displacing the flavour groupTypes' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'dyn-engineering' -SkipMembership | Out-Null
                    @($script:CreateBodies[0].groupTypes) | Should-ContainCollection @('DynamicMembership')
                }
            }

            It 'assigns no members by hand, because Entra owns that membership' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'dyn-engineering' | Out-Null
                    $script:MemberRefs.Count | Should-Be 0
                }
            }
        }

        Context 'Group flavours' {

            It 'creates a security group as security-enabled and not mail-enabled' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'dept-engineering' -SkipMembership | Out-Null

                    $script:CreateBodies[0].securityEnabled | Should-BeTrue
                    $script:CreateBodies[0].mailEnabled | Should-BeFalse
                }
            }

            It 'creates a Microsoft 365 group as Unified and mail-enabled' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'm365-collab' -SkipMembership | Out-Null

                    @($script:CreateBodies[0].groupTypes) | Should-ContainCollection @('Unified')
                    $script:CreateBodies[0].mailEnabled | Should-BeTrue
                }
            }

            It 'sets isAssignableToRole only where the data asks for it' {
                InModuleScope TestEnvironment {
                    # Immutable after creation, so getting it wrong means deleting and rebuilding.
                    New-EntraGroup -GroupKey 'role-support' -SkipMembership | Out-Null
                    $script:CreateBodies[0].isAssignableToRole | Should-BeTrue

                    $script:CreateBodies.Clear()
                    New-EntraGroup -GroupKey 'dept-it' -SkipMembership | Out-Null
                    $script:CreateBodies[0].ContainsKey('isAssignableToRole') | Should-BeFalse
                }
            }
        }

        Context 'Ownership marker' {

            It 'writes the seed tag into the description, which teardown requires' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'empty-hold' -SkipMembership | Out-Null
                    ([string]$script:CreateBodies[0].description) | Should-MatchString 'ENTRALAB-seed'
                }
            }

            It 'prefixes the display name' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'empty-hold' -SkipMembership | Out-Null
                    ([string]$script:CreateBodies[0].displayName) | Should-MatchString '^ENTRALAB-'
                }
            }

            It 'places every created group in the Groups administrative unit' {
                InModuleScope TestEnvironment {
                    # Containment is what teardown treats as proof, so a step that creates groups
                    # and does not place them has done half its job.
                    New-EntraGroup -GroupKey 'empty-hold', 'dept-it' -SkipMembership | Out-Null
                    $script:Placed.Count | Should-Be 2
                }
            }
        }

        Context 'Membership' {

            It 'nests a group inside another group' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -GroupKey 'nested-tier2', 'nested-tier3' | Out-Null

                    # Tier 2 holds Tier 3 and no users of its own; Tier 3 holds two users.
                    $nesting = @($script:MemberRefs | Where-Object { $_.Body.'@odata.id' -like '*created-nested-tier3' })
                    $nesting.Count | Should-Be 1
                }
            }

            It 'skips a member naming an object that does not exist' {
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeededObject {
                        if ($Type -eq 'AdministrativeUnits') { return @([PSCustomObject]@{ id = 'au-groups'; displayName = 'ENTRALAB-Groups' }) }
                        return @()
                    }

                    New-EntraGroup -GroupKey 'dept-engineering' -ErrorAction Continue 2>$null | Out-Null

                    # The group is still created; only its unresolvable members are dropped.
                    $script:CreateBodies.Count | Should-Be 1
                    $script:MemberRefs.Count | Should-Be 0
                }
            }

            It 'creates nothing under -WhatIf' {
                InModuleScope TestEnvironment {
                    New-EntraGroup -WhatIf | Out-Null
                    $script:CreateBodies.Count | Should-Be 0
                }
            }

            It 'names the members not seeded in one error after the result, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Get-EntraSeededObject {
                        if ($Type -eq 'AdministrativeUnits') { return @([PSCustomObject]@{ id = 'au-groups'; displayName = 'ENTRALAB-Groups' }) }
                        return @()
                    }

                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-EntraGroup -GroupKey 'dept-engineering' -PassThru -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    $received | Should-BeCollection -Count 2
                    $received[0].Key | Should-Be 'dept-engineering'
                    $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraGroupMemberNotFound,*'
                    "$($received[1])" |
                    Should-BeLikeString "*member(s) in the seed data do not exist*'jnino in dept-engineering', *"
                    # Contained, although the members were refused.
                    Should-Invoke Add-EntraUnitMember -Times 1 -Exactly
                }
            }

            It 'nests a group that was not selected when it exists, and takes one that does not for no fault' {
                InModuleScope TestEnvironment {
                    $script:TestNested = @()
                    Mock Get-EntraSeededObject -ParameterFilter { $Type -eq 'Groups' } { $script:TestNested }

                    $output = @(New-EntraGroup -GroupKey 'nested-tier2' -ErrorAction Continue 2>&1)
                    $output | Should-BeCollection -Count 0
                    $script:MemberRefs | Should-BeCollection -Count 0

                    $childName = 'ENTRALAB-Nested Tier 3'
                    $script:TestNested = [PSCustomObject]@{ id = 'child-1'; displayName = $childName }
                    $output = @(New-EntraGroup -GroupKey 'nested-tier2' -ErrorAction Continue 2>&1)
                    $output | Should-BeCollection -Count 0
                    $script:MemberRefs | Should-BeCollection -Count 1
                    $script:MemberRefs[0].Body.'@odata.id' | Should-BeLikeString '*/child-1'
                }
            }

            It 'writes an error for a nested group that was selected and could not be created' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraBatch {
                        foreach ($item in $Request) {
                            $isRefused = $item.Reference -eq 'nested-tier3'
                            [PSCustomObject]@{
                                PSTypeName = 'EntraBatchResult'
                                Reference = $item.Reference
                                Success = -not $isRefused
                                Status = 201
                                Body = [PSCustomObject]@{ id = "created-$($item.Reference)" }
                                Error = 'refused'
                            }
                        }
                    }

                    $output = @(New-EntraGroup -GroupKey 'nested-tier2', 'nested-tier3' -ErrorAction Continue 2>&1)

                    @($output.FullyQualifiedErrorId -replace ',.*') |
                        Should-BeCollection @('EntraGroupNotCreated', 'EntraGroupMemberNotFound')
                    $output[1].TargetObject | Should-BeCollection @('nested-tier3 in nested-tier2')
                }
            }

            It 'takes a membership that already exists as there, and writes no error for it' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraBatch {
                        foreach ($item in $Request) {
                            $isMember = $item.Url -like '*/members/$ref'
                            [PSCustomObject]@{
                                PSTypeName = 'EntraBatchResult'
                                Reference = $item.Reference
                                Success = -not $isMember
                                Status = if ($isMember) { 400 } else { 201 }
                                Body = if ($isMember) { $null } else { [PSCustomObject]@{ id = "created-$($item.Reference)" } }
                                Error = if ($isMember) { 'One or more added object references already exist' } else { $null }
                            }
                        }
                    }

                    $output = @(New-EntraGroup -GroupKey 'nested-tier3' -PassThru -ErrorAction Continue 2>&1)

                    $output | Should-BeCollection -Count 1
                    $output[0].Key | Should-Be 'nested-tier3'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'goes on without the users when they cannot be listed, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeededObject { throw 'HTTP 503 reading users' } -ParameterFilter {
                    $Type -eq 'Users'
                }
                $runArgs = @{
                    GroupKey = 'nested-tier1', 'nested-tier2'
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                    WarningVariable = 'warned'; WarningAction = 'SilentlyContinue'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGroup @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                @($received[0..1].Key) | Should-BeCollection @('nested-tier1', 'nested-tier2') -IgnoreOrder
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraGroupUserLookupFailed,*'
                "$($received[2])" | Should-BeLikeString '*no user was added to a group*HTTP 503 reading users'
                # nested-tier3 is not asked for here, and nobody is said not to exist.
                @($warned) | Should-BeCollection @()
                # The group inside a group needs no user, and both groups are in their unit.
                @($script:MemberRefs.Reference) | Should-BeCollection @('nested-tier1/created-nested-tier2')
                @($script:Placed) |
                    Should-BeCollection @('created-nested-tier1', 'created-nested-tier2') -IgnoreOrder
            }
        }

        It 'contains and returns the other group when Graph refuses one, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        $isRefused = $item.Reference -eq 'nested-tier2'
                        $group = [PSCustomObject]@{ id = "created-$($item.Reference)" }
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = -not $isRefused
                            Status = if ($isRefused) { 400 } else { 201 }
                            Body = if ($isRefused) { $null } else { $group }
                            Error = if ($isRefused) { 'Request_BadRequest' } else { $null }
                        }
                    }
                }
                $runArgs = @{
                    GroupKey = 'nested-tier1', 'nested-tier2'; SkipMembership = $true
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGroup @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'nested-tier1'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraGroupNotCreated,*'
                @($script:Placed) | Should-BeCollection @('created-nested-tier1')
            }
        }

        It 'returns what it seeded, then the error, when no unit can be listed, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeededObject { throw 'HTTP 503 reading units' } -ParameterFilter {
                    $Type -eq 'AdministrativeUnits'
                }
                $runArgs = @{
                    GroupKey = 'dyn-engineering'; SkipMembership = $true
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGroup @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                @($received[0] | ForEach-Object { $_.PSObject.TypeNames[0] }) |
                    Should-All { $_ -eq 'EntraGroup' }
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraContainmentFailed,*'
                "$($received[1])" | Should-BeLikeString '*were not placed in*HTTP 503 reading units*'
            }
        }

        It 'creates the other group and refuses one that <Fault>, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                # The regression, at the code level. A rule reaching every guest in the directory must not
                # be creatable even if the data says so.
                @{
                    Fault = 'has a rule outside the prefix'; Preference = $preference
                    Row = @{ MembershipType = 'Dynamic'; MembershipRule = '(user.userType -eq "Guest")' }
                    Id = 'EntraGroupRuleNotScoped'
                    Message = "*'faulty'*does not scope itself to the seed prefix*"
                }
                @{
                    Fault = 'is dynamic without a rule'; Preference = $preference
                    Row = @{ MembershipType = 'Dynamic' }
                    Id = 'EntraGroupRuleMissing'
                    Message = "Group 'faulty' is marked Dynamic but carries no MembershipRule."
                }
                # Verified live: Graph refuses distribution lists and mail-enabled security groups
                # outright, whatever combination of flags is sent. The guard is written before the switch,
                # because 'continue' inside a switch breaks the switch rather than the enclosing foreach
                # and the group gets created anyway.
                @{
                    Fault = 'is of a kind Graph cannot create'; Preference = $preference
                    Row = @{ GroupKind = 'Distribution' }
                    Id = 'EntraGroupKindNotSupported'
                    Message = "Group 'faulty' declares GroupKind 'Distribution'*"
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{
                Row = $Row; Id = $Id; Message = $Message; Preference = $Preference
            } {
                param($Row, $Id, $Message, $Preference)
                $definitions = foreach ($key in 'faulty', 'sound') {
                    $values = @{
                        Key = $key; DisplayName = $key; GroupKind = 'Security'; MembershipType = 'Assigned'
                        MembershipRule = ''; Members = ''; MemberGroups = ''; IsAssignableToRole = 'FALSE'
                        Tier = 'Core'; Purpose = 'x'
                    }
                    if ($key -eq 'faulty') { foreach ($name in $Row.Keys) { $values[$name] = $Row[$name] } }
                    [PSCustomObject]$values
                }
                Mock Get-EntraSeedData { $definitions }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGroup @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                @($script:CreateBodies.displayName) | Should-BeCollection @('ENTRALAB-sound')
                @($script:Placed) | Should-BeCollection @('created-sound')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'sound'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString "$Id,*"
                "$($received[1])" | Should-BeLikeString $Message
            }
        }

        It 'contains and returns a group whose members Graph refused, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        $isMember = $item.Url -like '*/members/$ref'
                        $group = [PSCustomObject]@{ id = "created-$($item.Reference)" }
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = -not $isMember
                            Status = if ($isMember) { 403 } else { 201 }
                            Body = if ($isMember) { $null } else { $group }
                            Error = if ($isMember) { 'Authorization_RequestDenied' } else { $null }
                        }
                    }
                }
                # Tier 3 holds two users.
                $runArgs = @{
                    GroupKey = 'nested-tier3'; PassThru = $true; Confirm = $false; ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGroup @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                @($script:Placed) | Should-BeCollection @('created-nested-tier3')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'nested-tier3'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraGroupMembershipNotAdded,*'
                "$($received[1])" |
                    Should-Be '2 group membership(s) could not be added. First error: Authorization_RequestDenied'
            }
        }

        Context 'Refusals' {

            It 'reports a group Graph refused as an error, which the seed counts as a failed step' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraBatch {
                        @(foreach ($item in $Request) {
                                [PSCustomObject]@{
                                    PSTypeName = 'EntraBatchResult'
                                    Reference = $item.Reference
                                    Success = $false
                                    Status = 400
                                    Body = $null
                                    Error = 'Request_BadRequest'
                                }
                            })
                    }

                    $output = @(New-EntraGroup -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors.Count | Should-BeGreaterThan 0
                    @($errors | Where-Object { "$_" -notlike 'Could not create group*Request_BadRequest*' }) |
                        Should-BeCollection -Count 0
                }
            }
        }
    }
}
