#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The group step: creation, nesting and membership from ADSecurityGroups.csv.

    Membership was untestable until the rules moved into the data. What is pinned now is that
    every row with a rule is resolved through Resolve-ADTestGroupMember with the seed OU, that
    the members it returns are what is added and counted, that a member the group already holds
    is neither an error nor an addition, that nesting looks its groups up inside the seed OU, and
    that -WhatIf and -SkipMemberAssignment add nobody.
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
            'Added', 'Root', 'Rows', 'TestCreated', 'TestLostLookup', 'TestNotFound',
            'TestRefused'
        )
    }
}


Describe 'New-ADTestSecurityGroups' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Root = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Write-Progress { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com'; ForestDN = 'DC=contoso,DC=com' } }
            Mock Get-ADOrganizationalUnit { [PSCustomObject]@{ DistinguishedName = $Identity } }

            # Three rows: a rule, a nesting into the first, and a manual group. The whole file is
            # covered by SeedData.Tests.ps1; the step's behaviour needs only these shapes.
            $script:Rows = @(
                [PSCustomObject]@{ GroupName = 'Sales'; GroupType = 'Security'; GroupScope = 'Global'; Description = 'd'; Category = 'Departmental'; MembershipCriteria = 'Sales'; AutoAssignment = 'True'; MemberFilter = "Department -eq 'Sales'"; MemberSource = ''; MemberLimit = ''; Mail = ''; Info = ''; ManagedBy = ''; MemberOfGroup = '' }
                [PSCustomObject]@{ GroupName = 'Sales Management'; GroupType = 'Security'; GroupScope = 'Global'; Description = 'd'; Category = 'Departmental'; MembershipCriteria = 'Managers'; AutoAssignment = 'True'; MemberFilter = "Department -eq 'Sales' -and Title -like '*Manager*'"; MemberSource = ''; MemberLimit = ''; Mail = ''; Info = ''; ManagedBy = 'Arturo Lopez'; MemberOfGroup = 'Sales' }
                [PSCustomObject]@{ GroupName = 'Zürich Site Access'; GroupType = 'Security'; GroupScope = 'Global'; Description = 'd'; Category = 'Physical Access'; MembershipCriteria = 'Manual'; AutoAssignment = 'False'; MemberFilter = ''; MemberSource = ''; MemberLimit = ''; Mail = ''; Info = ''; ManagedBy = ''; MemberOfGroup = '' }
            )
            Mock Import-Csv { $script:Rows }
            Mock Test-Path { $true }

            $script:TestCreated = [System.Collections.Generic.List[string]]::new()
            $script:Added = [System.Collections.Generic.List[object]]::new()
            Mock New-ADGroup { $script:TestCreated.Add($Name) }
            # No group exists before the run, and every seeded group exists after: the second
            # lookup pattern is what nesting and membership use.
            Mock Get-ADGroup {
                if ($Filter -match "Name -eq '(?<n>[^']+)'" -and $script:TestCreated -contains $Matches.n) {
                    [PSCustomObject]@{ Name = $Matches.n; DistinguishedName = "CN=$($Matches.n),OU=Groups,$($script:Root)" }
                }
            }
            Mock Get-ADUser { [PSCustomObject]@{ SamAccountName = 'alopez'; DistinguishedName = "CN=alopez,OU=Users,$($script:Root)" } }
            Mock Resolve-ADTestGroupMember {
                switch ($Rule.GroupName) {
                    'Sales' {
                        @(
                            [PSCustomObject]@{ SamAccountName = 'alopez'; DistinguishedName = "CN=alopez,OU=Users,$($script:Root)" }
                            [PSCustomObject]@{ SamAccountName = 'bmoore'; DistinguishedName = "CN=bmoore,OU=Users,$($script:Root)" }
                        )
                    }
                    'Sales Management' { @([PSCustomObject]@{ SamAccountName = 'alopez'; DistinguishedName = "CN=alopez,OU=Users,$($script:Root)" }) }
                }
            }
            Mock Add-ADGroupMember { $script:Added.Add(@{ Group = $Identity; Members = @($Members) }) }
            Mock Get-ADObject { @() }
            Mock Set-ADObject { }
        }
    }

    Context 'Core Functionality' {

        It 'resolves every rule through the resolver with the seed OU, and adds exactly what it returns' {
            InModuleScope TestEnvironment {
                $r = New-ADTestSecurityGroups -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestSecurityGroupsResult'

                Should-Invoke Resolve-ADTestGroupMember -Times 2 -Exactly -ParameterFilter { $SeedRoot -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                Should-NotInvoke Resolve-ADTestGroupMember -ParameterFilter { $Rule.GroupName -eq 'Zürich Site Access' }

                $r.CreatedGroups | Should-Be 3
                $r.MembersAdded | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0
                # The Sales group takes two adds: the nesting of Sales Management, and its members.
                $memberAdd = @($script:Added | Where-Object { $_.Group -like 'CN=ZZ-TEST-Sales,*' -and $_.Members -like 'CN=alopez,*' })
                $memberAdd.Count | Should-Be 1
                $memberAdd[0].Members | Should-BeCollection @("CN=alopez,OU=Users,$($script:Root)", "CN=bmoore,OU=Users,$($script:Root)")
            }
        }

        It 'nests a group into its parent, looking both up inside the seed OU' {
            InModuleScope TestEnvironment {
                $r = New-ADTestSecurityGroups -PassThru -Confirm:$false

                $r.GroupsNested | Should-Be 1
                $nest = @($script:Added | Where-Object { $_.Members -like 'CN=ZZ-TEST-Sales Management,*' })
                $nest.Count | Should-Be 1
                $nest[0].Group | Should-Be "CN=ZZ-TEST-Sales,OU=Groups,$($script:Root)"
                # Three existence checks, the child and the parent of the nesting, and two membership
                # lookups, all under the seed OU: the second line is the total, so none went elsewhere.
                Should-Invoke Get-ADGroup -Times 7 -Exactly -ParameterFilter { $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                Should-Invoke Get-ADGroup -Times 7 -Exactly
            }
        }

        It 'counts a member the group already holds as neither an addition nor an error' {
            InModuleScope TestEnvironment {
                Mock Add-ADGroupMember {
                    if (@($Members).Count -gt 1) { throw 'The specified account name is already a member of the group' }
                    if ($Members -like 'CN=alopez,*') { throw 'The specified account name is already a member of the group' }
                    $script:Added.Add(@{ Group = $Identity; Members = @($Members) })
                }

                $r = New-ADTestSecurityGroups -PassThru -Confirm:$false

                # Sales: alopez already there, bmoore added. Sales Management: alopez already there.
                $r.MembersAdded | Should-Be 1
                $r.Errors | Should-BeCollection -Count 0
            }
        }

        It 'adds nobody under -SkipMemberAssignment, and reports zero rather than a stale count' {
            InModuleScope TestEnvironment {
                $r = New-ADTestSecurityGroups -SkipMemberAssignment -PassThru -Confirm:$false

                Should-NotInvoke Resolve-ADTestGroupMember
                Should-NotInvoke Add-ADGroupMember
                $r.MembersAdded | Should-Be 0
                $r.GroupsNested | Should-Be 0
            }
        }

        It 'creates, nests and adds nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-ADTestSecurityGroups -WhatIf

                Should-NotInvoke New-ADGroup
                Should-NotInvoke Add-ADGroupMember
                Should-NotInvoke Resolve-ADTestGroupMember
            }
        }
    }

    Context 'Error Handling' {

        It 'records a resolver failure against its group and carries on with the rest' {
            InModuleScope TestEnvironment {
                Mock Resolve-ADTestGroupMember {
                    if ($Rule.GroupName -eq 'Sales') { throw 'The search filter cannot be recognized' }
                    @([PSCustomObject]@{ SamAccountName = 'alopez'; DistinguishedName = "CN=alopez,OU=Users,$($script:Root)" })
                }

                $r = New-ADTestSecurityGroups -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-MatchString 'Sales.*cannot be recognized'
                $r.MembersAdded | Should-Be 1
            }
        }

        Context 'A group that exists and lost its owner' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TestCreated.Add('ZZ-TEST-Sales Management')
                    Mock Get-ADUser { [PSCustomObject]@{ Name = 'Arturo Lopez'; DistinguishedName = "CN=Arturo Lopez,OU=Users,$($script:Root)"; adminDescription = 'ZZ-TEST-seed' } }
                    Mock Get-ADObject -ParameterFilter { $LDAPFilter -eq '(objectClass=group)' } {
                        [PSCustomObject]@{ Name = 'ZZ-TEST-Sales Management'; DistinguishedName = "CN=ZZ-TEST-Sales Management,OU=Groups,$($script:Root)"; managedBy = $null; adminDescription = 'ZZ-TEST-seed' }
                    }
                }
            }

            It 'gets it back, and is counted' {
                InModuleScope TestEnvironment {
                    $r = New-ADTestSecurityGroups -PassThru -Confirm:$false

                    $r.OwnersUpdated | Should-Be 1
                    $r.SkippedGroups | Should-Be 1
                    Should-Invoke Set-ADObject -Times 1 -Exactly -ParameterFilter {
                        $Identity -like 'CN=ZZ-TEST-Sales Management,*' -and $Replace['managedBy'] -like 'CN=Arturo Lopez,*'
                    }
                }
            }

            It 'is reported after the rest of the work when it is refused, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Set-ADObject { throw 'Access is denied' }
                    $received = [System.Collections.Generic.List[object]]::new()
                    $run = {
                        New-ADTestSecurityGroups -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    }

                    if ($Preference -eq 'Stop') {
                        $run | Should-Throw -FullyQualifiedErrorId 'ADTestOwnerNotSet,New-ADTestSecurityGroups'
                    } else {
                        & $run
                        $received | Should-BeCollection -Count 2
                        $received[1].FullyQualifiedErrorId | Should-Be 'ADTestOwnerNotSet,New-ADTestSecurityGroups'
                    }

                    $received[0].CreatedGroups | Should-Be 2
                    $received[0].MembersAdded | Should-Be 3
                    @($received[0].Errors) | Should-BeCollection -Count 1
                }
            }
        }

        Context 'What a group needs is not there, or was not read' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TestNotFound = [System.Management.Automation.ErrorRecord]::new(
                        [System.Exception]::new('Directory object not found'), 'NotFound',
                        [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                }
            }

            It 'keeps each group without a unit in Errors, and goes on, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Get-ADOrganizationalUnit { throw $script:TestNotFound }

                    $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                    $r = New-ADTestSecurityGroups @runArgs -WarningAction SilentlyContinue

                    $r.CreatedGroups | Should-Be 0
                    # One entry for each group, and none for its nesting or its members. The counts are of
                    # the groups that were made and that exist.
                    $r.Errors | Should-BeCollection -Count 3
                    $r.Errors | Should-All { $_ -like 'OU not found:*' }
                    $r.SkippedGroups | Should-Be 0
                    Should-NotInvoke New-ADGroup
                }
            }

            It 'does not report the nesting of a group again whose <Side> was refused' -ForEach @(
                @{ Side = 'child'; Refused = 'ZZ-TEST-Sales Management' }
                @{ Side = 'parent'; Refused = 'ZZ-TEST-Sales' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Refused = $Refused } {
                    param($Refused)
                    $script:TestRefused = $Refused
                    Mock New-ADGroup {
                        if ($Name -eq $script:TestRefused) { throw 'Access is denied' }
                        $script:TestCreated.Add($Name)
                    }

                    $output = New-ADTestSecurityGroups -PassThru -Confirm:$false -ErrorAction Continue 2>&1
                    $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                    $r.CreatedGroups | Should-Be 2
                    $r.Errors | Should-BeCollection -Count 1
                    $r.Errors[0] | Should-BeLikeString 'Group creation error for *: Access is denied'
                }
            }

            It 'takes a unit that is not there for no failure of a preview' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { throw $script:TestNotFound }

                    $r = New-ADTestSecurityGroups -PassThru -WhatIf

                    @($r.Errors) | Should-BeCollection @()
                    Should-NotInvoke New-ADGroup
                }
            }

            It 'creates no group when the <Lookup> could not be read, under <Preference>' -ForEach @(
                @{ Lookup = 'unit'; Preference = 'Stop' }
                @{ Lookup = 'unit'; Preference = 'Continue' }
                @{ Lookup = 'group itself'; Preference = 'Stop' }
                @{ Lookup = 'group itself'; Preference = 'Continue' }
                @{ Lookup = 'owner'; Preference = 'Stop' }
                @{ Lookup = 'owner'; Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Lookup = $Lookup; Preference = $Preference } {
                    param($Lookup, $Preference)
                    # One group. A refusal is written as a cmdlet writes it, so that a caller who
                    # silences it gets nothing back.
                    $script:Rows = @($script:Rows[1])
                    Mock Update-ADTestOwner { @{ Updated = @(); Failures = @() } }
                    $refusal = { Write-Error 'The server is busy' -Category ResourceUnavailable }
                    if ($Lookup -eq 'unit') { Mock Get-ADOrganizationalUnit $refusal }
                    if ($Lookup -eq 'group itself') { Mock Get-ADGroup $refusal }
                    if ($Lookup -eq 'owner') { Mock Get-ADUser $refusal }

                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-ADTestSecurityGroups -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                            ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    Should-NotInvoke New-ADGroup
                    $received[0].Errors | Should-BeCollection -Count 1
                    $received[0].Errors[0] | Should-BeLikeString 'Group creation error for *The server is busy'
                    $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestSecurityGroupNotCreated*'
                }
            }

            It 'creates a group whose owner is not seeded, names it, and counts no error' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { }

                    $runArgs = @{
                        PassThru = $true; Confirm = $false; ErrorAction = 'Continue'
                        WarningVariable = 'said'; WarningAction = 'SilentlyContinue'
                    }
                    $r = New-ADTestSecurityGroups @runArgs

                    @($r.OwnersNotFound) | Should-BeCollection @('Sales Management')
                    @($r.Errors) | Should-BeCollection @()
                    @($said) | Should-BeCollection -Count 1
                    "$($said[0])" | Should-BeLikeString "1 group(s) were created without*: Sales Management."
                }
            }
        }

        Context 'A lookup that fails while the groups are nested' {

            It 'keeps the result and the refused group when the <Side> is not read, under <Preference>' -ForEach @(
                @{ Side = 'child'; Group = 'ZZ-TEST-Sales Management'; Preference = 'Continue' }
                @{ Side = 'child'; Group = 'ZZ-TEST-Sales Management'; Preference = 'Stop' }
                @{ Side = 'parent'; Group = 'ZZ-TEST-Sales'; Preference = 'Continue' }
                @{ Side = 'parent'; Group = 'ZZ-TEST-Sales'; Preference = 'Stop' }
            ) {
                $case = @{ Side = $Side; Group = $Group; Preference = $Preference }
                InModuleScope TestEnvironment -Parameters $case {
                    param($Side, $Group, $Preference)
                    Mock New-ADGroup {
                        if ($Name -like '*Site Access') { throw 'The server is unwilling to process the request' }
                        $script:TestCreated.Add($Name)
                    }
                    # Once: the membership pass after it asks for the same groups.
                    $script:TestLostLookup = $Group
                    Mock Get-ADGroup {
                        $script:TestLostLookup = ''
                        throw 'Unable to contact the server'
                    } -ParameterFilter {
                        $script:TestLostLookup -and $script:TestCreated -contains $script:TestLostLookup -and
                        $script:TestCreated.Count -eq 2 -and $Filter -eq "Name -eq '$($script:TestLostLookup)'"
                    }
                    $runArgs = @{
                        PassThru = $true; Confirm = $false; ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'
                    }
                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        New-ADTestSecurityGroups @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    $received | Should-BeCollection -Count 2
                    $received[0].CreatedGroups | Should-Be 2
                    $received[0].GroupsNested | Should-Be 0
                    $received[0].MembersAdded | Should-Be 3
                    @($received[0].Errors | Where-Object {
                            $_ -like "Nesting skipped: $Side*could not be looked up: Unable to contact the server"
                        }) | Should-BeCollection -Count 1
                    $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestSecurityGroupNotCreated,*'
                }
            }
        }

        Context 'One group the domain refuses' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # The second of the three rows. The first and the third still have to be
                    # created, and the first still has to get its members.
                    Mock New-ADGroup {
                        if ($Name -like '*Sales Management') { throw 'The specified group already exists' }
                        $script:TestCreated.Add($Name)
                    }
                }
            }

            It 'creates the groups after it, adds the members and only then ends under -ErrorAction Stop' {
                InModuleScope TestEnvironment {
                    $received = [System.Collections.Generic.List[object]]::new()

                    {
                        New-ADTestSecurityGroups -PassThru -Confirm:$false -ErrorAction Stop -WarningAction SilentlyContinue |
                            ForEach-Object { $received.Add($_) }
                    } | Should-Throw -FullyQualifiedErrorId 'ADTestSecurityGroupNotCreated,New-ADTestSecurityGroups'

                    $script:TestCreated | Should-BeCollection -Count 2
                    @($script:TestCreated | Where-Object { $_ -like '*Site Access' }) | Should-BeCollection -Count 1
                    $received | Should-BeCollection -Count 1
                    $received[0].CreatedGroups | Should-Be 2
                    @($received[0].Errors | Where-Object { $_ -like 'Group creation error for Sales Management:*already exists*' }) |
                        Should-BeCollection -Count 1
                    $script:Added.Count | Should-BeGreaterThan 0
                }
            }

            It 'lets a failure further down the pipeline through as itself' {
                InModuleScope TestEnvironment {
                    $caught = $null
                    try {
                        New-ADTestSecurityGroups -PassThru -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>$null |
                            ForEach-Object { throw 'downstream broke' }
                    } catch {
                        $caught = $_
                    }

                    "$caught" | Should-Be 'downstream broke'
                    "$caught" | Should-NotBeLikeString '*Failed to create security groups*'
                }
            }

            It 'returns the result and then one error for the group under -ErrorAction Continue' {
                InModuleScope TestEnvironment {
                    $output = @(New-ADTestSecurityGroups -PassThru -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors | Should-BeCollection -Count 1
                    $errors[0].FullyQualifiedErrorId | Should-Be 'ADTestSecurityGroupNotCreated,New-ADTestSecurityGroups'
                    "$($errors[0])" | Should-BeLikeString 'Failed to create group Sales Management:*already exists'
                    $errors[0].TargetObject | Should-Be 'Sales Management'
                    $output[0].CreatedGroups | Should-Be 2
                    $output[0] -is [System.Management.Automation.ErrorRecord] | Should-BeFalse
                }
            }
        }
    }
}
