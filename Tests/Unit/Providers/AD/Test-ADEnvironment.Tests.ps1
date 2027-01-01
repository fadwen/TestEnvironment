#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Verification is only worth having if it agrees with the seed about what a seeded object is
    called, and disagrees with the directory when a name came back wrong. So the domain here is
    built from the module's own seed files by the rules the seed applies - accounts by
    SamAccountName, computers and groups behind the prefix, every object under its OU with the tag
    in adminDescription - and the verifier must pass against it. Then one user is removed, one
    display name is swapped for its decomposed twin that -eq calls equal, one group is added that
    the data never names, and one rule-defined membership is dropped, and every one of those must
    be named in the result.

    Two things are specific to AD. Membership is a rule, so the expectation is what
    Resolve-ADTestGroupMember says over the seeded directory, and the same resolver is mocked here
    so the test is about the comparison rather than the rule. And a search base that does not exist
    is an error to the AD cmdlets, so when the seed OU is gone the verifier must report everything
    missing without searching.

    Everything is mocked. The directory is never reached.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    # The verifier and the directory below read a copy of the data with the first devices, among
    # them every device of danj, because a run over every seeded device took a second a test
    # (#389). Every person, group and record is still in it.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ADSeedData.ps1')
    $smallDataParameters = @{
        SourcePath = Join-Path -Path $moduleRoot -ChildPath 'Providers\AD\Data'
        DestinationPath = Join-Path -Path $TestDrive -ChildPath 'ADData'
    }
    $script:DataPath = Copy-ADTestSeedData @smallDataParameters
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ADDataPath', 'Asked', 'Computers', 'ExpectedPairs', 'GroupRows', 'Groups', 'MembersByDn', 'NotThere',
            'Policies', 'RefusedDn', 'RuleMembers', 'RuleRows', 'ServerRecords', 'ServiceAccounts', 'UserRows',
            'Users', 'ZoneTag'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Test-ADEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ DataPath = $script:DataPath } {
            param($DataPath)
            $script:ADDataPath = $DataPath
            Mock Get-ADTestDataPath { $script:ADDataPath }
            $script:ADConnection = $null
            Mock Write-TestMessage { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com'; ForestDN = 'DC=contoso,DC=com' } }
            Mock Get-ADTestSeedMarker { [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; Description = 'ZZ-TEST-seed' } }
            Mock Get-ADOrganizationalUnit { @([PSCustomObject]@{ Name = 'ZZ-TEST-TestData'; DistinguishedName = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }) }

            $seedRoot = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
            $data = $DataPath
            $read = { param($file) @(Import-Csv -LiteralPath (Join-Path -Path $data -ChildPath $file) -Encoding UTF8) }
            $userRows = & $read 'ADUsers.csv'
            $serviceRows = & $read 'ADServiceAccounts.csv'
            $deviceRows = & $read 'ADDevices.csv'
            $groupRows = & $read 'ADSecurityGroups.csv'

            $script:Users = [System.Collections.Generic.List[object]]@($userRows | ForEach-Object {
                    [PSCustomObject]@{ SamAccountName = $_.SamAccountName; DisplayName = $_.Name; DistinguishedName = "CN=$($_.Name),OU=$($_.Department),OU=Users,$seedRoot"; adminDescription = 'ZZ-TEST-seed' }
                })
            $dnByName = @{}
            foreach ($user in $script:Users) { $dnByName[$user.DisplayName] = $user.DistinguishedName }
            for ($i = 0; $i -lt $userRows.Count; $i++) {
                $managerDn = $dnByName[($userRows[$i].Manager -replace '^CN=', '')]
                $script:Users[$i] | Add-Member -NotePropertyName Manager -NotePropertyValue $managerDn
            }
            $script:ServiceAccounts = @($serviceRows | ForEach-Object {
                    [PSCustomObject]@{
                        SamAccountName = $_.SamAccountName
                        DisplayName = $_.Name
                        DistinguishedName = "CN=$($_.Name),OU=ServiceAccounts,$seedRoot"
                        adminDescription = 'ZZ-TEST-seed'
                        Manager = $dnByName[($_.Manager -replace '^CN=', '')]
                        servicePrincipalName = @(
                            foreach ($template in @($_.ServicePrincipalNames -split ';' | Where-Object { $_ })) {
                                $named = $template.Replace('{prefix}', 'zz-test-')
                                $named.Replace('{zone}', 'zz-test-lab.contoso.com')
                            }
                        )
                        # Written out and not resolved, so that the verifier is compared with the name itself.
                        'msDS-AllowedToDelegateTo' = @(
                            if ($_.DelegateTo) { 'MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433' }
                        )
                    }
                })
            $script:Computers = @($deviceRows | ForEach-Object {
                    [PSCustomObject]@{ Name = 'ZZ-TEST-{0}' -f $_.DeviceName; DistinguishedName = "CN=ZZ-TEST-$($_.DeviceName),OU=Devices,$seedRoot"; adminDescription = 'ZZ-TEST-seed'; ManagedBy = if ($_.AssignedUser) { $dnByName[$_.AssignedUser] } }
                })
            $script:Groups = [System.Collections.Generic.List[object]]@($groupRows | ForEach-Object {
                    [PSCustomObject]@{ Name = 'ZZ-TEST-{0}' -f $_.GroupName; DistinguishedName = "CN=ZZ-TEST-$($_.GroupName),OU=Groups,$seedRoot"; adminDescription = 'ZZ-TEST-seed'; ManagedBy = if ($_.ManagedBy) { $dnByName[($_.ManagedBy -replace '^CN=', '')] } }
                })

            # What each rule resolves to: two seeded users, chosen by the group so the sets differ.
            $script:RuleMembers = @{}
            $script:MembersByDn = @{}
            $ruleRows = @($groupRows | Where-Object { $_.MemberFilter })
            $i = 0
            foreach ($row in $ruleRows) {
                $picked = @($script:Users[($i % $script:Users.Count)], $script:Users[(($i + 7) % $script:Users.Count)])
                $i++
                $script:RuleMembers[$row.GroupName] = $picked
                $script:MembersByDn["CN=ZZ-TEST-$($row.GroupName),OU=Groups,$seedRoot"] = [System.Collections.Generic.List[object]]@($picked | ForEach-Object { [PSCustomObject]@{ DistinguishedName = $_.DistinguishedName } })
            }
            # Nesting: the child sits in each parent its row names.
            foreach ($row in ($groupRows | Where-Object { $_.MemberOfGroup })) {
                foreach ($parentName in @($row.MemberOfGroup -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
                    $parentDn = "CN=ZZ-TEST-$parentName,OU=Groups,$seedRoot"
                    if (-not $script:MembersByDn.ContainsKey($parentDn)) { $script:MembersByDn[$parentDn] = [System.Collections.Generic.List[object]]::new() }
                    $script:MembersByDn[$parentDn].Add([PSCustomObject]@{ DistinguishedName = "CN=ZZ-TEST-$($row.GroupName),OU=Groups,$seedRoot" })
                }
            }
            $script:UserRows = $userRows
            $script:RuleRows = $ruleRows
            $script:GroupRows = $groupRows
            $script:ExpectedPairs = (2 * $ruleRows.Count) + @($groupRows | ForEach-Object { @($_.MemberOfGroup -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }).Count

            Mock Get-ADUser {
                if ($SearchBase -like 'OU=Users,*') { return $script:Users.ToArray() }
                if ($SearchBase -like 'OU=ServiceAccounts,*') { return $script:ServiceAccounts }
                @()
            }
            Mock Get-ADComputer { $script:Computers }
            Mock Get-ADGroup { $script:Groups.ToArray() }
            Mock Resolve-ADTestGroupMember { if ($script:RuleMembers.ContainsKey($Rule.GroupName)) { $script:RuleMembers[$Rule.GroupName] } }
            Mock Get-ADGroupMember { if ($script:MembersByDn.ContainsKey($Identity)) { $script:MembersByDn[$Identity].ToArray() } else { @() } }
            Mock Get-ADObject { @() }

            $script:Policies = [System.Collections.Generic.List[object]]@((& $read 'ADPasswordPolicies.csv') | ForEach-Object {
                    [PSCustomObject]@{
                        Name = "ZZ-TEST-$($_.Name)"
                        AppliesTo = @("CN=ZZ-TEST-$($_.AppliesToGroup),OU=Groups,$seedRoot")
                        adminDescription = 'ZZ-TEST-seed'
                    }
                })
            Mock Get-ADFineGrainedPasswordPolicy { $script:Policies.ToArray() }

            # What the server answers, in its own shape, so the reader runs for real.
            $script:ZoneTag = @{ 'zz-test-lab.contoso.com' = 'ZZ-TEST-seed'; '214.10.in-addr.arpa' = 'ZZ-TEST-seed' }
            $script:ServerRecords = @{}
            foreach ($zoneName in $script:ZoneTag.Keys) { $script:ServerRecords[$zoneName] = [System.Collections.Generic.List[object]]::new() }
            $zone = Get-ADTestSeedZone
            $property = @{ A = 'IPv4Address'; CNAME = 'HostNameAlias'; TXT = 'DescriptiveText'; PTR = 'PtrDomainName' }
            foreach ($record in @(Get-ADTestSeedDnsRecord -Zone $zone)) {
                $script:ServerRecords[$zone[$record.Kind]].Add([PSCustomObject]@{
                        HostName = $record.Name
                        RecordType = $record.Type
                        RecordData = [PSCustomObject]@{ $property[$record.Type] = $record.Value }
                    })
            }
            Mock Import-Module { }
            Mock Get-ADTestDnsZoneObject {
                if ($script:ZoneTag.ContainsKey($ZoneName)) { [PSCustomObject]@{ adminDescription = $script:ZoneTag[$ZoneName] } }
            }
            Mock Get-DnsServerResourceRecord { $script:ServerRecords[$ZoneName].ToArray() }
        }
    }

    Context 'Core Functionality' {

        It 'counts the tagged contacts under the seed OU, without judging them' {
            InModuleScope TestEnvironment {
                Mock Get-ADObject -ParameterFilter { $LDAPFilter -eq '(objectClass=contact)' -and $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' } {
                    @(
                        [PSCustomObject]@{ Name = 'EdgeCase Contact'; DistinguishedName = 'CN=EdgeCase Contact,OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' }
                        [PSCustomObject]@{ Name = 'Payroll Vendor'; DistinguishedName = 'CN=Payroll Vendor,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                    )
                }

                $result = Test-ADEnvironment -Quiet -WarningAction SilentlyContinue
                $contacts = @($result.Checks | Where-Object { $_.Name -eq 'Contacts' })

                $contacts | Should-BeCollection -Count 1
                $contacts[0].Kind | Should-Be 'Count'
                $contacts[0].Found | Should-Be 1
                $contacts[0].Passed | Should-BeNull
                $result.Passed | Should-BeTrue
            }
        }

        It 'passes against a domain that holds exactly what the data describes, searching only under the seed OU' {
            InModuleScope TestEnvironment {
                $result = Test-ADEnvironment -Quiet

                $result.Provider | Should-Be 'AD'
                $result.Target | Should-Be 'contoso.com'
                $result.Passed | Should-BeTrue
                @($result.Checks | Where-Object { $_.Passed -eq $false }) | Should-BeCollection -Count 0

                ($result.Checks | Where-Object { $_.Name -eq 'Users' }).Expected | Should-Be $script:UserRows.Count
                ($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }).Expected | Should-Be $script:ExpectedPairs

                Should-Invoke Get-ADUser -Times 2 -Exactly -ParameterFilter { $SearchBase -like '*,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                # The directory leaves out a property nobody asked for, and the mock does not.
                Should-Invoke Get-ADUser -Times 2 -Exactly -ParameterFilter { $Properties -contains 'Manager' }
                Should-Invoke Get-ADUser -Times 1 -Exactly -ParameterFilter {
                    $Properties -contains 'msDS-AllowedToDelegateTo' -and
                    $Properties -contains 'servicePrincipalName' -and $SearchBase -like 'OU=ServiceAccounts,*'
                }
                Should-Invoke Get-ADComputer -Times 1 -Exactly -ParameterFilter { $SearchBase -eq 'OU=Devices,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                Should-Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter { $SearchBase -eq 'OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                # Once for every row of the groups file, rule or not, and every one under the seed
                # root: the second line is the total, so none went anywhere else.
                Should-Invoke Resolve-ADTestGroupMember -Times $script:GroupRows.Count -Exactly -ParameterFilter { $SeedRoot -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                Should-Invoke Resolve-ADTestGroupMember -Times $script:GroupRows.Count -Exactly
            }
        }

        It 'leaves an object inside the seed OU alone when it does not carry the tag, and reports it unexpected to nobody' {
            InModuleScope TestEnvironment {
                # Not the module's: it is inside the container but not tagged, so ownership discovery
                # skips it the same way teardown would, and it is neither present nor unexpected.
                $script:Groups.Add([PSCustomObject]@{ Name = 'ZZ-TEST-Not Ours'; DistinguishedName = 'CN=ZZ-TEST-Not Ours,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'; adminDescription = $null })
                $groups = (Test-ADEnvironment -SkipMembership -Quiet -WarningAction SilentlyContinue).Checks | Where-Object { $_.Name -eq 'Groups' }
                $groups.Passed | Should-BeTrue
                @($groups.Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'names a missing user, a name that came back decomposed, and a group the data never describes' {
            InModuleScope TestEnvironment {
                # The AD data logs its people in as first name plus initial, so the same two people
                # carry different logins here than in every other provider.
                $gone = $script:Users | Where-Object { $_.SamAccountName -eq 'danj' }
                $null = $script:Users.Remove($gone)

                $jose = $script:Users | Where-Object { $_.SamAccountName -eq 'josen' }
                $decomposed = 'Jose' + [string][char]0x0301 + ' Nin' + [string][char]0x0303 + 'o'
                ($decomposed -eq $jose.DisplayName) | Should-BeTrue
                $jose.DisplayName = $decomposed

                $script:Groups.Add([PSCustomObject]@{ Name = 'ZZ-TEST-Stray'; DistinguishedName = 'CN=ZZ-TEST-Stray,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })

                $result = Test-ADEnvironment -Quiet
                $result.Passed | Should-BeFalse

                @(($result.Checks | Where-Object { $_.Name -eq 'Users' }).Missing) | Should-BeCollection @('danj')
                $names = $result.Checks | Where-Object { $_.Name -eq 'User display names' }
                @($names.Missing).Count | Should-Be 1
                $names.Missing[0] | Should-MatchString '^josen:'
                @(($result.Checks | Where-Object { $_.Name -eq 'Groups' }).Unexpected) | Should-BeCollection @('ZZ-TEST-Stray')
            }
        }

        It 'names what a deleted person owned, as the directory leaves it' {
            InModuleScope TestEnvironment {
                # The person and the links to them go together, so the group filled from the owners
                # of the mobile devices expects one member less and passes.
                $gone = $script:Users | Where-Object { $_.SamAccountName -eq 'danj' }
                $null = $script:Users.Remove($gone)
                $lost = @{ ManagedBy = 0; Group = 0; Manager = 0 }
                foreach ($report in @($script:Users | Where-Object { $_.Manager -eq $gone.DistinguishedName })) {
                    $report.Manager = $null
                    $lost.Manager++
                }
                foreach ($computer in @($script:Computers | Where-Object { $_.ManagedBy -eq $gone.DistinguishedName })) {
                    $computer.ManagedBy = $null
                    $lost.ManagedBy++
                }
                foreach ($group in @($script:Groups | Where-Object { $_.ManagedBy -eq $gone.DistinguishedName })) {
                    $group.ManagedBy = $null
                    $lost.Group++
                }

                $result = Test-ADEnvironment -SkipMembership -Quiet

                $lost.ManagedBy | Should-BeGreaterThan 0
                $lost.Group | Should-BeGreaterThan 0
                $lost.Manager | Should-BeGreaterThan 0
                $managers = $result.Checks | Where-Object { $_.Name -eq 'User managers' }
                @($managers.Missing) | Should-BeCollection -Count $lost.Manager
                @($managers.Missing) | Should-All { $_ -like '* <- danj' }
                $computers = $result.Checks | Where-Object { $_.Name -eq 'Computer owners' }
                $groups = $result.Checks | Where-Object { $_.Name -eq 'Group owners' }
                @($computers.Missing) | Should-BeCollection -Count $lost.ManagedBy
                @($computers.Missing) | Should-All { $_ -like 'ZZ-TEST-* <- danj' }
                @($groups.Missing) | Should-BeCollection -Count $lost.Group
                @($groups.Missing) | Should-All { $_ -like 'ZZ-TEST-* <- danj' }
            }
        }

        It 'names a person who lost a manager that is still there' {
            InModuleScope TestEnvironment {
                @($script:Users | Where-Object { $_.SamAccountName -eq 'adamb' })[0].Manager = $null

                $result = Test-ADEnvironment -SkipMembership -Quiet

                $result.Passed | Should-BeFalse
                @($result.Failed) | Should-BeCollection -Count 1
                $check = $result.Checks | Where-Object { $_.Name -eq 'User managers' }
                @($check.Missing) | Should-BeCollection @('adamb <- danj')
            }
        }

        It 'names an object whose owner is <Case>' -ForEach @(
            @{ Case = 'another seeded person'; OwnerDn = $null }
            @{ Case = 'a person of the same name outside the seed'; OwnerDn = 'CN=Christine Koch,OU=Staff,DC=contoso,DC=com' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ OwnerDn = $OwnerDn } {
                param($OwnerDn)
                if (-not $OwnerDn) {
                    $OwnerDn = @($script:Users | Where-Object { $_.SamAccountName -eq 'danj' })[0].DistinguishedName
                }
                @($script:ServiceAccounts | Where-Object { $_.SamAccountName -eq 'svc-sqlengine' })[0].Manager = $OwnerDn

                $check = (Test-ADEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'Service account managers' }

                @($check.Missing) | Should-BeCollection -Count 1
                $check.Missing[0] | Should-BeLikeString 'svc-sqlengine <- *'
                $check.Passed | Should-BeFalse
            }
        }

        It 'judges the delegation of a service account that has <Has>' -ForEach @(
            @{ Has = 'none'; Targets = @(); Passed = $false }
            @{ Has = 'another target only'; Targets = @('http/by-hand.contoso.com'); Passed = $false }
            @{
                Has = 'the target in another case, and one more'
                Targets = 'mssqlsvc/ZZ-TEST-sea-sql-001.zz-test-lab.contoso.com:1433', 'http/by-hand.contoso.com'
                Passed = $true
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Targets = $Targets; Passed = $Passed } {
                param($Targets, $Passed)
                $account = @($script:ServiceAccounts | Where-Object { $_.SamAccountName -eq 'svc-webapp' })[0]
                $account.'msDS-AllowedToDelegateTo' = $Targets

                $check = (Test-ADEnvironment -SkipMembership -Quiet).Checks |
                    Where-Object { $_.Name -eq 'Service account delegations' }

                $check.Expected | Should-Be 1
                $check.Passed | Should-Be $Passed
                @($check.Unexpected) | Should-BeCollection -Count 0
                $missing = @(
                    if (-not $Passed) {
                        'svc-webapp -> MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433'
                    }
                )
                @($check.Missing) | Should-BeCollection $missing
            }
        }

        It 'judges the principal names of a service account that has <Has>' -ForEach @(
            @{ Has = 'none'; Held = @(); Passed = $false }
            @{ Has = 'another name only'; Held = @('MSSQLSvc/by-hand.contoso.com'); Passed = $false }
            @{
                Has = 'its name in another case, and one more'
                Held = 'mssqlsvc/ZZ-TEST-sea-sql-001.zz-test-lab.contoso.com:1433', 'MSSQLSvc/by-hand.contoso.com'
                Passed = $true
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Held = $Held; Passed = $Passed } {
                param($Held, $Passed)
                $account = @($script:ServiceAccounts | Where-Object { $_.SamAccountName -eq 'svc-sqlengine' })[0]
                $account.servicePrincipalName = $Held

                $checks = (Test-ADEnvironment -SkipMembership -Quiet).Checks
                $check = $checks | Where-Object { $_.Name -eq 'Service account principal names' }

                $check.Expected | Should-Be 8
                $check.Passed | Should-Be $Passed
                @($check.Unexpected) | Should-BeCollection -Count 0
                $missing = @(
                    if (-not $Passed) {
                        'svc-sqlengine: MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433'
                    }
                )
                @($check.Missing) | Should-BeCollection $missing
                # The delegation names the same target and is another attribute of another account.
                ($checks | Where-Object { $_.Name -eq 'Service account delegations' }).Passed | Should-BeTrue
            }
        }

        It 'names a rule-defined membership the group lacks, and forgives a member the rule never named' {
            InModuleScope TestEnvironment {
                $row = $script:RuleRows[0]
                $dn = "CN=ZZ-TEST-$($row.GroupName),OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com"
                $dropped = $script:MembersByDn[$dn][0]
                $null = $script:MembersByDn[$dn].Remove($dropped)
                $script:MembersByDn[$dn].Add([PSCustomObject]@{ DistinguishedName = 'CN=By Hand,OU=Sales,OU=Users,OU=ZZ-TEST-TestData,DC=contoso,DC=com' })

                $check = (Test-ADEnvironment -Quiet).Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                @($check.Missing) | Should-BeCollection @('ZZ-TEST-{0} <- {1}' -f $row.GroupName, $dropped.DistinguishedName)
                @($check.Unexpected) | Should-BeCollection -Count 0
            }
        }

        It 'reports everything missing and searches nothing when the seed OU is gone' {
            InModuleScope TestEnvironment {
                Mock Get-ADOrganizationalUnit { @() }
                $result = Test-ADEnvironment -Quiet -WarningVariable warnings -WarningAction SilentlyContinue
                $result.Passed | Should-BeFalse
                $users = $result.Checks | Where-Object { $_.Name -eq 'Users' }
                $users.Found | Should-Be 0
                @($users.Missing).Count | Should-Be $script:UserRows.Count
                @($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }) | Should-BeCollection -Count 0
                @($warnings | Where-Object { $_ -like '*does not exist*' }).Count | Should-Be 1
                Should-NotInvoke Get-ADUser
                Should-NotInvoke Get-ADGroupMember
            }
        }

        It 'names a password policy that is gone, one it cannot prove, and one whose group was deleted' {
            InModuleScope TestEnvironment {
                $group = $script:Groups | Where-Object { $_.Name -eq 'ZZ-TEST-Executives' }
                $null = $script:Groups.Remove($group)
                # The directory drops the link with the group.
                ($script:Policies | Where-Object { $_.Name -eq 'ZZ-TEST-executives' }).AppliesTo = @()
                $null = $script:Policies.Remove(($script:Policies | Where-Object { $_.Name -eq 'ZZ-TEST-privileged' }))
                ($script:Policies | Where-Object { $_.Name -eq 'ZZ-TEST-contractors' }).adminDescription = $null

                $result = Test-ADEnvironment -SkipMembership -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                $policies = $result.Checks | Where-Object { $_.Name -eq 'Password policies' }
                @($policies.Missing) -join ',' | Should-Be 'ZZ-TEST-contractors,ZZ-TEST-privileged'
                $subjects = $result.Checks | Where-Object { $_.Name -eq 'Password policy subjects' }
                @($subjects.Missing) | Should-BeCollection -Count 3
                $subjects.Missing -join ';' | Should-BeLikeString '*ZZ-TEST-executives <- ZZ-TEST-Executives*'
                @($warnings | Where-Object { $_ -like "*'ZZ-TEST-contractors' does not carry*" }) | Should-BeCollection -Count 1
            }
        }

        It 'does not take a group of the same name outside the seed OU for the one a policy applies to' {
            InModuleScope TestEnvironment {
                ($script:Policies | Where-Object { $_.Name -eq 'ZZ-TEST-executives' }).AppliesTo = @('CN=ZZ-TEST-Executives,OU=Finance,DC=contoso,DC=com')

                $check = (Test-ADEnvironment -SkipMembership -Quiet).Checks | Where-Object { $_.Name -eq 'Password policy subjects' }

                @($check.Missing) -join ',' | Should-Be 'ZZ-TEST-executives <- ZZ-TEST-Executives'
            }
        }

        It 'leaves the edge case policy and a policy of somebody else out of the verdict' {
            InModuleScope TestEnvironment {
                $script:Policies.Add([PSCustomObject]@{ Name = 'EdgeCase Short Expiry'; AppliesTo = @(); adminDescription = 'ZZ-TEST-seed' })
                $script:Policies.Add([PSCustomObject]@{ Name = 'Finance'; AppliesTo = @(); adminDescription = $null })

                (Test-ADEnvironment -SkipMembership -Quiet).Passed | Should-BeTrue
            }
        }

        It 'names a tagged policy under the prefix that the data does not describe' {
            InModuleScope TestEnvironment {
                $script:Policies.Add([PSCustomObject]@{ Name = 'ZZ-TEST-stray'; AppliesTo = @(); adminDescription = 'ZZ-TEST-seed' })

                $check = (Test-ADEnvironment -SkipMembership -Quiet).Checks | Where-Object { $_.Name -eq 'Password policies' }

                $check.Passed | Should-BeFalse
                @($check.Unexpected) -join ',' | Should-Be 'ZZ-TEST-stray'
            }
        }

        It 'names the DNS records that are gone, and forgives one the data never named' {
            InModuleScope TestEnvironment {
                $forward = $script:ServerRecords['zz-test-lab.contoso.com']
                $null = $forward.Remove(($forward | Where-Object { $_.RecordData.PSObject.Properties['IPv4Address'] -and $_.RecordData.IPv4Address -eq '10.214.0.31' }))
                $reverse = $script:ServerRecords['214.10.in-addr.arpa']
                $null = $reverse.Remove(($reverse | Where-Object { $_.HostName -eq '250.0' }))
                $forward.Add([PSCustomObject]@{ HostName = 'extra'; RecordType = 'A'; RecordData = [PSCustomObject]@{ IPv4Address = '10.214.9.9' } })
                $forward.Add([PSCustomObject]@{ HostName = '@'; RecordType = 'SOA'; RecordData = [PSCustomObject]@{ SerialNumber = 4 } })

                $result = Test-ADEnvironment -SkipMembership -Quiet

                ($result.Checks | Where-Object { $_.Name -eq 'DNS zones' }).Passed | Should-BeTrue
                $records = $result.Checks | Where-Object { $_.Name -eq 'DNS records' }
                @($records.Missing) | Should-BeCollection -Count 2
                $records.Missing[0] | Should-Be '214.10.in-addr.arpa: 250.0 PTR zz-test-retired-01.zz-test-lab.contoso.com.'
                $records.Missing[1] | Should-Be 'zz-test-lab.contoso.com: vip A 10.214.0.31'
            }
        }

        It 'counts a DNS zone as missing when it is <Case>, and reads nothing from it' -ForEach @(
            @{ Case = 'gone'; Tag = ''; Warned = 0 }
            @{ Case = 'not tagged'; Tag = 'other'; Warned = 1 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Tag = $Tag; Warned = $Warned } {
                param($Tag, $Warned)
                if ($Tag) { $script:ZoneTag['214.10.in-addr.arpa'] = $Tag } else { $script:ZoneTag.Remove('214.10.in-addr.arpa') }

                $result = Test-ADEnvironment -SkipMembership -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                @(($result.Checks | Where-Object { $_.Name -eq 'DNS zones' }).Missing) -join ',' | Should-Be '214.10.in-addr.arpa'
                ($result.Checks | Where-Object { $_.Name -eq 'DNS records' }).Passed | Should-BeFalse
                Should-NotInvoke Get-DnsServerResourceRecord -ParameterFilter { $ZoneName -eq '214.10.in-addr.arpa' }
                @($warnings | Where-Object { $_ -like '*cannot prove*' }) | Should-BeCollection -Count $Warned
            }
        }

        It 'reads the DNS records from <Case>' -ForEach @(
            @{ Case = 'the connected server'; Server = 'dc01.contoso.com' }
            @{ Case = 'the local computer when no server is connected'; Server = $null }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Server = $Server } {
                param($Server)
                $script:Asked = [System.Collections.Generic.List[string]]::new()
                Mock Get-DnsServerResourceRecord {
                    $script:Asked.Add([string]$ComputerName)
                    $script:ServerRecords[$ZoneName].ToArray()
                }
                $script:ADConnection = if ($Server) { [PSCustomObject]@{ Server = $Server } } else { $null }
                $null = Test-ADEnvironment -SkipMembership -Quiet

                $script:Asked | Should-BeCollection -Count 2
                @($script:Asked | Where-Object { $_ -ne [string]$Server }) | Should-BeCollection -Count 0
            }
        }

        It 'does not judge the records of a zone that could not be read, and still names one gone from the other' {
            InModuleScope TestEnvironment {
                Mock Get-DnsServerResourceRecord -ParameterFilter { $ZoneName -eq '214.10.in-addr.arpa' } { throw 'refused' }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $result = Test-ADEnvironment -SkipMembership -Quiet @quiet

                ($result.Checks | Where-Object { $_.Name -eq 'DNS records' }).Kind | Should-Be 'Unread'
                $result.Passed | Should-BeTrue
                "$($warnings[0])" | Should-Be ("Could not read the records of the DNS zone '214.10.in-addr.arpa', " +
                    'so they are not judged: refused')

                $forward = $script:ServerRecords['zz-test-lab.contoso.com']
                $count = $forward.Count
                $gone = $forward | Where-Object {
                    $_.HostName -eq 'vip' -and $_.RecordData.PSObject.Properties['IPv4Address'] -and
                    $_.RecordData.IPv4Address -eq '10.214.0.31'
                }
                $null = $forward.Remove($gone)

                $result = Test-ADEnvironment -SkipMembership -Quiet @quiet

                $records = $result.Checks | Where-Object { $_.Name -eq 'DNS records' }
                $records.Passed | Should-BeFalse
                $records.Expected | Should-Be $count
                @($records.Missing) | Should-BeCollection @('zz-test-lab.contoso.com: vip A 10.214.0.31')
            }
        }

        It 'does not judge a group whose members could not be read, and still names one another group lacks' {
            InModuleScope TestEnvironment {
                # One that has a rule and is a parent as well, so its pairs come from two kinds of row.
                $parents = @($script:GroupRows.MemberOfGroup | ForEach-Object { $_ -split ';' } | ForEach-Object { $_.Trim() })
                $refused = @($script:RuleRows | Where-Object { $parents -contains $_.GroupName })[0].GroupName
                $script:RefusedDn = "CN=ZZ-TEST-$refused,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com"
                Mock Get-ADGroupMember -ParameterFilter { $Identity -eq $script:RefusedDn } { throw 'refused' }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $result = Test-ADEnvironment -Quiet @quiet

                ($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }).Kind | Should-Be 'Unread'
                $result.Passed | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-Be "Could not read the members of 'ZZ-TEST-$refused', so they are not judged: refused"

                $other = @($script:RuleRows | Where-Object { $_.GroupName -ne $refused })[0].GroupName
                $members = $script:MembersByDn["CN=ZZ-TEST-$other,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com"]
                $dropped = $members[0].DistinguishedName
                $members.RemoveAt(0)

                $result = Test-ADEnvironment -Quiet @quiet

                $check = $result.Checks | Where-Object { $_.Name -eq 'Group memberships' }
                $check.Passed | Should-BeFalse
                $check.Expected | Should-Be ($script:ExpectedPairs - $script:MembersByDn[$script:RefusedDn].Count)
                @($check.Missing) | Should-BeCollection @("ZZ-TEST-$other <- $dropped")
            }
        }

        It 'counts what belongs in a <Kind> as missing when the directory answers that it is not there' -ForEach @(
            @{ Kind = 'group'; Check = 'Group memberships'; Start = 'ZZ-TEST-{0} <- ' }
            @{ Kind = 'zone'; Check = 'DNS records'; Start = '214.10.in-addr.arpa: ' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Check = $Check; Start = $Start } {
                param($Check, $Start)
                $gone = $script:RuleRows[0].GroupName
                $script:RefusedDn = "CN=ZZ-TEST-$gone,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com"
                $script:NotThere = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new('not there'), 'NotThere',
                    [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                Mock Get-ADGroupMember -ParameterFilter { $Identity -eq $script:RefusedDn } {
                    throw $script:NotThere
                }
                Mock Get-DnsServerResourceRecord -ParameterFilter { $ZoneName -eq '214.10.in-addr.arpa' } {
                    throw $script:NotThere
                }

                $result = Test-ADEnvironment -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                @($result.Checks | Where-Object { $_.Passed -eq $false }).Name |
                    Should-BeCollection @('DNS records', 'Group memberships')
                $lost = @(($result.Checks | Where-Object { $_.Name -eq $Check }).Missing)
                $lost.Count | Should-BeGreaterThan 0
                $lostStart = $Start -f $gone
                $lost | Should-All { $_.StartsWith($lostStart, [StringComparison]::Ordinal) }
                @($warnings | Where-Object { $_ -like '*was not found*counts as missing: not there' }) |
                    Should-BeCollection -Count 2
            }
        }

        It 'judges no record, with a warning for each zone, when the DNS server does not answer' {
            InModuleScope TestEnvironment {
                Mock Get-DnsServerResourceRecord { throw 'The RPC server is unavailable.' }

                $result = Test-ADEnvironment -SkipMembership -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                ($result.Checks | Where-Object { $_.Name -eq 'DNS zones' }).Passed | Should-BeTrue
                $records = $result.Checks | Where-Object { $_.Name -eq 'DNS records' }
                $records.Kind | Should-Be 'Unread'
                $records.Found | Should-BeNull
                @($warnings | Where-Object { $_ -like '*not judged: The RPC server is unavailable*' }) | Should-BeCollection -Count 2
            }
        }

        It 'does not judge DNS, and says so, where the DnsServer module is not available' {
            InModuleScope TestEnvironment {
                Mock Import-Module { throw 'The specified module was not loaded.' }

                $result = Test-ADEnvironment -SkipMembership -Quiet -WarningVariable warnings -WarningAction SilentlyContinue

                $result.Passed | Should-BeTrue
                $dnsChecks = @($result.Checks | Where-Object { $_.Name -like 'DNS*' })
                @($dnsChecks.Name) | Should-BeCollection @('DNS zones', 'DNS records')
                @($dnsChecks.Kind) | Should-BeCollection @('Unread', 'Unread')
                @($warnings | Where-Object { $_ -like '*DnsServer module is not available*' }) | Should-BeCollection -Count 1
                Should-NotInvoke Get-ADTestDnsZoneObject
            }
        }

        It 'reads no memberships under -SkipMembership and prints nothing under -Quiet' {
            InModuleScope TestEnvironment {
                $result = Test-ADEnvironment -SkipMembership -Quiet
                @($result.Checks | Where-Object { $_.Name -eq 'Group memberships' }) | Should-BeCollection -Count 0
                Should-NotInvoke Get-ADGroupMember
                Should-NotInvoke Resolve-ADTestGroupMember
                Should-NotInvoke Write-TestMessage
            }
        }
    }
}
