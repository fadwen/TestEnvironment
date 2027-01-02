function New-ADTestSecurityGroups {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates Active Directory test security groups from CSV data
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Exported name; renaming it would break callers.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestSecurityGroupsResult')]
    param(
        [switch]$SkipMemberAssignment,

        [switch]$PassThru
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestSecurityGroups - CorrelationId: $correlationId"

        # Get data paths
        $dataPath = Get-ADTestDataPath
        $groupsCSV = Join-Path -Path $dataPath -ChildPath "ADSecurityGroups.csv"

        # Verify prerequisites
        if (-not (Test-Path -LiteralPath $groupsCSV)) {
            throw "ADSecurityGroups.csv not found at: $groupsCSV"
        }

        # Get domain information
        $domain = Get-ADTestDomain

        # Every lookup by name in this step is scoped here. A seeded group is found, nested
        # and owned only within the seed's own tree, so an object elsewhere in the domain that
        # shares a name is never read as ours.
        $seedRoot = "OU=$($script:ADTestRootName),$($domain.DomainDN)"
        $seedPrefix = (Get-ADTestSeedMarker).Prefix

        # Counters
        $groupsCreated = 0
        $groupsSkipped = 0
        $membersAdded = 0
        $groupsNested = 0
        $errors = [System.Collections.Generic.List[string]]::new()
        $ownersNotFound = [System.Collections.Generic.List[string]]::new()

        # Job tracking for batch processing
    }

    process {
        # The error for each group that could not be created, written once the step has done
        # the rest of its work and returned its result. Written where it happened, it ended the
        # step at the first such group for a caller whose preference is Stop, before the error
        # was recorded and before any group after it, or any membership, was created.
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        $results = $null
        try {
            Write-TestMessage -Message "Creating Active Directory Test Security Groups" -Type Header
            Write-TestMessage -Message "Loading security group data from CSV..." -Type Info

            # Import group data
            $groups = @(Import-Csv -LiteralPath $groupsCSV)
            Write-Verbose "Loaded $($groups.Count) groups from CSV"

            $totalGroups = $groups.Count
            $currentGroup = 0

            Write-TestMessage -Message "Processing $totalGroups security groups..." -Type Info

            # A group that exists is skipped below, also when its owner was deleted and made again.
            $ownerRows = @(foreach ($group in $groups) {
                    [PSCustomObject]@{
                        Label = $group.GroupName
                        Name = '{0}{1}' -f $seedPrefix, $group.GroupName
                        Owner = $group.ManagedBy
                    }
                })
            $ownerUpdate = Update-ADTestOwner -Row $ownerRows -ObjectClass group -Container Groups
            foreach ($failure in $ownerUpdate.Failures) {
                $errors.Add($failure.Exception.Message)
                $passOn.Add($failure)
            }

            # The rows that are in Errors already, and the ones that the caller declined to create. The
            # passes after this one leave them out, or one cause would be reported again for each nesting
            # and membership of the group.
            $notMade = [System.Collections.Generic.HashSet[string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase)
            foreach ($group in $groups) {
                $currentGroup++
                $percentComplete = ($currentGroup / $totalGroups) * 80  # Reserve 20% for member assignment

                $progressParams = @{
                    Activity = 'Creating Security Groups'
                    Status = "Processing $($group.GroupName)"
                    PercentComplete = $percentComplete
                }
                Write-Progress @progressParams

                try {
                    # Skip if group already exists. A lookup that failed costs the row and is no answer.
                    $groupFilter = "Name -eq '$((Get-ADTestSeedMarker).Prefix)$($group.GroupName)'"
                    $adGroupArgs = @{
                        Filter = $groupFilter
                        SearchBase = $seedRoot
                        ErrorAction = 'Stop'
                    }
                    $existingGroup = $null
                    try {
                        $existingGroup = Get-ADGroup @adGroupArgs
                    } catch {
                        if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                    }
                    if ($existingGroup) {
                        Write-Verbose "Group $($group.GroupName) already exists, skipping"
                        $groupsSkipped++
                        continue
                    }

                    # Determine OU path based on category
                    $ouPath = switch ($group.Category) {
                        'Administrative' { "OU=Administrative,OU=Groups,$seedRoot" }
                        'Access Control' { "OU=Resource,OU=Groups,$seedRoot" }
                        'Departmental' { "OU=Department,OU=Groups,$seedRoot" }
                        'Device Access' { "OU=Device,OU=Groups,$seedRoot" }
                        'Application Access' { "OU=Resource,OU=Groups,$seedRoot" }
                        'Employment Type' { "OU=Role,OU=Groups,$seedRoot" }
                        'Geographic' { "OU=Location,OU=Groups,$seedRoot" }
                        'Management Level' { "OU=Role,OU=Groups,$seedRoot" }
                        'Organizational' { "OU=Role,OU=Groups,$seedRoot" }
                        'Physical Access' { "OU=Resource,OU=Groups,$seedRoot" }
                        'Resource Access' { "OU=Resource,OU=Groups,$seedRoot" }
                        default { "OU=Groups,$seedRoot" }
                    }

                    # Verify OU exists, skip group creation if not found
                    try {
                        Get-ADOrganizationalUnit -Identity $ouPath -ErrorAction Stop | Out-Null
                    } catch {
                        if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                        # A preview of a domain that has no seed yet has no unit either.
                        if (-not $WhatIfPreference) {
                            $message = ("OU not found: $ouPath. Skipping group creation for " +
                                "$($group.GroupName). Please ensure OU structure is created first.")
                            Add-TestStepFailure -ErrorList $errors -Message $message
                            $null = $notMade.Add($group.GroupName)
                            continue
                        }
                    }

                    # Map group scope
                    $groupScope = switch ($group.GroupScope) {
                        'DomainLocal' { 'DomainLocal' }
                        'Global' { 'Global' }
                        'Universal' { 'Universal' }
                        default { 'Global' }
                    }

                    # The seed prefix and the shared description tag. Groups take the prefix on
                    # both the name and the account name: a group's sAMAccountName is not capped
                    # at 20 the way a user's or a computer's is, verified against a live domain
                    # at 33 characters.
                    $seed = Get-ADTestSeedMarker
                    $prefixedName = '{0}{1}' -f $seed.Prefix, $group.GroupName

                    $groupParams = @{
                        Name = $prefixedName
                        SamAccountName = $prefixedName
                        GroupCategory = 'Security'
                        GroupScope = $groupScope
                        Path = $ouPath

                        # Description stays exactly what the CSV says. The seed tag lives in
                        # adminDescription instead - see the OtherAttributes note below.
                        Description = $group.Description
                        OtherAttributes = @{ adminDescription = $seed.Tag }
                    }

                    # mail and info, where the CSV supplies them. The Mail column carries the
                    # local part only and the domain is appended here - the same convention
                    # New-ADTestUser already uses, which keeps the shipped data free of any
                    # particular organisation's domain name.
                    # Added to the hashtable already holding adminDescription rather than
                    # replacing it. Assigning a fresh one here is what silently dropped the seed
                    # tag from the 59 groups whose CSV row supplies a Mail or Info value - they
                    # were created, correctly named and untagged, and only a per-class count
                    # showed it.
                    if ($group.Mail) {
                        $groupParams['OtherAttributes']['mail'] = "$($group.Mail)@$($domain.DNSName)"
                    }
                    if ($group.Info) {
                        $groupParams['OtherAttributes']['info'] = $group.Info
                    }

                    # ManagedBy holds a display name; the directory stores a distinguished
                    # name. New-ADEnvironment creates users before groups, so the owner
                    # exists by the time this runs. A leading CN= is tolerated because the
                    # sibling CSVs write owners that way. The search is scoped to the seed
                    # OU, so a real account of the same name is never made a seeded group's
                    # owner. One who is not seeded is no error, because -Tier Core leaves owners
                    # out on purpose. A lookup that failed is: the group is not created, so the
                    # next run makes it with its owner.
                    $hasOwner = $true
                    if ($group.ManagedBy) {
                        $ownerName = $group.ManagedBy -replace '^CN=', ''
                        $ownerFilter = "Name -eq '$($ownerName.Replace("'", "''"))'"
                        $adUserArgs = @{
                            Filter = $ownerFilter
                            SearchBase = $seedRoot
                            ErrorAction = 'Stop'
                        }
                        $owner = $null
                        try {
                            $owner = Get-ADUser @adUserArgs
                        } catch {
                            if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                        }

                        if ($owner) {
                            $groupParams['ManagedBy'] = $owner.DistinguishedName
                        } else {
                            $hasOwner = $false
                        }
                    }

                    # Create security group
                    if ($PSCmdlet.ShouldProcess($group.GroupName, "Create AD Security Group")) {
                        Write-Verbose "Creating security group: $($group.GroupName) in $ouPath"
                        New-ADGroup @groupParams
                        $groupsCreated++
                        if (-not $hasOwner) { $ownersNotFound.Add($group.GroupName) }
                    } else {
                        $wouldCreate = 'Would create security group: ' +
                        "$($group.GroupName) in $ouPath"
                        Write-TestInformation $wouldCreate -ForegroundColor Green
                        if (-not $WhatIfPreference) { $null = $notMade.Add($group.GroupName) }
                    }
                } catch {
                    $null = $notMade.Add($group.GroupName)
                    $errors.Add("Group creation error for $($group.GroupName): $($_.Exception.Message)")
                    $notCreated = [System.InvalidOperationException]::new(
                        "Failed to create group $($group.GroupName): $($_.Exception.Message)", $_.Exception)
                    $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                            $notCreated, 'ADTestSecurityGroupNotCreated',
                            $_.CategoryInfo.Category, $group.GroupName))
                }
            }

            # A group by its name in the file, with the names of its members in a set that compares them
            # as written: two seeded people can differ in nothing but how an accent is composed, which
            # -contains takes for one. The directory name carries the prefix:
            # comparing the bare name reported all 38 nestings as "child not found" while the groups were
            # sitting right there. A unit that is not there holds no group, as in a preview of a domain
            # without a seed; any other failure is the caller's to report.
            $findGroup = {
                param([string]$Name)
                $adGroupArgs = @{
                    Filter = "Name -eq '$($seedPrefix)$($Name.Replace("'", "''"))'"
                    SearchBase = $seedRoot
                    Properties = 'member'
                    ErrorAction = 'Stop'
                }
                $found = $null
                try {
                    $found = Get-ADGroup @adGroupArgs
                } catch {
                    if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                }
                if ($found) {
                    @{
                        DistinguishedName = $found.DistinguishedName
                        Member = [System.Collections.Generic.HashSet[string]]::new(
                            [string[]]@($found.member | Where-Object { $_ }),
                            [System.StringComparer]::OrdinalIgnoreCase)
                    }
                }
            }

            # Second pass: group-into-group nesting from the MemberOfGroup column.
            #
            # Deliberately after the whole creation loop, because a group can be nested into
            # one that appears later in the file. Sequential rather than batched: it is a few
            # dozen writes, so it does not need the job machinery the user membership below
            # does, and keeping it in-process makes a nesting failure easy to attribute.
            #
            # Scope rules are the CSV's responsibility - Global may nest into any scope,
            # Universal into Universal or DomainLocal, DomainLocal into DomainLocal only. An
            # illegal pairing surfaces here as a per-row error rather than stopping the run.
            #
            # Each nesting that is not there yet is asked about, also in a preview. A preview of a domain
            # without a seed has neither group, and the pair of names is then all there is to say.
            if (-not $SkipMemberAssignment) {
                $nestingRow = @($groups | Where-Object {
                        $_.MemberOfGroup -and -not $notMade.Contains($_.GroupName) })

                if ($nestingRow.Count -gt 0) {
                    $nestingMessage = "Nesting $($nestingRow.Count) group(s) into their " +
                    'parent groups...'
                    Write-TestMessage -Message $nestingMessage -Type Info

                    foreach ($row in $nestingRow) {
                        # A lookup that fails costs its own row. Outside a try it ended the step, and
                        # with it went the result and every error kept so far.
                        try {
                            $child = & $findGroup $row.GroupName
                        } catch {
                            $errors.Add(("Nesting skipped: child '$($row.GroupName)' could not be " +
                                    "looked up: $($_.Exception.Message)"))
                            continue
                        }

                        if (-not $child -and -not $WhatIfPreference) {
                            $errors.Add("Nesting skipped: child '$($row.GroupName)' not found")
                            continue
                        }

                        foreach ($parentName in ($row.MemberOfGroup -split ';')) {
                            $parentName = $parentName.Trim()

                            if (-not $parentName -or $notMade.Contains($parentName)) {
                                continue
                            }

                            try {
                                $parent = & $findGroup $parentName
                            } catch {
                                $errors.Add(("Nesting skipped: parent '$parentName' of " +
                                        "'$($row.GroupName)' could not be looked up: $($_.Exception.Message)"))
                                continue
                            }

                            if (-not $parent -and -not $WhatIfPreference) {
                                $nestingError = ("Nesting skipped: parent '$parentName' " +
                                    "not found for '$($row.GroupName)'")
                                $errors.Add($nestingError)
                                continue
                            }

                            if ($child -and $parent -and $parent.Member.Contains($child.DistinguishedName)) {
                                continue
                            }
                            if (-not $PSCmdlet.ShouldProcess($parentName, "Nest the group '$($row.GroupName)'")) {
                                continue
                            }

                            try {
                                $memberArgs = @{
                                    Identity = $parent.DistinguishedName
                                    Members = $child.DistinguishedName
                                    ErrorAction = 'Stop'
                                }
                                Add-ADGroupMember @memberArgs
                                $groupsNested++
                            } catch {
                                if ($_.Exception.Message -notlike '*already a member*') {
                                    $nestingError = ("Nesting error: '$($row.GroupName)' " +
                                        "into '$parentName': $($_.Exception.Message)")
                                    $errors.Add($nestingError)
                                }
                            }
                        }
                    }

                    if (-not $WhatIfPreference) {
                        Write-TestMessage -Message "Group nesting completed" -Type Success
                    }
                }
            }

            # Third pass: membership, one rule per row, resolved inside the seed OU.
            #
            # The rules live in the CSV (MemberFilter, MemberSource, MemberLimit) and are read by
            # Resolve-ADTestGroupMember, so adding a group is a data change and the rules can be
            # unit-tested. They used to be a regex switch on group names inside a background
            # job, searching the whole domain, which is how twelve real accounts came to be in
            # seeded groups and how a group matching two rules counted its members twice.
            #
            # Each group is asked about once, with the number of members it lacks. In a preview the people
            # may not be there yet, and then the rule is named, because it is what decides.
            if (-not $SkipMemberAssignment) {
                $groupsForMembership = @($groups | Where-Object {
                        [bool]::Parse($_.AutoAssignment) -and -not $notMade.Contains($_.GroupName) })

                if ($groupsForMembership.Count -gt 0) {
                    $testMessageArgs = @{
                        Message = "Processing membership for $($groupsForMembership.Count) groups..."
                        Type = 'Info'
                    }
                    Write-TestMessage @testMessageArgs
                    $index = 0

                    foreach ($group in $groupsForMembership) {
                        $index++
                        $progressArgs = @{
                            Activity = 'Creating Security Groups'
                            Status = "Membership: $($group.GroupName)"
                            PercentComplete = (85 + (($index / $groupsForMembership.Count) * 15))
                        }
                        Write-Progress @progressArgs

                        try {
                            $adGroup = & $findGroup $group.GroupName
                            if (-not $adGroup -and -not $WhatIfPreference) {
                                $errors.Add("Group not found: $($group.GroupName)")
                                continue
                            }

                            try {
                                $members = @(Resolve-ADTestGroupMember -Rule $group -SeedRoot $seedRoot)
                            } catch {
                                # A preview of a domain that has no seed yet has no unit to search either.
                                if (-not $WhatIfPreference -or -not (Test-ADTestNotFoundError -ErrorRecord $_)) {
                                    throw
                                }
                                $members = @()
                            }

                            if ($members.Count -gt 0) {
                                $missing = @($members | Where-Object {
                                        -not $adGroup -or -not $adGroup.Member.Contains($_.DistinguishedName) })
                                if ($missing.Count -eq 0) { continue }
                                $members = $missing
                                $question = "Add $($members.Count) member(s)"
                            } elseif ($WhatIfPreference) {
                                $question = "Add the members that its rule finds: $($group.MemberFilter)"
                                if ($group.MemberSource -eq 'DeviceOwner') {
                                    $question = ('Add the owners of the devices that its rule finds: ' +
                                        $group.MemberFilter)
                                }
                                if ($group.MemberLimit) { $question += " (at most $($group.MemberLimit))" }
                            } else {
                                continue
                            }
                            if (-not $PSCmdlet.ShouldProcess($group.GroupName, $question)) { continue }

                            try {
                                $adGroupMemberArgs = @{
                                    Identity = $adGroup.DistinguishedName
                                    Members = @($members.DistinguishedName)
                                    ErrorAction = 'Stop'
                                }
                                Add-ADGroupMember @adGroupMemberArgs
                                $membersAdded += $members.Count
                            } catch {
                                # One refused member fails the whole batch, so fall back to one at a
                                # time. A member the group already holds is neither an error nor an
                                # addition.
                                Write-Verbose ("Batch add to $($group.GroupName) failed " +
                                    "($($_.Exception.Message)); adding one at a time")
                                foreach ($member in $members) {
                                    try {
                                        $adGroupMemberArgs = @{
                                            Identity = $adGroup.DistinguishedName
                                            Members = $member.DistinguishedName
                                            ErrorAction = 'Stop'
                                        }
                                        Add-ADGroupMember @adGroupMemberArgs
                                        $membersAdded++
                                    } catch {
                                        if ($_.Exception.Message -notlike '*already a member*') {
                                            $errors.Add(("Failed to add $($member.SamAccountName) to " +
                                                    "$($group.GroupName): $($_.Exception.Message)"))
                                        }
                                    }
                                }
                            }
                        } catch {
                            $errors.Add("Membership error for $($group.GroupName): $($_.Exception.Message)")
                        }
                    }

                    if (-not $WhatIfPreference) {
                        Write-TestMessage -Message "Membership assignment completed" -Type Success
                    }
                }
            }

            Write-Progress -Activity "Creating Security Groups" -Status "Complete" -PercentComplete 100 -Completed

            if ($ownersNotFound.Count -gt 0) {
                Write-ADTestOwnerWarning -Name $ownersNotFound.ToArray() -What 'group'
            }

            # Create summary
            $results = @{
                PSTypeName = 'ADTestSecurityGroupsResult'
                CorrelationId = $correlationId
                TotalGroups = $totalGroups
                CreatedGroups = $groupsCreated
                SkippedGroups = $groupsSkipped
                OwnersUpdated = @($ownerUpdate.Updated).Count
                OwnersNotFound = $ownersNotFound.ToArray()
                MembersAdded = if ($SkipMemberAssignment) { 0 } else { $membersAdded }
                GroupsNested = if ($SkipMemberAssignment) { 0 } else { $groupsNested }
                Errors = $errors.ToArray()
            }

            # Display summary
            Write-TestMessage -Message "Security Group Creation Summary" -Type Success
            Write-TestInformation "  Groups Created: $($results.CreatedGroups)" -ForegroundColor Green
            Write-TestInformation "  Groups Skipped: $($results.SkippedGroups)" -ForegroundColor Yellow
            if ($results.OwnersUpdated -gt 0) {
                Write-TestInformation "  Owners Updated: $($results.OwnersUpdated)" -ForegroundColor Green
            }
            if (-not $SkipMemberAssignment) {
                Write-TestInformation "  Members Added: $($results.MembersAdded)" -ForegroundColor Green
                Write-TestInformation "  Groups Nested: $($results.GroupsNested)" -ForegroundColor Green
            }

            if ($results.Errors.Count -gt 0) {
                Write-TestInformation "  Errors: $($results.Errors.Count)" -ForegroundColor Red
                $results.Errors | ForEach-Object { Write-TestInformation "    - $_" -ForegroundColor Red }
            }

        } catch {
            Write-Error "Failed to create security groups: $($_.Exception.Message)" -ErrorAction Stop
        }

        # The result, after the try: written inside it, an error from a command further down
        # the caller's pipeline would arrive in the catch above and be reported as this step's
        # failure, and the errors below would never be written.
        if ($PassThru -and $null -ne $results) {
            [PSCustomObject]$results
        }

        # After the try, so that an error a caller turns into a terminating one is this one and
        # not a second from the catch above, and after the result is written.
        foreach ($record in $passOn) {
            $PSCmdlet.WriteError($record)
        }
    }

    end {
        Write-Verbose "Completed New-ADTestSecurityGroups - CorrelationId: $correlationId"
    }
}
