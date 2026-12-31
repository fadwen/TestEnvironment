#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Verification is only worth having if it agrees with the seed about what a seeded object is
    called, and disagrees with the tenant when a name came back wrong. So the tenant here is built
    from the module's own seed files by the rules the seed applies - a UPN from the prefix, the key
    and the suffix; groups, devices and applications behind the prefix; members read in one batch
    per group - and the verifier must pass against it. Then one user is removed, one display name
    is swapped for its decomposed twin that -eq calls equal, one group is added that the data never
    names, and one membership is dropped, and every one of those must be named in the result.

    The licence-gated types are counted and never judged, because a tenant without P2 is not a
    fault of the seed.

    Everything is mocked. The tenant is never reached.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Asked', 'AskedOfUsers', 'CoreNames', 'DeletedId', 'ExpectedPairs', 'ExtensionNames', 'Fixture',
            'GuestRows', 'GuestOnlyRows', 'ManagerOf', 'MembersByGroupId', 'OtherGroup', 'Reads', 'RefusedGroup',
            'StaticGroups', 'UserRows'
        )
    }
}

Describe 'Test-EntraEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; UpnSuffix = 'lab.example.com'; AuthType = 'ClientAssertion' } }
            Mock Get-EntraSeedMarker { [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' } }

            $userRows = @(Get-EntraSeedData -Name EntraUsers)
            $guestRows = @(Get-EntraSeedData -Name EntraGuestUsers)
            $groupRows = @(Get-EntraSeedData -Name EntraGroups)
            $deviceRows = @(Get-EntraSeedData -Name EntraDevices)
            $applicationRows = @(Get-EntraSeedData -Name EntraApplications)

            $extension = 'extension_11111111222233334444555555555555_{0}'
            $extensionRows = @(Get-EntraSeedData -Name EntraDirectoryExtensions)
            $script:ExtensionNames = [System.Collections.Generic.List[string]]@($extensionRows.Name)
            Mock Get-EntraExtensionProperty {
                foreach ($name in $script:ExtensionNames) {
                    [PSCustomObject]@{
                        id = "x-$name"; name = 'extension_11111111222233334444555555555555_{0}' -f $name
                    }
                }
            }

            $upn = { param($key) 'ZZ-TEST-{0}@lab.example.com' -f $key }
            $script:Fixture = @{
                Users = [System.Collections.Generic.List[object]]@(
                    @($userRows | ForEach-Object {
                            [PSCustomObject]@{
                                id = "u-$($_.Key)"; userPrincipalName = & $upn $_.Key
                                displayName = $_.DisplayName; userType = 'Member'
                                ($extension -f 'labSeedTag') = 'ZZ-TEST-seed'
                                ($extension -f 'labBadgeId') = 'BADGE-1'
                            }
                        }) +
                    @($guestRows | ForEach-Object {
                            # Entra mints the UPN of an invited guest, and the seed gives one made in
                            # the tenant an ordinary one.
                            $guestUpn = "zz-test-$($_.Key)_example.com#EXT#@lab.example.com"
                            if ($_.CreationMethod -eq 'Direct') { $guestUpn = & $upn $_.Key }
                            [PSCustomObject]@{
                                id = "guest-$($_.Key)"
                                userPrincipalName = $guestUpn
                                displayName = $_.DisplayName; userType = $_.UserType
                                ($extension -f 'labSeedTag') = 'ZZ-TEST-seed'
                                ($extension -f 'labBadgeId') = 'BADGE-1'
                            }
                        })
                )
                Groups = [System.Collections.Generic.List[object]]@($groupRows | ForEach-Object {
                        [PSCustomObject]@{
                            id = "g-$($_.Key)"; displayName = 'ZZ-TEST-{0}' -f $_.DisplayName
                            ($extension -f 'labCostCentre') = 'CC-1'
                        }
                    })
                Devices = @($deviceRows | ForEach-Object { [PSCustomObject]@{ id = "d-$($_.Key)"; displayName = 'ZZ-TEST-{0}' -f $_.DisplayName } })
                # The schema application that carries the directory extensions is seeded by the
                # extension step and named by no row.
                Applications = (@($applicationRows | ForEach-Object { [PSCustomObject]@{ id = "a-$($_.Key)"; displayName = 'ZZ-TEST-{0}' -f $_.DisplayName } }) +
                    @([PSCustomObject]@{
                            id = 'a-schema'; appId = '11111111-2222-3333-4444-555555555555'
                            displayName = 'ZZ-TEST-Schema'
                        }))
                ConditionalAccessPolicies = @([PSCustomObject]@{ id = 'ca-1'; displayName = 'ZZ-TEST-Report only' })
            }

            # Members as the directory answers them: a user by UPN, a nested group by display name.
            $groupNameByKey = @{}
            foreach ($row in $groupRows) { $groupNameByKey[$row.Key] = 'ZZ-TEST-{0}' -f $row.DisplayName }
            $script:MembersByGroupId = @{}
            foreach ($row in $groupRows) {
                $script:MembersByGroupId["g-$($row.Key)"] = [System.Collections.Generic.List[object]]@(
                    @($row.Members -split ';' | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ id = "u-$_"; userPrincipalName = & $upn $_; displayName = 'x' } }) +
                    @($row.MemberGroups -split ';' | Where-Object { $_ } | ForEach-Object { [PSCustomObject]@{ id = "g-$_"; displayName = $groupNameByKey[$_] } })
                )
            }
            foreach ($row in $guestRows) {
                $guest = $script:Fixture.Users | Where-Object { $_.id -eq "guest-$($row.Key)" }
                foreach ($key in @($row.Groups -split ';' | Where-Object { $_ })) {
                    $script:MembersByGroupId["g-$key"].Add([PSCustomObject]@{
                            id = $guest.id; userPrincipalName = $guest.userPrincipalName; displayName = 'x'
                        })
                }
            }
            $script:UserRows = $userRows
            # The first nine rows also have the attributes that the data marks as core.
            $script:CoreNames = @(($extensionRows | Where-Object { $_.AppliesTo -eq 'core' }).Name)
            foreach ($row in $userRows | Select-Object -First 9) {
                $user = $script:Fixture.Users | Where-Object { $_.id -eq "u-$($row.Key)" }
                foreach ($name in $script:CoreNames) {
                    # False and zero are values too.
                    $value = if ($name -eq 'labIsContractor') { $false } else { 0 }
                    Add-Member -InputObject $user -NotePropertyName ($extension -f $name) -NotePropertyValue $value
                }
            }
            $script:GuestRows = $guestRows
            $script:StaticGroups = @($groupRows | Where-Object { $_.MembershipType -ne 'Dynamic' -and ($_.Members -or $_.MemberGroups) }).Count
            $script:ExpectedPairs = @($groupRows | Where-Object { $_.MembershipType -ne 'Dynamic' } | ForEach-Object {
                    @($_.Members -split ';' | Where-Object { $_ }) + @($_.MemberGroups -split ';' | Where-Object { $_ })
                }).Count

            # What was deleted is still in the listing, except for a caller that asks to leave it out.
            $script:DeletedId = @()
            Mock Get-EntraSeededObject {
                if ($script:Fixture.ContainsKey($Type)) {
                    @($script:Fixture[$Type]) |
                        Where-Object { -not ($SkipDeleted -and $_.id -in $script:DeletedId) }
                }
            }
            Mock Invoke-EntraBatch {
                foreach ($item in @($Request)) {
                    if ($item.Url -notmatch '^/groups/(.+?)/members') { throw "Unexpected batch request $($item.Url)" }
                    [PSCustomObject]@{ Reference = $item.Reference; Success = $true; Status = 200; Body = [PSCustomObject]@{ value = $script:MembersByGroupId[$matches[1]].ToArray() } }
                }
            }
            # The manager of each user by id, as the data names them.
            $script:ManagerOf = @{}
            foreach ($row in $userRows | Where-Object { $_.Manager }) {
                $script:ManagerOf["u-$($row.Key)"] = "u-$($row.Manager)"
            }
            Mock Invoke-EntraRequest {
                if ($Path -ne '/users' -or $Query['$expand'] -ne 'manager($select=id)') {
                    throw "Unexpected request $Method $Path"
                }
                foreach ($user in $script:Fixture.Users) {
                    $answer = [PSCustomObject]@{ id = $user.id }
                    if ($script:ManagerOf.ContainsKey($user.id)) {
                        $manager = [PSCustomObject]@{ id = $script:ManagerOf[$user.id] }
                        Add-Member -InputObject $answer -NotePropertyName manager -NotePropertyValue $manager
                    }
                    $answer
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'passes against a tenant that holds exactly what the data describes, and counts what the licence decides' {
            InModuleScope TestEnvironment {
                $result = Test-EntraEnvironment -Quiet

                $result.Provider | Should-Be 'Entra'
                $result.Target | Should-Be 'tenant-1'
                $result.Passed | Should-BeTrue
                @($result.Checks | Where-Object { $_.Passed -eq $false }) | Should-BeCollection -Count 0

                ($result.Checks | Where-Object { $_.Name -eq 'Users' }).Expected | Should-Be $script:UserRows.Count
                $guests = $result.Checks | Where-Object { $_.Name -eq 'Guests' }
                $guests.Kind | Should-Be 'Count'
                $guests.Expected | Should-Be $script:GuestRows.Count
                $guests.Passed | Should-BeTrue
                # The data has a guest that is a member by its type and one with an ordinary UPN.
                @($script:GuestRows.UserType) | Should-ContainCollection 'Member'
                @($script:GuestRows.CreationMethod) | Should-ContainCollection 'Direct'
                $memberships = $result.Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $memberships.Expected | Should-Be $script:ExpectedPairs
                $memberships.Found | Should-Be $script:ExpectedPairs
                # Three of the four guests are in a group, one of each way to be external.
                $guestMemberships = $result.Checks | Where-Object { $_.Name -eq 'Guest memberships' }
                $guestMemberships.Expected | Should-Be 3
                $guestMemberships.Found | Should-Be 3
                $withManager = @($script:UserRows | Where-Object { $_.Manager }).Count
                $withManager | Should-BeGreaterThan 0
                ($result.Checks | Where-Object { $_.Name -eq 'User managers' }).Expected | Should-Be $withManager

                $policies = $result.Checks | Where-Object { $_.Name -eq 'ConditionalAccessPolicies' }
                $policies.Found | Should-Be 1
                $policies.Passed | Should-BeNull
                ($result.Checks | Where-Object { $_.Name -eq 'RoleEligibilities' }).Found | Should-Be 0

                # One batch, one request per static group with members, never a request per member.
                Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter { @($Request).Count -eq $script:StaticGroups }
            }
        }

        It 'names a user <Case>' -ForEach @(
            @{ Case = 'without a manager'; Manager = $null }
            @{ Case = 'with another manager than the data names'; Manager = 'u-svcreporting' }
            @{ Case = 'whose manager is nobody the seed made'; Manager = 'somebody-real' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Manager = $Manager } {
                param($Manager)
                $row = @($script:UserRows | Where-Object { $_.Manager })[0]
                $script:ManagerOf.Remove("u-$($row.Key)")
                if ($Manager) { $script:ManagerOf["u-$($row.Key)"] = $Manager }

                $result = Test-EntraEnvironment -SkipMembership -Quiet

                $result.Passed | Should-BeFalse
                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('User managers')
                $expected = 'ZZ-TEST-{0}@lab.example.com <- ZZ-TEST-{1}@lab.example.com' -f $row.Key, $row.Manager
                @($failed[0].Missing) | Should-BeCollection @($expected)
            }
        }

        It 'names a missing user among the managers, and everybody who reported to them' {
            InModuleScope TestEnvironment {
                $gone = @($script:UserRows | Where-Object { $_.Manager } |
                        Where-Object { @($script:UserRows.Manager) -contains $_.Key })[0]
                $user = $script:Fixture.Users | Where-Object { $_.id -eq "u-$($gone.Key)" }
                $null = $script:Fixture.Users.Remove($user)
                $reports = @($script:UserRows | Where-Object { $_.Manager -eq $gone.Key })
                # Entra clears the manager with the user.
                foreach ($row in $reports) { $script:ManagerOf.Remove("u-$($row.Key)") }

                $managers = (Test-EntraEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'User managers' }

                $reports.Count | Should-BeGreaterThan 0
                $expected = @($gone) + $reports | ForEach-Object {
                    'ZZ-TEST-{0}@lab.example.com <- ZZ-TEST-{1}@lab.example.com' -f $_.Key, $_.Manager
                }
                @($managers.Missing) | Should-BeCollection @($expected) -IgnoreOrder
            }
        }

        It 'names what was deleted and is still listed, and reads nothing of it' {
            InModuleScope TestEnvironment {
                # The deleted group is listed after the one that was made in its place, and it is empty.
                $group = $script:Fixture.Groups |
                    Where-Object { $script:MembersByGroupId[$_.id].Count -gt 0 } | Select-Object -First 1
                $old = $group.PSObject.Copy()
                $old.id = 'g-deleted'
                $script:Fixture.Groups.Add($old)
                $script:MembersByGroupId['g-deleted'] = [System.Collections.Generic.List[object]]::new()
                $memberId = $script:MembersByGroupId.Values | ForEach-Object { $_.id } |
                    Where-Object { $_ -like 'u-*' }
                $user = $script:Fixture.Users | Where-Object { $_.id -eq @($memberId)[0] }
                $guest = $script:Fixture.Users | Where-Object { $_.id -like 'guest-*' } | Select-Object -First 1
                $application = $script:Fixture.Applications[0]
                $policy = $script:Fixture.ConditionalAccessPolicies[0]
                $script:DeletedId = @('g-deleted', $user.id, $guest.id, $application.id, $policy.id)

                $checks = (Test-EntraEnvironment -Quiet).Checks

                @(($checks | Where-Object { $_.Name -eq 'Users' }).Missing) |
                    Should-BeCollection @($user.userPrincipalName)
                @(($checks | Where-Object { $_.Name -eq 'Applications' }).Missing) |
                    Should-BeCollection @($application.displayName)
                ($checks | Where-Object { $_.Name -eq 'Groups' }).Passed | Should-BeTrue
                # The groups still list the deleted user as a member.
                $expected = foreach ($listed in $script:Fixture.Groups) {
                    if ($script:MembersByGroupId[$listed.id].id -contains $user.id) {
                        '{0} <- {1}' -f $listed.displayName, $user.userPrincipalName
                    }
                }
                @(($checks | Where-Object { $_.Name -eq 'Group memberships' }).Missing) |
                    Should-BeCollection @($expected) -IgnoreOrder
                ($checks | Where-Object { $_.Name -eq 'Guest memberships' }).Passed | Should-BeTrue
                ($checks | Where-Object { $_.Name -eq 'Guests' }).Found | Should-Be ($script:GuestRows.Count - 1)
                ($checks | Where-Object { $_.Name -eq 'ConditionalAccessPolicies' }).Found | Should-Be 0
            }
        }

        It 'does not count the memberships of a deleted <Kind> for the one that was made in its place' -ForEach @(
            @{ Kind = 'user'; Type = 'Users'; Id = 'u-*' }
            @{ Kind = 'group'; Type = 'Groups'; Id = 'g-*' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type; Id = $Id } {
                param($Type, $Id)
                $memberId = @($script:MembersByGroupId.Values | ForEach-Object { $_.id } |
                        Where-Object { $_ -like $Id })[0]
                $old = $script:Fixture[$Type] | Where-Object { $_.id -eq $memberId }
                # The new one has the login and the name of the old one, and is in no group yet.
                $new = $old.PSObject.Copy()
                $new.id = 'made-again'
                $script:Fixture[$Type].Add($new)
                $script:MembersByGroupId['made-again'] = $script:MembersByGroupId[$memberId]
                $script:DeletedId = @($memberId)

                $checks = (Test-EntraEnvironment -Quiet).Checks

                $name = if ($Type -eq 'Users') { $new.userPrincipalName } else { $new.displayName }
                $expected = foreach ($listed in $script:Fixture.Groups | Where-Object { $_.id -ne $memberId }) {
                    if ($script:MembersByGroupId[$listed.id].id -contains $memberId) {
                        '{0} <- {1}' -f $listed.displayName, $name
                    }
                }
                @($expected).Count | Should-BeGreaterThan 0
                ($checks | Where-Object { $_.Name -eq $Type }).Passed | Should-BeTrue
                @(($checks | Where-Object { $_.Name -eq 'Group memberships' }).Missing) |
                    Should-BeCollection @($expected) -IgnoreOrder
            }
        }

        It 'names an extension that does not exist, once, and asks for the values of the others alone' {
            InModuleScope TestEnvironment {
                $null = $script:ExtensionNames.Remove('labBadgeId')

                $result = Test-EntraEnvironment -SkipMembership -Quiet

                $extensions = $result.Checks | Where-Object { $_.Name -eq 'Directory extensions' }
                $extensions.Passed | Should-BeFalse
                @($extensions.Missing) | Should-BeCollection @('labBadgeId')
                ($result.Checks | Where-Object { $_.Name -eq 'Directory extension values' }).Passed | Should-BeTrue
                # Graph gives the value of an extension only to a request that names it.
                $script:Asked = 'extension_11111111222233334444555555555555_{0}'
                $script:AskedOfUsers = @('labSeedTag') + $script:CoreNames | ForEach-Object { $script:Asked -f $_ }
                Should-Invoke Get-EntraSeededObject -Times 1 -Exactly -ParameterFilter {
                    $Type -eq 'Users' -and "$Property" -eq "$script:AskedOfUsers"
                }
                Should-Invoke Get-EntraSeededObject -Times 1 -Exactly -ParameterFilter {
                    $Type -eq 'Groups' -and "$Property" -eq ($script:Asked -f 'labCostCentre')
                }
            }
        }

        It 'names every extension when the schema application is gone, and judges no value' {
            InModuleScope TestEnvironment {
                $others = @($script:Fixture.Applications | Where-Object { $_.id -ne 'a-schema' })
                $script:Fixture.Applications = $others

                $result = Test-EntraEnvironment -SkipMembership -Quiet

                $extensions = $result.Checks | Where-Object { $_.Name -eq 'Directory extensions' }
                @($extensions.Missing) | Should-BeCollection -Count 10
                ($result.Checks | Where-Object { $_.Name -eq 'Directory extension values' }).Expected | Should-Be 0
                Should-NotInvoke Get-EntraExtensionProperty
            }
        }

        It 'finds no extension when the schema application is listed and already deleted' {
            InModuleScope TestEnvironment {
                Mock Get-EntraExtensionProperty {
                    $failure = [System.Exception]::new('Graph GET failed with HTTP 404: not found')
                    $failure.Data['EntraStatusCode'] = 404
                    throw $failure
                }

                $result = Test-EntraEnvironment -SkipMembership -Quiet -ErrorAction Stop

                $extensions = $result.Checks | Where-Object { $_.Name -eq 'Directory extensions' }
                $extensions.Passed | Should-BeFalse
                @($extensions.Missing) | Should-BeCollection -Count 10
                ($result.Checks | Where-Object { $_.Name -eq 'Directory extension values' }).Expected | Should-Be 0
                # The listing is still what says whether the application is there.
                ($result.Checks | Where-Object { $_.Name -eq 'Applications' }).Passed | Should-BeTrue
            }
        }

        It 'ends when the extensions could not be read, and takes no refusal for an empty answer' {
            InModuleScope TestEnvironment {
                Mock Get-EntraExtensionProperty {
                    $failure = [System.Exception]::new('Graph GET failed with HTTP 403: denied')
                    $failure.Data['EntraStatusCode'] = 403
                    throw $failure
                }

                { Test-EntraEnvironment -SkipMembership -Quiet -ErrorAction Continue } |
                    Should-Throw -ExceptionMessage '*HTTP 403*'
            }
        }

        It 'names a user, a guest and a group without a value, and a user that is gone' {
            InModuleScope TestEnvironment {
                $empty = $script:Fixture.Users | Where-Object { $_.id -eq 'u-jnino' }
                $empty.PSObject.Properties.Remove('extension_11111111222233334444555555555555_labSeedTag')
                $guest = @($script:Fixture.Users | Where-Object { $_.userType -eq 'Guest' })[0]
                $guest.extension_11111111222233334444555555555555_labBadgeId = ''
                $gone = $script:Fixture.Users | Where-Object { $_.id -eq 'u-awhitfield' }
                $null = $script:Fixture.Users.Remove($gone)
                $script:Fixture.Groups[0].extension_11111111222233334444555555555555_labCostCentre = $null

                $values = (Test-EntraEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'Directory extension values' }

                $values.Passed | Should-BeFalse
                $expected = @(
                    'ZZ-TEST-awhitfield@lab.example.com: no labSeedTag'
                    'ZZ-TEST-awhitfield@lab.example.com: no labBadgeId'
                    '{0}: no labBadgeId' -f $guest.userPrincipalName
                    'ZZ-TEST-jnino@lab.example.com: no labSeedTag'
                    '{0}: no labCostCentre' -f $script:Fixture.Groups[0].displayName
                    foreach ($name in $script:CoreNames) { 'ZZ-TEST-awhitfield@lab.example.com: no {0}' -f $name }
                )
                @($values.Missing) | Should-BeCollection $expected -IgnoreOrder
                # Two values for each user and guest, one for each group, and the core ones of nine users.
                $people = $script:UserRows.Count + $script:GuestRows.Count
                $core = 9 * $script:CoreNames.Count
                $values.Expected | Should-Be (2 * $people + $script:Fixture.Groups.Count + $core)
            }
        }

        It 'judges the values of the guest who is invited as a member and of the one who is created here' {
            InModuleScope TestEnvironment {
                $converted = $script:Fixture.Users | Where-Object { $_.id -eq 'guest-gconverted' }
                $local = $script:Fixture.Users | Where-Object { $_.id -eq 'guest-glocal' }
                foreach ($guest in $converted, $local) {
                    $guest.extension_11111111222233334444555555555555_labBadgeId = $null
                }

                $values = (Test-EntraEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'Directory extension values' }

                @($values.Missing) | Should-BeCollection -IgnoreOrder @(
                    'zz-test-gconverted_example.com#EXT#@lab.example.com: no labBadgeId'
                    'ZZ-TEST-glocal@lab.example.com: no labBadgeId')
            }
        }

        It 'judges no value of a guest that is not there, whose invitation may have been refused' {
            InModuleScope TestEnvironment {
                $guest = @($script:Fixture.Users | Where-Object { $_.userType -eq 'Guest' })[0]
                $null = $script:Fixture.Users.Remove($guest)

                $values = (Test-EntraEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'Directory extension values' }

                $values.Passed | Should-BeTrue
                $people = $script:UserRows.Count + $script:GuestRows.Count - 1
                $core = 9 * $script:CoreNames.Count
                $values.Expected | Should-Be (2 * $people + $script:Fixture.Groups.Count + $core)
            }
        }

        It 'names a value that only the first nine users of the data have when one of them lacks it' {
            InModuleScope TestEnvironment {
                $row = $script:UserRows[8]
                $user = $script:Fixture.Users | Where-Object { $_.id -eq "u-$($row.Key)" }
                $user.extension_11111111222233334444555555555555_labRiskScore = $null

                $values = (Test-EntraEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'Directory extension values' }

                @($values.Missing) |
                    Should-BeCollection @("ZZ-TEST-$($row.Key)@lab.example.com: no labRiskScore")
            }
        }

        It 'names a missing user, a name that came back decomposed, and a group the data never describes' {
            InModuleScope TestEnvironment {
                $gone = $script:Fixture.Users | Where-Object { $_.userPrincipalName -eq 'ZZ-TEST-awhitfield@lab.example.com' }
                $null = $script:Fixture.Users.Remove($gone)

                $jose = $script:Fixture.Users | Where-Object { $_.userPrincipalName -eq 'ZZ-TEST-jnino@lab.example.com' }
                $decomposed = 'Jose' + [string][char]0x0301 + ' Nin' + [string][char]0x0303 + 'o'
                ($decomposed -eq $jose.displayName) | Should-BeTrue
                $jose.displayName = $decomposed

                $script:Fixture.Groups.Add([PSCustomObject]@{ id = 'g-stray'; displayName = 'ZZ-TEST-Stray' })

                $result = Test-EntraEnvironment -Quiet
                $result.Passed | Should-BeFalse

                @(($result.Checks | Where-Object { $_.Name -eq 'Users' }).Missing) | Should-BeCollection @('ZZ-TEST-awhitfield@lab.example.com')
                $names = $result.Checks | Where-Object { $_.Name -eq 'User display names' }
                @($names.Missing).Count | Should-Be 1
                $names.Missing[0] | Should-MatchString '^jnino:'
                @(($result.Checks | Where-Object { $_.Name -eq 'Groups' }).Unexpected) | Should-BeCollection @('ZZ-TEST-Stray')
            }
        }

        It 'passes a tenant with no seeded devices, which the seed cannot create' {
            InModuleScope TestEnvironment {
                $script:Fixture.Devices = @()

                $result = Test-EntraEnvironment -Quiet

                $result.Passed | Should-BeTrue
                $devices = $result.Checks | Where-Object { $_.Name -eq 'Devices' }
                $devices.Passed | Should-BeTrue
                @($devices.Missing) | Should-BeCollection -Count 0
            }
        }

        It 'still names a seeded device the data does not describe, and judges the ones it does by codepoint' {
            InModuleScope TestEnvironment {
                $kept = @($script:Fixture.Devices | Select-Object -First 2)
                # The second described device comes back in another case, which is not the device
                # the data names, so it is unexpected rather than found.
                $folded = [PSCustomObject]@{ id = $kept[1].id; displayName = $kept[1].displayName.ToUpperInvariant() }
                $script:Fixture.Devices = @($kept[0], $folded, [PSCustomObject]@{ id = 'd-stray'; displayName = 'ZZ-TEST-Stray device' })

                $devices = (Test-EntraEnvironment -Quiet).Checks | Where-Object { $_.Name -eq 'Devices' }

                $devices.Passed | Should-BeFalse
                @($devices.Missing) | Should-BeCollection -Count 0
                @($devices.Unexpected | Sort-Object) | Should-BeCollection @(@($folded.displayName, 'ZZ-TEST-Stray device') | Sort-Object)
            }
        }

        It 'names a membership the data lists and the tenant lacks, and forgives one it never listed' {
            InModuleScope TestEnvironment {
                $groupId = @($script:MembersByGroupId.Keys | Where-Object { $script:MembersByGroupId[$_].Count -gt 1 } | Sort-Object)[0]
                $dropped = $script:MembersByGroupId[$groupId][0]
                $null = $script:MembersByGroupId[$groupId].Remove($dropped)
                $script:MembersByGroupId[$groupId].Add([PSCustomObject]@{ id = 'u-extra'; userPrincipalName = 'ZZ-TEST-extra@lab.example.com'; displayName = 'Extra' })
                $groupName = ($script:Fixture.Groups | Where-Object { $_.id -eq $groupId }).displayName
                $droppedName = if ($dropped.userPrincipalName) { $dropped.userPrincipalName } else { $dropped.displayName }

                $check = (Test-EntraEnvironment -Quiet).Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection @('{0} <- {1}' -f $groupName, $droppedName)
                @($check.Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'names the guest <Key> who is in none of the groups its row names' -ForEach @(
            @{ Key = 'gmember'; Group = 'dept-engineering'; Local = 'zz-test-gmember_example.com#EXT#' }
            @{ Key = 'gconverted'; Group = 'dept-finance'; Local = 'zz-test-gconverted_example.com#EXT#' }
            @{ Key = 'glocal'; Group = 'dept-sales'; Local = 'ZZ-TEST-glocal' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Key = $Key; Group = $Group; Local = $Local } {
                param($Key, $Group, $Local)
                $members = $script:MembersByGroupId["g-$Group"]
                $null = $members.Remove(($members | Where-Object { $_.id -eq "guest-$Key" }))
                $groupName = ($script:Fixture.Groups | Where-Object { $_.id -eq "g-$Group" }).displayName

                $result = Test-EntraEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('Guest memberships')
                @($failed[0].Missing) | Should-BeCollection @("$groupName <- $Local@lab.example.com")
            }
        }

        It 'names the guest of a group that is gone, so that the step which adds guests runs as well' {
            InModuleScope TestEnvironment {
                $group = $script:Fixture.Groups | Where-Object { $_.id -eq 'g-dept-engineering' }
                $null = $script:Fixture.Groups.Remove($group)

                $result = Test-EntraEnvironment -Quiet

                $check = $result.Checks | Where-Object { $_.Name -eq 'Guest memberships' }
                $upn = 'zz-test-gmember_example.com#EXT#@lab.example.com'
                @($check.Missing) | Should-BeCollection @("$($group.displayName) <- $upn")
                $script:EntraRepairStep.Step['Guest memberships'] | Should-Be 'GuestUsers'
            }
        }

        It 'expects no membership of a guest who is not there' {
            InModuleScope TestEnvironment {
                foreach ($guest in @($script:Fixture.Users | Where-Object { $_.id -like 'guest-*' })) {
                    $null = $script:Fixture.Users.Remove($guest)
                    foreach ($members in $script:MembersByGroupId.Values) {
                        foreach ($member in @($members | Where-Object { $_.id -eq $guest.id })) {
                            $null = $members.Remove($member)
                        }
                    }
                }

                $result = Test-EntraEnvironment -Quiet

                @($result.Checks | Where-Object { $_.Passed -eq $false }).Name | Should-BeCollection @('Guests')
                ($result.Checks | Where-Object { $_.Name -eq 'Guest memberships' }).Expected | Should-Be 0
            }
        }

        It 'reads the members of a group that only a guest names' {
            InModuleScope TestEnvironment {
                $script:GuestOnlyRows = @(Get-EntraSeedData -Name EntraGroups | ForEach-Object {
                        if ($_.Key -eq 'dept-sales') { $_.Members = ''; $_.MemberGroups = '' }
                        $_
                    })
                Mock Get-EntraSeedData {
                    $folder = $script:TestEnvironmentProvider['Entra'].DataPath
                    Import-Csv -LiteralPath (Join-Path -Path $folder -ChildPath "$Name.csv") -Encoding UTF8
                }
                Mock Get-EntraSeedData { $script:GuestOnlyRows } -ParameterFilter { $Name -eq 'EntraGroups' }

                $result = Test-EntraEnvironment -Quiet

                ($result.Checks | Where-Object { $_.Name -eq 'Guest memberships' }).Found | Should-Be 3
                $result.Passed | Should-BeTrue
            }
        }

        It 'does not judge a group whose members could not be read, and still names one another group lacks' {
            InModuleScope TestEnvironment {
                $nameOf = { param($id) ($script:Fixture.Groups | Where-Object { $_.id -eq $id }).displayName }
                $script:RefusedGroup = & $nameOf 'g-dept-engineering'
                $script:OtherGroup = & $nameOf 'g-dept-finance'
                Mock Invoke-EntraBatch {
                    foreach ($item in @($Request)) {
                        $isRefused = $item.Reference -eq $script:RefusedGroup
                        $null = $item.Url -match '^/groups/(.+?)/members'
                        [PSCustomObject]@{
                            Reference = $item.Reference; Success = -not $isRefused; Status = 200; Error = 'refused'
                            Body = [PSCustomObject]@{ value = $script:MembersByGroupId[$matches[1]].ToArray() }
                        }
                    }
                }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $result = Test-EntraEnvironment -Quiet @quiet

                # The group has a guest as well, so neither check has the whole answer.
                foreach ($name in 'Group memberships', 'Guest memberships') {
                    ($result.Checks | Where-Object { $_.Name -eq $name }).Kind | Should-Be 'Unread'
                }
                $result.Passed | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 1

                $members = $script:MembersByGroupId['g-dept-finance']
                $user = @($members | Where-Object { $_.id -like 'u-*' })[0]
                $guest = @($members | Where-Object { $_.id -like 'guest-*' })[0]
                $null = $members.Remove($user)
                $null = $members.Remove($guest)

                $result = Test-EntraEnvironment -Quiet @quiet

                $check = $result.Checks | Where-Object { $_.Name -eq 'Group memberships' }
                @($check.Missing) | Should-BeCollection @("$script:OtherGroup <- $($user.userPrincipalName)")
                $check = $result.Checks | Where-Object { $_.Name -eq 'Guest memberships' }
                @($check.Missing) | Should-BeCollection @("$script:OtherGroup <- $($guest.userPrincipalName)")
            }
        }

        It 'counts the members of a group that Entra does not find as missing, and -Wait reads them again' {
            InModuleScope TestEnvironment {
                $group = $script:Fixture.Groups | Where-Object { $_.id -eq 'g-dept-engineering' }
                $script:RefusedGroup = $group.displayName
                $script:Reads = 0
                Mock Start-Sleep { }
                Mock Invoke-EntraBatch {
                    $script:Reads++
                    foreach ($item in @($Request)) {
                        # The copy of the directory that answers the first read does not have the group yet.
                        $isGone = $script:Reads -eq 1 -and $item.Reference -eq $script:RefusedGroup
                        $null = $item.Url -match '^/groups/(.+?)/members'
                        [PSCustomObject]@{
                            Reference = $item.Reference; Success = -not $isGone; Error = 'Resource not found'
                            Status = if ($isGone) { 404 } else { 200 }
                            Body = [PSCustomObject]@{ value = $script:MembersByGroupId[$matches[1]].ToArray() }
                        }
                    }
                }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $result = Test-EntraEnvironment -Quiet @quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('Group memberships', 'Guest memberships')
                $start = "$script:RefusedGroup <- "
                $failed.Missing | Should-All { $_.StartsWith($start, [StringComparison]::Ordinal) }
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '*was not found*counts as missing: Resource not found'

                $script:Reads = 0
                $script:ActiveProvider = 'Entra'
                try {
                    $waited = Test-TestEnvironment -Wait -Quiet @quiet
                } finally {
                    $script:ActiveProvider = $null
                }

                $waited.Passed | Should-BeTrue
                $script:Reads | Should-Be 2
                @($waited.Checks | Where-Object { $_.Kind -eq 'Unread' }) | Should-BeCollection -Count 0
            }
        }

        It 'says why the members of a group could not be read, and does not judge them' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraBatch {
                    foreach ($item in @($Request)) {
                        [PSCustomObject]@{
                            Reference = $item.Reference; Success = $false; Status = 429; Body = $null
                            Error = 'Still failing after 5 pass(es). Last answer: HTTP 429'
                        }
                    }
                }

                $result = Test-EntraEnvironment -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                @($warnings) | Should-BeCollection -Count $script:StaticGroups
                "$($warnings[0])" | Should-BeLikeString 'Could not read the members of *, so they are not judged: *Last answer: HTTP 429'
                $check = $result.Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Kind | Should-Be 'Unread'
                @($check.Missing) | Should-BeCollection -Count 0
                $result.Passed | Should-BeTrue
            }
        }

        It 'does not ask for role eligibilities when the connect read that the tenant has no P2, and counts them as none' {
            InModuleScope TestEnvironment {
                Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; UpnSuffix = 'lab.example.com'; Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $false; EntraP2 = $false } } }
                $result = Test-EntraEnvironment -SkipMembership -Quiet -WarningVariable warnings -WarningAction SilentlyContinue
                Should-NotInvoke Get-EntraSeededObject -ParameterFilter { $Type -eq 'RoleEligibilities' }
                ($result.Checks | Where-Object { $_.Name -eq 'RoleEligibilities' }).Found | Should-Be 0
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        It 'leaves out under -SkipMembership exactly the checks that the repair map names' {
            InModuleScope TestEnvironment {
                $all = @((Test-EntraEnvironment -Quiet).Checks | ForEach-Object { $_.Name })
                $without = @((Test-EntraEnvironment -SkipMembership -Quiet).Checks | ForEach-Object { $_.Name })

                @($all | Where-Object { $without -notcontains $_ }) |
                    Should-BeCollection @($script:EntraRepairStep.MembershipCheck)
            }
        }

        It 'has a check for a type that was refused, which is not one of which there is none' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeededObject { throw 'HTTP 403' } -ParameterFilter { $Type -eq 'NamedLocations' }

                $verifyArgs = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $result = Test-EntraEnvironment -SkipMembership -Quiet @verifyArgs

                $check = @($result.Checks | Where-Object { $_.Name -eq 'NamedLocations' })
                $check | Should-BeCollection -Count 1
                $check[0].Kind | Should-Be 'Unread'
                $check[0].Found | Should-BeNull
                $result.Passed | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-Be 'Could not count the seeded NamedLocations: HTTP 403'
            }
        }

        It 'sends no batch under -SkipMembership and prints nothing under -Quiet' {
            InModuleScope TestEnvironment {
                $result = Test-EntraEnvironment -SkipMembership -Quiet
                @($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }) | Should-BeCollection -Count 0
                Should-NotInvoke Invoke-EntraBatch
                Should-NotInvoke Write-TestMessage
            }
        }
    }
}
