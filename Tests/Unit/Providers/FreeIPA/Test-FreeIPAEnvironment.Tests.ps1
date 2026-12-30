#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Verification is only worth having if it agrees with the seed about what a seeded object is
    called, and disagrees with the realm when a name came back wrong. So the realm here is built
    from the module's own seed files by the rules the seed applies - a user's uid is its row's
    username with no prefix, every invented name goes through Resolve-FreeIPASeedName, users split
    by lifecycle into active, staged and preserved, every attribute a list - and the verifier must
    pass against it. The first live run caught exactly this: a verifier that prefixed the uids
    reported every one of 355 users missing and 355 unexpected against a realm seeded correctly.
    Then one user is removed, one display name is swapped for its decomposed twin that -eq calls
    equal, one group is added that the data never names, and one membership is dropped, and every
    one of those must be named in the result.

    Everything is mocked. The realm is never reached.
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
    $script:DataPath = Join-Path -Path $moduleRoot -ChildPath 'Providers\FreeIPA\Data'
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ActiveRows', 'Fixture', 'NestedCount', 'StagedRows'
        )
    }
}

Describe 'Test-FreeIPAEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ DataPath = $script:DataPath } {
            param($DataPath)
            Mock Write-TestMessage { }
            Mock Get-FreeIPAConnection {
                @{
                    BaseUrl = 'https://ipa.example.com'
                    Prefix = 'ZZ-TEST-'
                    AuthType = 'ServiceAccount'
                    Domain = 'ipa.example.com'
                }
            }
            Mock Get-FreeIPASeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; NamePrefix = 'zz-test-'; Tag = 'ZZ-TEST-seed'; Marker = '[ZZ-TEST-seed]'; Attribute = 'userclass' }
            }
            # Resolve-FreeIPASeedName is the real one. It only builds a string, and the realm below spells
            # out what it has to give.
            $userRows = @(Import-Csv -Path (Join-Path -Path $DataPath -ChildPath 'FreeIPAUsers.csv') -Encoding UTF8)
            $groupRows = @(Import-Csv -Path (Join-Path -Path $DataPath -ChildPath 'FreeIPAGroups.csv') -Encoding UTF8)
            $hostRows = @(Import-Csv -Path (Join-Path -Path $DataPath -ChildPath 'FreeIPAHosts.csv') -Encoding UTF8)
            $hostgroupPath = Join-Path -Path $DataPath -ChildPath 'FreeIPAHostgroups.csv'
            $hostgroupRows = @(Import-Csv -LiteralPath $hostgroupPath -Encoding UTF8)
            # A group without a parent or a manager does not have the attribute at all, as in the realm.
            $group = {
                param($row, $attribute)
                $entry = [ordered]@{
                    cn = @('zz-test-{0}' -f $row.Name.ToLowerInvariant())
                    description = @('x [ZZ-TEST-seed]')
                }
                $parents = @($row.Parent -split ';' | Where-Object { $_ } |
                        ForEach-Object { 'zz-test-{0}' -f $_.ToLowerInvariant() })
                if ($parents.Count -gt 0) { $entry[$attribute] = $parents }
                if ($row.ManagerUsers) { $entry['membermanager_user'] = @($row.ManagerUsers -split ';') }
                if ($row.ManagerGroups) {
                    $entry['membermanager_group'] = @($row.ManagerGroups -split ';' |
                            ForEach-Object { 'zz-test-{0}' -f $_.ToLowerInvariant() })
                }
                [PSCustomObject]$entry
            }
            $user = {
                param($row)
                [PSCustomObject]@{
                    uid = @($row.Username)
                    displayname = @($row.DisplayName)
                    manager = @($row.Manager | Where-Object { $_ })
                    userclass = @('ZZ-TEST-seed', $row.Class)
                    memberof_group = @($row.Groups -split ';' | Where-Object { $_ } | ForEach-Object { 'zz-test-{0}' -f $_.ToLowerInvariant() })
                }
            }

            $script:Fixture = @{
                Users = [System.Collections.Generic.List[object]]@($userRows | Where-Object { $_.Lifecycle -notin 'Staged', 'Preserved' } | ForEach-Object { & $user $_ })
                StagedUsers = @($userRows | Where-Object { $_.Lifecycle -eq 'Staged' } | ForEach-Object { & $user $_ })
                PreservedUsers = @($userRows | Where-Object { $_.Lifecycle -eq 'Preserved' } | ForEach-Object { & $user $_ })
                Groups = [System.Collections.Generic.List[object]]@($groupRows | ForEach-Object {
                        & $group $_ 'memberof_group'
                    })
                Hostgroups = [System.Collections.Generic.List[object]]@($hostgroupRows | ForEach-Object {
                        & $group $_ 'memberof_hostgroup'
                    })
                # The realm answers the managers of a host by name, and every host is one of its own.
                Hosts = @($hostRows | ForEach-Object {
                        [PSCustomObject]@{
                            fqdn = @('zz-test-{0}.zz-test-lab.ipa.example.com' -f $_.Name.ToLowerInvariant())
                            managedby_host = @($_.Name, $_.ManagedBy | Where-Object { $_ } | ForEach-Object {
                                    'zz-test-{0}.zz-test-lab.ipa.example.com' -f $_.ToLowerInvariant()
                                })
                            memberof_hostgroup = @($_.Hostgroups -split ';' | Where-Object { $_ } | ForEach-Object { 'zz-test-{0}' -f $_.ToLowerInvariant() })
                        }
                    })
                HbacRules = @([PSCustomObject]@{ cn = @('zz-test-finance-payroll') })
            }
            $script:ActiveRows = @($userRows | Where-Object { $_.Lifecycle -notin 'Staged', 'Preserved' })
            $script:StagedRows = @($userRows | Where-Object { $_.Lifecycle -eq 'Staged' })
            $script:NestedCount = @{}
            foreach ($name in 'Group', 'Hostgroup') {
                $rows = if ($name -eq 'Group') { $groupRows } else { $hostgroupRows }
                $script:NestedCount[$name] = @($rows | ForEach-Object { $_.Parent -split ';' } |
                        Where-Object { $_ }).Count
            }

            Mock Get-FreeIPASeededObject {
                if ($script:Fixture.ContainsKey($Type)) { return @($script:Fixture[$Type]) }
                @()
            }
            Mock Invoke-FreeIPARequest { throw "Unexpected request $Method" }
        }
    }

    Context 'Core Functionality' {

        It 'passes against a realm that holds exactly what the data describes, by lifecycle, and counts the rest' {
            InModuleScope TestEnvironment {
                $result = Test-FreeIPAEnvironment -Quiet

                $result.Provider | Should-Be 'FreeIPA'
                $result.Target | Should-Be 'https://ipa.example.com'
                $result.Passed | Should-BeTrue
                @($result.Checks | Where-Object { $_.Passed -eq $false }) | Should-BeCollection -Count 0

                ($result.Checks | Where-Object { $_.Name -eq 'Users' }).Expected | Should-Be $script:ActiveRows.Count
                ($result.Checks | Where-Object { $_.Name -eq 'Staged users' }).Expected | Should-Be $script:StagedRows.Count
                ($result.Checks | Where-Object { $_.Name -eq 'Hostgroup memberships' }).Passed | Should-BeTrue
                $managed = @($script:ActiveRows + $script:StagedRows | Where-Object { $_.Manager })
                ($result.Checks | Where-Object { $_.Name -eq 'User managers' }).Expected | Should-Be $managed.Count

                $rules = $result.Checks | Where-Object { $_.Name -eq 'HbacRules' }
                $rules.Found | Should-Be 1
                $rules.Passed | Should-BeNull

                # The detail read is what carries display names and memberships.
                Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Users' -and $Detail }
                Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Hosts' -and $Detail }
                foreach ($name in 'Group', 'Hostgroup') {
                    $nesting = $result.Checks | Where-Object { $_.Name -eq "$name nesting" }
                    $nesting.Expected | Should-Be $script:NestedCount[$name]
                    $nesting.Expected | Should-BeGreaterThan 0
                }

                $managed = @{
                    'Group manager users' = 2; 'Group manager groups' = 1; 'Hostgroup managers' = 2
                    'Host managers' = 1
                }
                foreach ($name in $managed.Keys) {
                    ($result.Checks | Where-Object { $_.Name -eq $name }).Expected | Should-Be $managed[$name]
                }
                # That every host manages itself is not counted.
                ($result.Checks | Where-Object { $_.Name -eq 'Host managers' }).Found | Should-Be 1

                # And managers, which a plain listing of the staged users leaves out.
                Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter {
                    $Type -eq 'StagedUsers' -and $Detail
                }
                # And the parents of a group and of a host group.
                Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter {
                    $Type -eq 'Groups' -and $Detail
                }
                Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter {
                    $Type -eq 'Hostgroups' -and $Detail
                }
            }
        }

        It 'names a host group that is gone, with its hosts and its nesting, and one the data never describes' {
            InModuleScope TestEnvironment {
                $gone = $script:Fixture.Hostgroups | Where-Object { $_.cn[0] -eq 'zz-test-web-servers' }
                $null = $script:Fixture.Hostgroups.Remove($gone)
                $lostHosts = @(foreach ($entry in $script:Fixture.Hosts) {
                        if (@($entry.memberof_hostgroup) -notcontains 'zz-test-web-servers') { continue }
                        $entry.memberof_hostgroup = @($entry.memberof_hostgroup |
                                Where-Object { $_ -ne 'zz-test-web-servers' })
                        'zz-test-web-servers <- {0}' -f $entry.fqdn[0]
                    })
                $lostHosts.Count | Should-BeGreaterThan 0
                $script:Fixture.Hostgroups.Add([PSCustomObject]@{ cn = @('zz-test-stray') })

                $result = Test-FreeIPAEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @(
                    'Hostgroups', 'Hostgroup memberships', 'Hostgroup nesting', 'Hostgroup managers')
                @($failed[0].Missing) | Should-BeCollection @('zz-test-web-servers')
                @($failed[0].Unexpected) | Should-BeCollection @('zz-test-stray')
                @($failed[1].Missing) | Should-BeCollection $lostHosts -IgnoreOrder
                @($failed[2].Missing) | Should-BeCollection @('zz-test-all-servers <- zz-test-web-servers')
                @($failed[3].Missing) | Should-BeCollection @('zz-test-web-servers <- awhitfield')
            }
        }

        It 'names a <Name> that lost one of its parents, and forgives another parent' -ForEach @(
            @{ Name = 'Group'; Key = 'Groups'; Attribute = 'memberof_group'; Child = 'testprintoperators'
                Lost = 'testserveroperators'
            }
            @{ Name = 'Hostgroup'; Key = 'Hostgroups'; Attribute = 'memberof_hostgroup'; Child = 'db-servers'
                Lost = 'all-servers'
            }
        ) {
            $parameters = @{ Name = $Name; Key = $Key; Attribute = $Attribute; Child = $Child; Lost = $Lost }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Name, $Key, $Attribute, $Child, $Lost)
                $entry = $script:Fixture[$Key] | Where-Object { $_.cn[0] -eq "zz-test-$Child" }
                $kept = @($entry.$Attribute | Where-Object { $_ -ne "zz-test-$Lost" })
                $entry.$Attribute = $kept + 'somebody-elses'

                $result = Test-FreeIPAEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @("$Name nesting")
                @($failed[0].Missing) | Should-BeCollection @("zz-test-$Lost <- zz-test-$Child")
                @($failed[0].Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'names a host that <Case>, and forgives another manager' -ForEach @(
            @{ Case = 'another host no longer manages'; Attribute = $true }
            @{ Case = 'the realm answers without managers'; Attribute = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Attribute = $Attribute } {
                param($Attribute)
                Set-StrictMode -Version Latest
                $domain = 'zz-test-lab.ipa.example.com'
                $entry = $script:Fixture.Hosts | Where-Object { $_.fqdn[0] -eq "zz-test-db01.$domain" }
                @($entry.managedby_host) | Should-BeCollection @("zz-test-db01.$domain", "zz-test-web01.$domain")
                $entry.managedby_host = @("zz-test-db01.$domain", 'somebody-elses.example.com')
                if (-not $Attribute) { $entry.PSObject.Properties.Remove('managedby_host') }

                $result = Test-FreeIPAEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('Host managers')
                @($failed[0].Missing) | Should-BeCollection @("zz-test-db01.$domain <- zz-test-web01.$domain")
                @($failed[0].Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'names <Group> when <Lost> no longer manages it, and forgives another manager' -ForEach @(
            @{ Check = 'Group manager users'; Key = 'Groups'; Group = 'zz-test-dept-engineering'
                Attribute = 'membermanager_user'; Lost = 'awhitfield'
            }
            @{ Check = 'Group manager groups'; Key = 'Groups'; Group = 'zz-test-contractors'
                Attribute = 'membermanager_group'; Lost = 'zz-test-lab-admins'
            }
            @{ Check = 'Hostgroup managers'; Key = 'Hostgroups'; Group = 'zz-test-web-servers'
                Attribute = 'membermanager_user'; Lost = 'awhitfield'
            }
            @{ Check = 'Hostgroup managers'; Key = 'Hostgroups'; Group = 'zz-test-bastions'
                Attribute = 'membermanager_group'; Lost = 'zz-test-lab-admins'
            }
        ) {
            $parameters = @{ Check = $Check; Key = $Key; Group = $Group; Attribute = $Attribute; Lost = $Lost }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Check, $Key, $Group, $Attribute, $Lost)
                Set-StrictMode -Version Latest
                $entry = $script:Fixture[$Key] | Where-Object { $_.cn[0] -eq $Group }
                @($entry.$Attribute) | Should-BeCollection @($Lost)
                $entry.$Attribute = @('somebody-else')

                $result = Test-FreeIPAEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @($Check)
                @($failed[0].Missing) | Should-BeCollection @("$Group <- $Lost")
                @($failed[0].Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'names a missing user, a name that came back decomposed, and a group the data never describes' {
            InModuleScope TestEnvironment {
                $gone = $script:Fixture.Users | Where-Object { $_.uid[0] -eq 'awhitfield' }
                $null = $script:Fixture.Users.Remove($gone)

                $jose = $script:Fixture.Users | Where-Object { $_.uid[0] -eq 'jnino' }
                $decomposed = 'Jose' + [string][char]0x0301 + ' Nin' + [string][char]0x0303 + 'o'
                ($decomposed -eq $jose.displayname[0]) | Should-BeTrue
                $jose.displayname = @($decomposed)

                $script:Fixture.Groups.Add([PSCustomObject]@{ cn = @('zz-test-stray'); description = @('x [ZZ-TEST-seed]') })

                $result = Test-FreeIPAEnvironment -Quiet
                $result.Passed | Should-BeFalse

                @(($result.Checks | Where-Object { $_.Name -eq 'Users' }).Missing) | Should-BeCollection @('awhitfield')
                $names = $result.Checks | Where-Object { $_.Name -eq 'User display names' }
                @($names.Missing).Count | Should-Be 1
                $names.Missing[0] | Should-MatchString '^jnino:'
                @(($result.Checks | Where-Object { $_.Name -eq 'Groups' }).Unexpected) | Should-BeCollection @('zz-test-stray')
            }
        }

        It 'reads a user without a manager under strict mode' {
            InModuleScope TestEnvironment {
                Set-StrictMode -Version Latest
                $user = @($script:Fixture.Users | Where-Object { @($_.manager).Count -eq 0 })[0]
                $user.PSObject.Properties.Remove('manager')

                $result = Test-FreeIPAEnvironment -SkipMembership -Quiet

                $result.Passed | Should-BeTrue
            }
        }

        It 'names each user, active or staged, who has no manager or another than the data names' {
            InModuleScope TestEnvironment {
                $managed = @($script:Fixture.Users | Where-Object { @($_.manager).Count -gt 0 })
                $none, $other = $managed[0, 1]
                $staged = $script:Fixture.StagedUsers[0]
                $expected = @(foreach ($user in $none, $other, $staged) {
                        '{0} <- {1}' -f $user.uid[0], $user.manager[0]
                    })
                $none.PSObject.Properties.Remove('manager')
                $other.manager = @('somebody-else')
                $staged.manager = @()

                $result = Test-FreeIPAEnvironment -Quiet

                $failed = @($result.Checks | Where-Object { $_.Passed -eq $false })
                $failed.Name | Should-BeCollection @('User managers')
                @($failed[0].Missing) | Should-BeCollection $expected -IgnoreOrder
                @($failed[0].Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'does not judge the manager of a preserved user, whom the seed never writes to again' {
            InModuleScope TestEnvironment {
                foreach ($user in $script:Fixture.PreservedUsers) { $user.manager = @() }

                (Test-FreeIPAEnvironment -Quiet).Passed | Should-BeTrue
            }
        }

        It 'names a membership the data lists and the realm lacks, and forgives one an automember rule added' {
            InModuleScope TestEnvironment {
                $user = @($script:Fixture.Users | Where-Object { @($_.memberof_group).Count -gt 1 } | Sort-Object { $_.uid[0] })[0]
                $dropped = $user.memberof_group[0]
                $user.memberof_group = @($user.memberof_group | Select-Object -Skip 1) + @('zz-test-automember-added')

                $check = (Test-FreeIPAEnvironment -Quiet).Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection @('{0} <- {1}' -f $dropped, $user.uid[0])
                @($check.Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'has a check for a type that was refused, which is not one of which there is none' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { throw 'HTTP 403' } -ParameterFilter { $Type -eq 'SudoRules' }

                $verifyArgs = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $result = Test-FreeIPAEnvironment -SkipMembership -Quiet @verifyArgs

                $check = @($result.Checks | Where-Object { $_.Name -eq 'SudoRules' })
                $check | Should-BeCollection -Count 1
                $check[0].Kind | Should-Be 'Unread'
                $check[0].Found | Should-BeNull
                $result.Passed | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-Be 'Could not count the seeded SudoRules: HTTP 403'
            }
        }

        It 'compares no memberships, nesting or managers under -SkipMembership and prints nothing under -Quiet' {
            InModuleScope TestEnvironment {
                $result = Test-FreeIPAEnvironment -SkipMembership -Quiet
                @($result.Checks | Where-Object { $_.Name -match 'memberships|nesting|(group|host) manager' }) |
                    Should-BeCollection -Count 0
                # Nor are they read: each kind is listed once, without the attributes that hold them.
                foreach ($name in 'Groups', 'Hostgroups', 'Hosts') {
                    Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter {
                        $Type -eq $name -and -not $Detail
                    }
                    Should-Invoke Get-FreeIPASeededObject -Times 0 -Exactly -ParameterFilter {
                        $Type -eq $name -and $Detail
                    }
                }
                Should-NotInvoke Write-TestMessage
            }
        }
    }
}
