#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    An invitation is the one object this module creates that can leave the tenant: it names an
    email address, and Entra will mail it. So the first Context here is about mail, and it is
    the same shape as the Conditional Access state tests - the safety property is that it is not
    configurable, not that the default happens to be right.

    The second Context pins the shape the four rows exist to produce. If a later edit made
    userType agree with the #EXT# marker on every row, the data would still look reasonable and
    would have stopped breaking the scripts it is for.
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
            'SentRequests', 'TestMemberRefusal', 'NewGraphFailure'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraGuestUser' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # What Invoke-EntraRequest raises: the status of the answer is in the data of the exception.
            $script:NewGraphFailure = {
                param([int]$Status, [string]$Message)
                $failure = [System.Exception]::new($Message)
                $failure.Data['EntraStatusCode'] = $Status
                $failure
            }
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

            $script:SentRequests = [System.Collections.Generic.List[object]]::new()

            Mock Get-EntraSeededObject { @() }
            Mock Get-EntraSeededObject {
                @([PSCustomObject]@{ id = 'au-users'; displayName = 'ENTRALAB-Users' })
            } -ParameterFilter { $Type -eq 'AdministrativeUnits' }

            Mock Resolve-EntraSeededId { "group-$Key" }
            Mock Add-EntraUnitMember { 0 }
            Mock Invoke-EntraBatch { @() }
            Mock New-TestPassword { 'not-a-real-password' }

            Mock Invoke-EntraRequest {
                $script:SentRequests.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })

                # Nothing exists yet. The GET is the idempotence probe, and the invited branch
                # reads an empty collection while the direct branch expects a 404.
                if ($Method -eq 'GET') {
                    if ($Path -like '/users/*') {
                        throw (& $script:NewGraphFailure 404 'Request_ResourceNotFound')
                    }
                    return @()
                }
                if ($Path -eq '/invitations') {
                    return [PSCustomObject]@{ invitedUser = [PSCustomObject]@{ id = "guest-$($script:SentRequests.Count)" } }
                }
                return [PSCustomObject]@{ id = "user-$($script:SentRequests.Count)" }
            }
        }
    }

    Context 'Parameter Validation' {

        Context 'Nothing ever leaves the tenant' {

            It 'exposes no parameter that could make it send mail' {
                $command = Get-Command New-EntraGuestUser
                $command.Parameters.Keys | Should-NotContainCollection @('SendInvitationMessage')
                $command.Parameters.Keys | Should-NotContainCollection @('SendMail')
                $command.Parameters.Keys | Should-NotContainCollection @('Notify')
            }
        }
    }

    Context 'Core Functionality' {

        It 'reuses the identities it finds, unless <Case>' -ForEach @(
            @{ Case = 'none was deleted'; Deleted = $false }
            @{ Case = 'they were deleted a moment ago'; Deleted = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Deleted = $Deleted } {
                param($Deleted)
                Mock Invoke-EntraRequest { [PSCustomObject]@{ id = 'listed' } } -ParameterFilter {
                    $Method -eq 'GET'
                }
                if ($Deleted) {
                    Mock Select-EntraLiveObject { }
                } else {
                    Mock Select-EntraLiveObject { $InputObject }
                }

                $null = New-EntraGuestUser -Confirm:$false -WarningAction SilentlyContinue

                $made = @($script:SentRequests | Where-Object { $_.Path -in '/invitations', '/users' }).Count
                $made | Should-Be $(if ($Deleted) { @(Get-EntraSeedData -Name EntraGuestUsers).Count } else { 0 })
            }
        }

        Context 'Nothing ever leaves the tenant' {

            It 'never asks Entra to send an invitation message' {
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $invitations = @($script:SentRequests | Where-Object { $_.Path -eq '/invitations' })
                    $invitations.Count | Should-BeGreaterThan 0

                    foreach ($invitation in $invitations) {
                        $invitation.Body.sendInvitationMessage | Should-BeFalse
                    }
                }
            }

            It 'invites only addresses nobody can receive' {
                # Asserted on what is actually sent rather than on the CSV, because the address is
                # built at run time by substituting the prefix and a template bug could put a real
                # domain on the wire while the data still reads correctly.
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $sentInvitations = @($script:SentRequests | Where-Object { $_.Path -eq '/invitations' })
                    $sentInvitations.Count | Should-BeGreaterThan 0
                    foreach ($invitation in $sentInvitations) {
                        $domain = ($invitation.Body.invitedUserEmailAddress -split '@')[-1]
                        @('example.com', 'example.net', 'example.org') | Should-ContainCollection @($domain)
                    }
                }
            }

            It 'redirects redemption to a reserved domain too' {
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $sentInvitations = @($script:SentRequests | Where-Object { $_.Path -eq '/invitations' })
                    $sentInvitations.Count | Should-BeGreaterThan 0
                    foreach ($invitation in $sentInvitations) {
                        $invitation.Body.inviteRedirectUrl | Should-MatchString '^https://example\.com/'
                    }
                }
            }
        }

        Context 'The shape the rows exist to produce' {

            It 'carries the seed prefix into every invited address' {
                # What keeps a B2B guest findable at teardown. Entra mints the UPN from this
                # address, so the prefix survives into it only from the local part.
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $sentInvitations = @($script:SentRequests | Where-Object { $_.Path -eq '/invitations' })
                    $sentInvitations.Count | Should-BeGreaterThan 0
                    foreach ($invitation in $sentInvitations) {
                        $invitation.Body.invitedUserEmailAddress | Should-MatchString '^ENTRALAB-'
                    }
                }
            }

            It 'invites one external identity as a member rather than a guest' {
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $invitations = @($script:SentRequests | Where-Object { $_.Path -eq '/invitations' })
                    @($invitations | Where-Object { $_.Body.invitedUserType -eq 'Member' }).Count |
                        Should-BeGreaterThan 0
                    @($invitations | Where-Object { $_.Body.invitedUserType -eq 'Guest' }).Count |
                        Should-BeGreaterThan 0
                }
            }

            It 'creates one guest locally, so userType and the UPN disagree in both directions' {
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $direct = @($script:SentRequests |
                            Where-Object { $_.Method -eq 'POST' -and $_.Path -eq '/users' })

                    $direct.Count | Should-BeGreaterThan 0
                    foreach ($post in $direct) {
                        $post.Body.userType | Should-Be 'Guest'

                        # An ordinary in-tenant UPN. This is the row that has no #EXT# in it, which
                        # is the whole reason it is created through a different endpoint.
                        $post.Body.userPrincipalName | Should-MatchString '@contoso\.onmicrosoft\.com$'
                    }
                }
            }

            It 'tags every identity it creates, whichever endpoint made it' {
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $patches = @($script:SentRequests | Where-Object { $_.Method -eq 'PATCH' })
                    $patches.Count | Should-BeGreaterThan 0

                    foreach ($patch in $patches) {
                        $patch.Body.onPremisesExtensionAttributes.extensionAttribute15 |
                            Should-MatchString '\S'
                    }
                }
            }

            It 'leaves at least one external identity with no usageLocation' {
                # The default state of every invitation, and the state in which licence assignment
                # fails. Sending a usageLocation on all four would quietly remove that case.
                InModuleScope TestEnvironment {
                    New-EntraGuestUser | Out-Null

                    $patches = @($script:SentRequests | Where-Object { $_.Method -eq 'PATCH' })
                    @($patches | Where-Object { -not $_.Body.ContainsKey('usageLocation') }).Count |
                        Should-BeGreaterThan 0
                }
            }
        }

        Context 'A caller that stops early' {

            It 'still places the guests in their unit when only the first object is taken' {
                # The group joins and the placement run after the loop. Written as each guest is
                # made, -PassThru would let Select-Object -First 1 end the command before them, and
                # leave the guests outside the unit teardown finds them by.
                InModuleScope TestEnvironment {
                    $first = @(New-EntraGuestUser -PassThru | Select-Object -First 1)

                    $first | Should-BeCollection -Count 1
                    Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly
                }
            }
        }

        Context 'What is not a failure' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Three of the four rows join a group, and each join is answered.
                    $script:TestMemberRefusal = $null
                    Mock Invoke-EntraBatch {
                        foreach ($item in $Request) {
                            [PSCustomObject]@{
                                PSTypeName = 'EntraBatchResult'
                                Reference = $item.Reference
                                Success = $null -eq $script:TestMemberRefusal
                                Status = if ($script:TestMemberRefusal) { 400 } else { 204 }
                                Body = $null
                                Error = $script:TestMemberRefusal
                            }
                        }
                    }
                }
            }

            It 'takes a membership that already exists as there, and writes no error for it' {
                InModuleScope TestEnvironment {
                    $script:TestMemberRefusal = 'One or more added object references already exist'

                    $output = @(New-EntraGuestUser -PassThru -ErrorAction Continue 2>&1)

                    $output | Should-BeCollection -Count 4
                    $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                    Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter { @($Request).Count -eq 3 }
                }
            }

            It 'has a membership sent again while the directory does not show the guest or the group yet' {
                InModuleScope TestEnvironment {
                    $null = New-EntraGuestUser -ErrorAction Stop

                    Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                        $Activity -eq 'Adding external identities to groups' -and $RetryOnNotFound
                    }
                }
            }

            It 'returns every guest, then an error for each group not seeded, under <Preference>' -ForEach @(
                @{ Preference = 'Stop'; Errors = 1 }
                @{ Preference = 'Continue'; Errors = 3 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference; Errors = $Errors } {
                    param($Preference, $Errors)
                    Mock Resolve-EntraSeededId { }

                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-EntraGuestUser -PassThru -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    $received | Should-BeCollection -Count (4 + $Errors)
                    $received[0..3] | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                    $received[4].FullyQualifiedErrorId | Should-BeLikeString 'EntraGuestGroupNotFound,*'
                    "$($received[4])" | Should-BeLikeString "Guest '*' names group '*', which does not exist*"
                    Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
                }
            }

            It 'sends nothing and writes no error under -WhatIf' {
                InModuleScope TestEnvironment {
                    $output = @(New-EntraGuestUser -PassThru -WhatIf -ErrorAction Continue 2>&1)

                    $output | Should-BeCollection -Count 0
                    @($script:SentRequests | Where-Object { $_.Method -ne 'GET' }) | Should-BeCollection -Count 0
                    Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'neither reuses nor creates <Key> when Graph answers <Status> for it, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Preference = $preference
                    Key = 'gmember'
                    Target = 'ENTRALAB-gmember@example.com'
                    Status = 503
                }
                @{
                    Preference = $preference
                    Key = 'glocal'
                    Target = 'ENTRALAB-glocal@contoso.onmicrosoft.com'
                    Status = 503
                }
                @{
                    Preference = $preference
                    Key = 'glocal'
                    Target = 'ENTRALAB-glocal@contoso.onmicrosoft.com'
                    Status = 403
                }
            }
        ) {
            $parameters = @{ Key = $Key; Target = $Target; Status = $Status; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Key, $Target, $Status, $Preference)
                $refusedTarget = $Target
                $refusedStatus = $Status
                Mock Invoke-EntraRequest {
                    throw (& $script:NewGraphFailure $refusedStatus "HTTP $refusedStatus from Graph")
                } -ParameterFilter {
                    $Method -eq 'GET' -and
                    ($Path -eq "/users/$([uri]::EscapeDataString($refusedTarget))" -or
                    ($Query -and $Query['$filter'] -eq "mail eq '$refusedTarget'"))
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 4
                $others = @('gpending', 'gmember', 'gconverted', 'glocal' | Where-Object { $_ -ne $Key })
                @($received[0..2].Key) | Should-BeCollection $others
                $received[3].FullyQualifiedErrorId | Should-BeLikeString 'EntraGuestLookupFailed,*'
                $expected = "Could not look up '$Target', so it was neither reused nor created: " +
                    "HTTP $Status from Graph"
                "$($received[3])" | Should-Be $expected
                Should-Invoke Invoke-EntraRequest -Times 3 -Exactly -ParameterFilter { $Method -eq 'POST' }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 3 }
            }
        }

        It 'returns the guests when one group cannot be looked up, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Resolve-EntraSeededId { throw 'HTTP 503 reading groups' } -ParameterFilter {
                    $Key -eq 'dept-finance'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 5
                @($received[0..3].Key) | Should-BeCollection @('gpending', 'gmember', 'gconverted', 'glocal')
                $received[4].FullyQualifiedErrorId | Should-BeLikeString 'EntraGuestGroupLookupFailed,*'
                "$($received[4])" | Should-BeLikeString "*'dept-finance'*'gconverted'*HTTP 503 reading groups"
                Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter { @($Request).Count -eq 2 }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 4 }
            }
        }

        It 'goes on with the other guests when an invitation is refused, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraRequest { throw 'Authorization_RequestDenied' } -ParameterFilter {
                    $Path -eq '/invitations' -and $Body.invitedUserEmailAddress -like '*gpending*'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 4
                @($received[0..2].Key) | Should-BeCollection @('gmember', 'gconverted', 'glocal')
                $received[3].FullyQualifiedErrorId | Should-BeLikeString 'EntraGuestNotCreated,*'
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 3 }
            }
        }

        It 'goes on with the other guests when one cannot be created directly, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraRequest { throw 'Request_BadRequest' } -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/users'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 4
                @($received[0..2].Key) | Should-BeCollection @('gpending', 'gmember', 'gconverted')
                $received[3].FullyQualifiedErrorId | Should-BeLikeString 'EntraGuestNotCreated,*'
                "$($received[3])" |
                    Should-Be "Could not create 'ENTRALAB-glocal@contoso.onmicrosoft.com': Request_BadRequest"
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 3 }
            }
        }

        It 'returns and contains a guest whose attributes Graph refused, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                # The first guest is the second request: the look for an earlier one comes before it.
                Mock Invoke-EntraRequest { throw 'Authorization_RequestDenied' } -ParameterFilter {
                    $Method -eq 'PATCH' -and $Path -eq '/users/guest-2'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 5
                @($received[0..3].Key) | Should-BeCollection @('gpending', 'gmember', 'gconverted', 'glocal')
                $received[0].Id | Should-Be 'guest-2'
                $received[4].FullyQualifiedErrorId | Should-BeLikeString 'EntraGuestAttributesNotWritten,*'
                "$($received[4])" | Should-BeLikeString ("Created 'ENTRALAB-gpending@example.com' but could " +
                    'not write its attributes: *Authorization_RequestDenied*')
                Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter { @($Request).Count -eq 3 }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    @($ObjectId).Count -eq 4 -and $ObjectId -contains 'guest-2'
                }
            }
        }

        It 'returns and contains the guests when Graph refuses their groups, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = $false
                            Status = 403
                            Body = $null
                            Error = 'Authorization_RequestDenied'
                        }
                    }
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                # Three guests join a group. Under Stop the first of the three errors ends the command.
                $errorCount = if ($Preference -eq 'Stop') { 1 } else { 3 }
                $received | Should-BeCollection -Count (4 + $errorCount)
                @($received[0..3].Key) | Should-BeCollection @('gpending', 'gmember', 'gconverted', 'glocal')
                $received[4..($received.Count - 1)] | Should-All {
                    $_.FullyQualifiedErrorId -like 'EntraGuestMembershipNotAdded,*' -and
                    "$_" -like 'Could not add *->*: Authorization_RequestDenied'
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 4 }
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
                    GuestKey = 'glocal'; SkipGroups = $true
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraGuestUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                @($received[0] | ForEach-Object { $_.PSObject.TypeNames[0] }) |
                    Should-All { $_ -eq 'EntraGuestUser' }
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraContainmentFailed,*'
                "$($received[1])" | Should-BeLikeString '*were not placed in*HTTP 503 reading units*'
            }
        }

        Context 'Refusals' {

            It 'reports an invitation the tenant does not allow as an error that names the permission' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        throw 'Graph POST failed with HTTP 403: Guest invitations not allowed for your company.'
                    } -ParameterFilter { $Path -eq '/invitations' }

                    $output = @(New-EntraGuestUser -PassThru -ErrorAction Continue 2>&1)

                    # Three rows are invited; the fourth is created directly and still is.
                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors | Should-BeCollection -Count 3
                    $errors | Should-All { "$_" -like "Could not invite 'ENTRALAB-*@example.com': *Grant it User.Invite.All*" }
                    $created = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                    $created | Should-BeCollection -Count 1
                    $created[0].Key | Should-Be 'glocal'
                }
            }

            It 'reports any other refused invitation as an error carrying what Graph said' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        throw 'Authorization_RequestDenied'
                    } -ParameterFilter { $Path -eq '/invitations' }

                    $output = @(New-EntraGuestUser -PassThru -ErrorAction Continue 2>&1)

                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors | Should-BeCollection -Count 3
                    "$($errors[0])" |
                        Should-Be "Could not invite 'ENTRALAB-gpending@example.com': Authorization_RequestDenied"
                }
            }
        }
    }
}
