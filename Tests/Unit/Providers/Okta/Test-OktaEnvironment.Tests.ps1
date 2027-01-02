#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Verification is only worth having if it agrees with the seed about what a seeded object is
    called, and disagrees with the directory when a name came back wrong. So the org here is built
    from the module's own seed files by the rules New-OktaUser, New-OktaGroup and New-OktaApp
    apply - login from LoginPrefix and the email domain, names and labels behind the prefix - and
    the verifier must pass against it. Then one user is removed, one name is swapped for its
    decomposed twin that -eq calls equal, one group is added that the data never names, and one
    membership is dropped, and every one of those must be named in the result.

    Everything is mocked. The org is never reached.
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
    $script:DataPath = Join-Path -Path $moduleRoot -ChildPath 'Providers\Okta\Data'
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Apps', 'ExpectedPairs', 'Groups', 'LiveObject', 'MembersByGroupId', 'RefusedPath', 'UserRows',
            'Users'
        )
    }
}

Describe 'Test-OktaEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ DataPath = $script:DataPath } {
            param($DataPath)
            Mock Write-TestMessage { }
            Mock Get-OktaConnection {
                @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB'; EmailDomain = 'oktalab.example.com'; SeedMarker = '[ZZ-TEST-seed]'; SeedTag = 'ZZ-TEST-seed' }
            }

            $userRows = @(Import-Csv -Path (Join-Path -Path $DataPath -ChildPath 'OktaUsers.csv') -Encoding UTF8)
            $groupRows = @(Import-Csv -Path (Join-Path -Path $DataPath -ChildPath 'OktaGroups.csv') -Encoding UTF8)
            $appRows = @(Import-Csv -Path (Join-Path -Path $DataPath -ChildPath 'OktaApps.csv') -Encoding UTF8)

            # The org as the seed builds it.
            $nameOf = @{}
            foreach ($row in $userRows) { $nameOf[$row.LoginPrefix] = $row.DisplayName }
            $script:Users = [System.Collections.Generic.List[object]]@($userRows | ForEach-Object {
                    $userProfile = [PSCustomObject]@{
                        login = '{0}@oktalab.example.com' -f $_.LoginPrefix
                        displayName = $_.DisplayName
                        managerId = $null
                        manager = $null
                    }
                    if ($_.ManagerLoginPrefix) {
                        $userProfile.managerId = '{0}@oktalab.example.com' -f $_.ManagerLoginPrefix
                        $userProfile.manager = $nameOf[$_.ManagerLoginPrefix]
                    }
                    [PSCustomObject]@{ id = "u-$($_.LoginPrefix)"; profile = $userProfile }
                })
            $script:Groups = [System.Collections.Generic.List[object]]@($groupRows | ForEach-Object {
                    [PSCustomObject]@{ id = "g-$($_.Name)"; profile = [PSCustomObject]@{ name = 'OKTALAB-{0}' -f $_.DisplayName; description = 'x [ZZ-TEST-seed]' } }
                })
            $script:Apps = @($appRows | ForEach-Object { [PSCustomObject]@{ id = "a-$($_.Name)"; label = 'OKTALAB-{0}' -f $_.Label } })
            $script:MembersByGroupId = @{}
            foreach ($row in $groupRows) {
                $script:MembersByGroupId["g-$($row.Name)"] = [System.Collections.Generic.List[object]]@($row.Members -split ';' | Where-Object { $_ } | ForEach-Object {
                        [PSCustomObject]@{ id = "u-$_"; profile = [PSCustomObject]@{ login = '{0}@oktalab.example.com' -f $_ } }
                    })
            }
            $script:ExpectedPairs = @($groupRows | ForEach-Object { @($_.Members -split ';' | Where-Object { $_ }) }).Count
            $script:UserRows = $userRows

            Mock Get-OktaSeededUser { $script:Users.ToArray() }
            Mock Get-OktaSeededGroup { $script:Groups.ToArray() }
            Mock Get-OktaSeededApp { $script:Apps }

            # The types proved by what they hold, keyed by the address that lists them.
            $read = { param($file) Import-Csv -LiteralPath (Join-Path -Path $DataPath -ChildPath $file) -Encoding UTF8 }
            $script:LiveObject = @{
                '/api/v1/meta/types/user' = @(
                    [PSCustomObject]@{ id = 't0'; name = 'user'; default = $true }
                    & $read 'OktaUserTypes.csv' | ForEach-Object {
                        [PSCustomObject]@{ name = "oktalab$($_.Name)"; description = "$($_.Description) [ZZ-TEST-seed]" }
                    }
                )
                '/api/v1/groups/rules' = @(& $read 'OktaGroupRules.csv' | ForEach-Object {
                        [PSCustomObject]@{ name = "OKTALAB-Rule-$($_.Name)"
                            actions = @{ assignUserToGroups = @{ groupIds = @("g-$($_.TargetGroup)") } }
                        }
                    })
                '/api/v1/zones' = @(& $read 'OktaNetworkZones.csv' | ForEach-Object {
                        [PSCustomObject]@{ name = "OKTALAB-$($_.Name)"; usage = $_.Usage
                            gateways = @($_.Gateways -split ';' | ForEach-Object { @{ value = $_ } })
                        }
                    })
                '/api/v1/policies' = @(& $read 'OktaPolicies.csv' | ForEach-Object {
                        [PSCustomObject]@{ name = "OKTALAB-$($_.Name)"; type = $_.Type; description = 'x [ZZ-TEST-seed]' }
                    })
                '/api/v1/trustedOrigins' = @(& $read 'OktaTrustedOrigins.csv' | ForEach-Object {
                        [PSCustomObject]@{ name = "OKTALAB-$($_.Name)"; origin = $_.Origin }
                    })
                '/api/v1/eventHooks' = @(& $read 'OktaEventHooks.csv' | ForEach-Object {
                        [PSCustomObject]@{ name = "OKTALAB-$($_.Name)"; channel = @{ config = @{ uri = $_.Uri } } }
                    })
            }
            $linkRow = @(& $read 'OktaLinkedObjects.csv')[0]
            $definition = @{}
            foreach ($half in 'Primary', 'Associated') {
                $name = $linkRow."${half}Name"
                $definition[$half.ToLowerInvariant()] = [PSCustomObject]@{
                    name = 'oktalab' + $name.Substring(0, 1).ToUpperInvariant() + $name.Substring(1)
                    description = "$($linkRow."${half}Description") [ZZ-TEST-seed]"
                }
            }
            $script:LiveObject['/api/v1/meta/schemas/user/linkedObjects'] = @([PSCustomObject]$definition)
            foreach ($link in $linkRow.Links -split ';') {
                $primary, $associated = $link -split '>'
                $address = "https://trial-1.okta.com/api/v1/users/u-$primary"
                $script:LiveObject["/api/v1/users/u-$associated/linkedObjects/oktalabLabMentor"] = @(
                    [PSCustomObject]@{ _links = [PSCustomObject]@{ self = [PSCustomObject]@{ href = $address } } }
                )
            }

            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET' -and $script:LiveObject.ContainsKey($Path)) {
                    return @($script:LiveObject[$Path] | Where-Object { $Path -notlike '*/policies' -or $_.type -eq $Query.type })
                }
                if ($Method -eq 'GET' -and $Path -match '^/api/v1/groups/(.+)/users$') { return $script:MembersByGroupId[$matches[1]].ToArray() }
                throw "Unexpected request $Method $Path"
            }
        }
    }

    Context 'Core Functionality' {

        It 'passes against an org that holds exactly what the data describes, finding objects the way teardown does' {
            InModuleScope TestEnvironment {
                $result = Test-OktaEnvironment -Quiet

                $result.Provider | Should-Be 'Okta'
                $result.Target | Should-Be 'https://trial-1.okta.com'
                $result.Passed | Should-BeTrue
                $result.Failed | Should-Be 0
                @($result.Checks | Where-Object { $_.Passed -eq $false }) | Should-BeCollection -Count 0

                $users = $result.Checks | Where-Object { $_.Name -eq 'Users' }
                $users.Expected | Should-Be $script:UserRows.Count
                $users.Found | Should-Be $script:UserRows.Count
                ($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }).Expected | Should-Be $script:ExpectedPairs
                $managed = @($script:UserRows | Where-Object { $_.ManagerLoginPrefix })
                ($result.Checks | Where-Object { $_.Name -eq 'User managers' }).Expected | Should-Be $managed.Count

                Should-Invoke Get-OktaSeededUser -Times 1 -Exactly -ParameterFilter { $Prefix -eq 'OKTALAB' -and $EmailDomain -eq 'oktalab.example.com' }
                Should-Invoke Get-OktaSeededGroup -Times 1 -Exactly -ParameterFilter { $SeedMarker -eq '[ZZ-TEST-seed]' }
            }
        }

        It 'names a missing user, a name that came back decomposed, and a group the data never describes' {
            InModuleScope TestEnvironment {
                $gone = $script:Users | Where-Object { $_.profile.login -eq 'awhitfield@oktalab.example.com' }
                $null = $script:Users.Remove($gone)

                # The same name to -eq, and to the eye; a different string on the wire.
                $jose = $script:Users | Where-Object { $_.profile.login -eq 'jnino@oktalab.example.com' }
                $decomposed = 'Jose' + [string][char]0x0301 + ' Nin' + [string][char]0x0303 + 'o'
                ($decomposed -eq $jose.profile.displayName) | Should-BeTrue
                $jose.profile.displayName = $decomposed

                $script:Groups.Add([PSCustomObject]@{ id = 'g-stray'; profile = [PSCustomObject]@{ name = 'OKTALAB-Stray'; description = 'x [ZZ-TEST-seed]' } })

                $result = Test-OktaEnvironment -Quiet
                $result.Passed | Should-BeFalse
                # The missing user is the mentor of another, so the link between the two is gone as well.
                $result.Failed | Should-Be 4

                $links = $result.Checks | Where-Object { $_.Name -eq 'Linked users' }
                @($links.Missing) | Should-BeCollection @(
                    'oktalabLabMentor: awhitfield@oktalab.example.com -> praghunathan@oktalab.example.com')
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Path -like '/api/v1/users/u-praghunathan/linkedObjects/*'
                }

                $users = $result.Checks | Where-Object { $_.Name -eq 'Users' }
                @($users.Missing) | Should-BeCollection @('awhitfield@oktalab.example.com')
                @($users.Unexpected) | Should-BeCollection -Count 0

                $names = $result.Checks | Where-Object { $_.Name -eq 'User display names' }
                $names.Passed | Should-BeFalse
                @($names.Missing).Count | Should-Be 1
                $names.Missing[0] | Should-MatchString '^jnino:'

                $groups = $result.Checks | Where-Object { $_.Name -eq 'Groups' }
                @($groups.Unexpected) | Should-BeCollection @('OKTALAB-Stray')
            }
        }

        It 'compares <Attribute> <Rule>' -ForEach @(
            @{ Attribute = 'managerId'; Rule = 'without regard to case'; Change = 'Upper'; Passed = $true }
            @{ Attribute = 'manager'; Rule = 'with its case'; Change = 'Upper'; Passed = $false }
            @{ Attribute = 'manager'; Rule = 'by codepoint'; Change = 'Decompose'; Passed = $false }
        ) {
            $parameters = @{ Attribute = $Attribute; Change = $Change; Passed = $Passed }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Attribute, $Change, $Passed)
                # The manager whose name has accents.
                $user = @($script:Users | Where-Object { $_.profile.managerId -like 'jnino@*' })[0]
                $value = $user.profile.$Attribute
                $user.profile.$Attribute = if ($Change -eq 'Upper') {
                    $value.ToUpperInvariant()
                } else {
                    $value.Normalize([System.Text.NormalizationForm]::FormD)
                }

                $result = Test-OktaEnvironment -Quiet

                ($result.Checks | Where-Object { $_.Name -eq 'User managers' }).Passed | Should-Be $Passed
            }
        }

        It 'reads a user without a manager under strict mode' {
            InModuleScope TestEnvironment {
                Set-StrictMode -Version Latest
                $user = @($script:Users | Where-Object { -not $_.profile.managerId })[0]
                foreach ($name in 'managerId', 'manager') { $user.profile.PSObject.Properties.Remove($name) }

                $result = Test-OktaEnvironment -SkipMembership -Quiet

                $result.Passed | Should-BeTrue
            }
        }

        It 'names each user who has no manager, or another than the data names by login or by name' {
            InModuleScope TestEnvironment {
                $managed = @($script:Users | Where-Object { $_.profile.managerId })
                $none, $otherLogin, $otherName = $managed[0, 1, 2].profile
                $expected = @(foreach ($item in $none, $otherLogin, $otherName) {
                        '{0} <- {1} ({2})' -f $item.login, $item.managerId, $item.manager
                    })
                $none.managerId = $null
                $none.manager = $null
                $otherLogin.managerId = 'somebody-else@oktalab.example.com'
                $otherName.manager = 'Somebody Else'

                $result = Test-OktaEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('User managers')
                @($failed[0].Missing) | Should-BeCollection $expected -IgnoreOrder
                @($failed[0].Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'names a membership the data lists and the org lacks, and forgives one a rule added' {
            InModuleScope TestEnvironment {
                $groupId = @($script:MembersByGroupId.Keys | Where-Object { $script:MembersByGroupId[$_].Count -gt 0 } | Sort-Object)[0]
                $dropped = $script:MembersByGroupId[$groupId][0]
                $null = $script:MembersByGroupId[$groupId].Remove($dropped)
                $script:MembersByGroupId[$groupId].Add([PSCustomObject]@{ id = 'u-rule'; profile = [PSCustomObject]@{ login = 'rule-added@oktalab.example.com' } })
                $groupName = ($script:Groups | Where-Object { $_.id -eq $groupId }).profile.name

                $check = (Test-OktaEnvironment -Quiet).Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection @('{0} <- {1}' -f $groupName, $dropped.profile.login)
                @($check.Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'counts the members of a group that Okta does not find as missing' {
            InModuleScope TestEnvironment {
                $gone = @($script:MembersByGroupId.Keys |
                        Where-Object { $script:MembersByGroupId[$_].Count -gt 0 } | Sort-Object)[0]
                $groupName = ($script:Groups | Where-Object { $_.id -eq $gone }).profile.name
                $script:RefusedPath = "/api/v1/groups/$gone/users"
                Mock Invoke-OktaRequest -ParameterFilter { $Path -eq $script:RefusedPath } {
                    throw "Okta GET $Path failed with HTTP 404: Not found"
                }

                $result = Test-OktaEnvironment -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                $check = $result.Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection -Count $script:MembersByGroupId[$gone].Count
                @($check.Missing) | Should-All { $_.StartsWith("$groupName <- ", [StringComparison]::Ordinal) }
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '*was not found*counts as missing: *HTTP 404*'
            }
        }

        It 'does not judge a group whose members could not be read, and still names one another group lacks' {
            InModuleScope TestEnvironment {
                $refused, $other = @($script:MembersByGroupId.Keys |
                        Where-Object { $script:MembersByGroupId[$_].Count -gt 0 } | Sort-Object)[0, 1]
                $script:RefusedPath = "/api/v1/groups/$refused/users"
                Mock Invoke-OktaRequest -ParameterFilter { $Path -eq $script:RefusedPath } { throw 'HTTP 403: no' }
                $nameOf = { param($id) ($script:Groups | Where-Object { $_.id -eq $id }).profile.name }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $result = Test-OktaEnvironment -Quiet @quiet

                ($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }).Kind | Should-Be 'Unread'
                $result.Passed | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-Be ("Could not read the members of '$(& $nameOf $refused)', " +
                    'so they are not judged: HTTP 403: no')

                $dropped = $script:MembersByGroupId[$other][0].profile.login
                $script:MembersByGroupId[$other].RemoveAt(0)

                $result = Test-OktaEnvironment -Quiet @quiet

                $check = $result.Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection @("$(& $nameOf $other) <- $dropped")
            }
        }

        It 'finds the linked object definition and the three links of the data' {
            InModuleScope TestEnvironment {
                $result = Test-OktaEnvironment -Quiet

                $definition = $result.Checks | Where-Object { $_.Name -eq 'Linked objects' }
                $definition.Expected | Should-Be 1
                $definition.Found | Should-Be 1
                $links = $result.Checks | Where-Object { $_.Name -eq 'Linked users' }
                $links.Passed | Should-BeTrue
                $links.Expected | Should-Be 3
            }
        }

        It 'asks for no link and calls each one missing when the definition <State>' -ForEach @(
            @{ State = 'is gone' }
            @{ State = 'has lost its marker'; Warned = 1 }
            @{ State = 'has another associated name'; Unexpected = @('oktalabLabMentor / oktalabLabOther') }
        ) {
            $case = @{ State = $State; Warned = [int]$Warned; Unexpected = @($Unexpected | Where-Object { $_ }) }
            InModuleScope TestEnvironment -Parameters $case {
                param($State, $Warned, $Unexpected)
                $listing = '/api/v1/meta/schemas/user/linkedObjects'
                switch ($State) {
                    'is gone' { $script:LiveObject[$listing] = @() }
                    'has lost its marker' {
                        $script:LiveObject[$listing][0].primary.description = 'Edited by somebody'
                    }
                    # New-OktaLinkedObject refuses this one as somebody else's, and makes no links.
                    'has another associated name' {
                        $script:LiveObject[$listing][0].associated.name = 'oktalabLabOther'
                    }
                }

                $output = @(Test-OktaEnvironment -Quiet 3>&1)
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('Linked objects', 'Linked users')
                @($failed[0].Missing) | Should-BeCollection @('oktalabLabMentor / oktalabLabMentee')
                @($failed[0].Unexpected) | Should-BeCollection $Unexpected
                @($failed[1].Missing) | Should-BeCollection -Count 3
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Path -like '/api/v1/users/*' }
                $warnings | Should-BeCollection -Count $Warned
            }
        }

        It 'names the link of a user who <State>' -ForEach @(
            @{ State = 'has none' }
            @{ State = 'is linked to somebody else' }
            @{ State = 'is not there' }
            @{ State = 'was linked to one who is not there, whom Okta refuses to read' }
            @{ State = 'Okta answers is not there' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ State = $State } {
                param($State)
                $script:RefusedPath = '/api/v1/users/u-zmueller/linkedObjects/oktalabLabMentor'
                $expectedWarning = 0
                $expectedLink = 'jnino@oktalab.example.com -> zmueller@oktalab.example.com'
                switch ($State) {
                    'has none' { $script:LiveObject[$script:RefusedPath] = @() }
                    'is linked to somebody else' {
                        $script:LiveObject[$script:RefusedPath][0]._links.self.href = 'https://x/api/v1/users/u-other'
                    }
                    'is not there' {
                        $null = $script:Users.Remove(($script:Users | Where-Object { $_.id -eq 'u-zmueller' }))
                    }
                    'was linked to one who is not there, whom Okta refuses to read' {
                        # Known to be missing without the answer, so a refused one cannot leave it open.
                        $null = $script:Users.Remove(($script:Users | Where-Object { $_.id -eq 'u-awhitfield' }))
                        $script:RefusedPath = '/api/v1/users/u-praghunathan/linkedObjects/oktalabLabMentor'
                        $expectedLink = 'awhitfield@oktalab.example.com -> praghunathan@oktalab.example.com'
                        Mock Invoke-OktaRequest -ParameterFilter { $Path -eq $script:RefusedPath } { throw 'HTTP 403: no' }
                    }
                    'Okta answers is not there' {
                        $expectedWarning = 1
                        Mock Invoke-OktaRequest -ParameterFilter { $Path -eq $script:RefusedPath } {
                            throw "Okta GET $Path failed with HTTP 404: Not found"
                        }
                    }
                }

                $result = Test-OktaEnvironment -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                $check = $result.Checks | Where-Object { $_.Name -eq 'Linked users' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection @("oktalabLabMentor: $expectedLink")
                @($warnings) | Should-BeCollection -Count $expectedWarning
            }
        }

        It 'does not judge a link that <State>' -ForEach @(
            @{ State = 'could not be read'; Reason = 'HTTP 403: no' }
            @{ State = 'has an answer without an address'; Reason = 'the answer of Okta does not name*' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ State = $State; Reason = $Reason } {
                param($State, $Reason)
                $script:RefusedPath = '/api/v1/users/u-zmueller/linkedObjects/oktalabLabMentor'
                if ($State -eq 'could not be read') {
                    Mock Invoke-OktaRequest -ParameterFilter { $Path -eq $script:RefusedPath } { throw 'HTTP 403: no' }
                } else {
                    $script:LiveObject[$script:RefusedPath] = @([PSCustomObject]@{ id = 'u-jnino' })
                }

                $result = Test-OktaEnvironment -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                ($result.Checks | Where-Object { $_.Name -eq 'Linked users' }).Kind | Should-Be 'Unread'
                $result.Passed | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString ("Could not read the links of " +
                    "'zmueller@oktalab.example.com', so they are not judged: $Reason")
            }
        }

        It 'counts <Check> as missing when the object of that name is not proved to be the seed''s' -ForEach @(
            @{ Check = 'User types'; Listing = '/api/v1/meta/types/user'; Name = 'oktalabContractor' }
            @{ Check = 'Group rules'; Listing = '/api/v1/groups/rules'; Name = 'OKTALAB-Rule-Contractors' }
            @{ Check = 'Network zones'; Listing = '/api/v1/zones'; Name = 'OKTALAB-Suspect-Range' }
            @{ Check = 'Policies'; Listing = '/api/v1/policies'; Name = 'OKTALAB-Admin-Session' }
            @{ Check = 'Trusted origins'; Listing = '/api/v1/trustedOrigins'; Name = 'OKTALAB-Lab-Portal' }
            @{ Check = 'Event hooks'; Listing = '/api/v1/eventHooks'; Name = 'OKTALAB-Group-Watcher' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Check = $Check; Listing = $Listing; Name = $Name } {
                param($Check, $Listing, $Name)
                $script:LiveObject[$Listing] = @($script:LiveObject[$Listing] | ForEach-Object {
                        if ($_.name -eq $Name) { [PSCustomObject]@{ name = $Name; type = 'OKTA_SIGN_ON' } } else { $_ }
                    })

                $output = @(Test-OktaEnvironment -SkipMembership -Quiet 3>&1)
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed | Should-BeCollection -Count 1
                $failed[0].Name | Should-Be $Check
                @($failed[0].Missing) | Should-BeCollection @($Name)
                @($warnings | Where-Object { $_.Message -like "*'$Name'*left alone*" }) | Should-BeCollection -Count 1
            }
        }

        It 'asks for a warning about a group and an app that it cannot prove' {
            # Both listings leave such an object out, so without the warning nothing says that it is there.
            InModuleScope TestEnvironment {
                $null = Test-OktaEnvironment -SkipMembership -Quiet

                Should-Invoke Get-OktaSeededGroup -Times 1 -Exactly -ParameterFilter { $WarnUnproven }
                Should-Invoke Get-OktaSeededApp -Times 1 -Exactly -ParameterFilter { $WarnUnproven }
            }
        }

        It 'reads no memberships under -SkipMembership and prints nothing under -Quiet' {
            InModuleScope TestEnvironment {
                $result = Test-OktaEnvironment -SkipMembership -Quiet
                @($result.Checks | Where-Object { $_.Name -in 'Group memberships', 'Linked users' }) |
                    Should-BeCollection -Count 0
                @($result.Checks | Where-Object { $_.Name -eq 'Linked objects' }) | Should-BeCollection -Count 1
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Path -like '/api/v1/groups/*/users' -or $Path -like '/api/v1/users/*'
                }
                Should-NotInvoke Write-TestMessage

                $null = Test-OktaEnvironment -SkipMembership
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Type -eq 'Header' }
            }
        }
    }
}
