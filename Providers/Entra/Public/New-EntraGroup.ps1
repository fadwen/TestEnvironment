function New-EntraGroup {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded groups defined in Data\EntraGroups.csv, and their membership
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraGroup')]
    param(
        [Parameter()]
        [string[]]$GroupKey,

        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [switch]$SkipMembership,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraGroups')
    $nameByKey = @{}
    foreach ($definition in $definitions) {
        $nameByKey[$definition.Key] = '{0}{1}' -f $marker.Prefix, $definition.DisplayName
    }
    if ($Tier) { $definitions = @($definitions | Where-Object { $Tier -contains $_.Tier }) }
    if ($GroupKey) {
        $definitions = @($definitions | Where-Object { $GroupKey -contains $_.Key })
        $missing = @($GroupKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for group key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    Write-Verbose "Creating $($definitions.Count) group(s)"

    # Entra places no uniqueness constraint on a group's displayName, so re-running would
    # cheerfully create a second copy of every group - verified live, a re-run produced 103
    # duplicates. Users collide on their userPrincipalName, and are looked up as well so that a
    # re-run still tags and contains them.
    $existingByName = @{}
    $listArgs = @{ Type = 'Groups'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
    try {
        foreach ($group in @(Get-EntraSeededObject @listArgs)) {
            $existingByName[$group.displayName] = $group
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if ($existingByName.Count -gt 0) {
        Write-Verbose "$($existingByName.Count) seeded group(s) already exist and will be reused"
    }

    # Written once the result is out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with objects in the tenant and no result that names them.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # --- Phase 1: create ---------------------------------------------------------------
    $createRequests = [System.Collections.Generic.List[object]]::new()
    $definitionByKey = @{}
    $idByKey = @{}

    foreach ($definition in $definitions) {
        $displayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName
        $definitionByKey[$definition.Key] = $definition

        if ($existingByName.ContainsKey($displayName)) {
            Write-Verbose "Group '$displayName' already exists; reusing it"
            $idByKey[$definition.Key] = $existingByName[$displayName].id
            continue
        }

        # Validated before the switch rather than in a default branch. 'continue' inside a
        # PowerShell switch breaks out of the SWITCH, not the enclosing foreach, so rejecting
        # an unsupported kind from a default case falls straight through and creates it anyway.
        if ($definition.GroupKind -notin @('Security', 'Unified')) {
            $errorArgs = @{
                Message = ("Group '$($definition.Key)' declares GroupKind '$($definition.GroupKind)', which " +
                    'Graph cannot create. Only Security and Unified are possible; distribution lists and ' +
                    'mail-enabled security groups require Exchange Online PowerShell.')
                ErrorId = 'EntraGroupKindNotSupported'
                Category = [System.Management.Automation.ErrorCategory]::InvalidData
                TargetObject = $definition.Key
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        $body = @{
            displayName = $displayName
            # Not decoration. This carries the seed tag, and teardown requires both it and the
            # name prefix before it will delete a group found outside the container.
            description = $marker.Description
            mailNickname = ('{0}{1}' -f $marker.Prefix, $definition.Key) -replace '[^A-Za-z0-9]', ''
        }

        switch ($definition.GroupKind) {
            'Unified' {
                $body.groupTypes = @('Unified')
                $body.mailEnabled = $true
                $body.securityEnabled = $false
            }
            'Security' {
                $body.groupTypes = @()
                $body.mailEnabled = $false
                $body.securityEnabled = $true
            }
        }

        if ($definition.MembershipType -eq 'Dynamic') {
            if (-not $definition.MembershipRule) {
                $errorArgs = @{
                    Message = "Group '$($definition.Key)' is marked Dynamic but carries no MembershipRule."
                    ErrorId = 'EntraGroupRuleMissing'
                    Category = [System.Management.Automation.ErrorCategory]::InvalidData
                    TargetObject = $definition.Key
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }

            # DynamicMembership is added to whatever groupTypes the flavour already needs, not
            # substituted for it: a dynamic Microsoft 365 group is both.
            $body.groupTypes = @($body.groupTypes + 'DynamicMembership')

            $rule = $definition.MembershipRule.Replace('{Prefix}', $marker.Prefix)
            if ($rule -notlike "*$($marker.Prefix)*") {
                $errorArgs = @{
                    Message = ("Dynamic group '$($definition.Key)' has a membership rule that does not scope " +
                        'itself to the seed prefix, so it would match objects this module did not create. ' +
                        "Refusing to create it. Rule: $rule")
                    ErrorId = 'EntraGroupRuleNotScoped'
                    Category = [System.Management.Automation.ErrorCategory]::InvalidData
                    TargetObject = $definition.Key
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }

            $body.membershipRule = $rule
            $body.membershipRuleProcessingState = 'On'
        }

        if ([bool]::Parse($definition.IsAssignableToRole)) {
            # Immutable after creation, and it changes how the group is protected: only
            # Privileged Role Administrators can manage it afterwards.
            $body.isAssignableToRole = $true
        }

        if (-not $PSCmdlet.ShouldProcess($displayName, 'Create group')) { continue }

        $createRequests.Add([PSCustomObject]@{
                Reference = $definition.Key
                Method = 'POST'
                Url = '/groups'
                Body = $body
            })
    }

    if ($createRequests.Count -gt 0) {
        $batchArgs = @{
            Request = $createRequests.ToArray()
            Connection = $connection
            Activity = 'Seeding groups'
            ShowProgress = $ShowProgress
        }
        $createResults = @(Invoke-EntraBatch @batchArgs)

        $newCount = 0
        foreach ($result in $createResults) {
            if ($result.Success -and $result.Body.id) {
                $idByKey[$result.Reference] = $result.Body.id; $newCount++
            } else {
                $errorArgs = @{
                    Message = "Could not create group '$($result.Reference)': $($result.Error)"
                    ErrorId = 'EntraGroupNotCreated'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $result.Reference
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        }
        Write-Verbose "Created $newCount of $($createRequests.Count) new group(s)"
    }

    # --- Phase 2: membership -----------------------------------------------------------
    if (-not $SkipMembership -and $idByKey.Count -gt 0) {
        # Users are resolved once for the whole step rather than per group. At this volume the
        # same person appears in a dozen groups, and a lookup each would dominate the phase.
        $userIdByKey = @{}
        $usersAreKnown = $true
        try {
            $userArgs = @{ Type = 'Users'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
            foreach ($user in @(Get-EntraSeededObject @userArgs)) {
                $upn = $user.userPrincipalName
                if ($upn -match "^$([regex]::Escape($marker.Prefix))(?<key>.+?)@") {
                    $userIdByKey[$Matches['key']] = $user.id
                }
            }
            Write-Verbose "Resolved $($userIdByKey.Count) seeded user(s) for membership"
        } catch {
            # The groups inside groups need no user, and the groups still go into their unit.
            $usersAreKnown = $false
            $errorArgs = @{
                Message = ('The seeded users could not be listed, so no user was added to a group: ' +
                    (Get-TestErrorMessage -ErrorRecord $_))
                ErrorId = 'EntraGroupUserLookupFailed'
                Category = [System.Management.Automation.ErrorCategory]::ReadError
                TargetObject = 'Users'
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
        }

        $memberRequests = [System.Collections.Generic.List[object]]::new()
        $missingMembers = [System.Collections.Generic.List[string]]::new()

        foreach ($key in $idByKey.Keys) {
            $definition = $definitionByKey[$key]

            # Entra owns the membership of a dynamic group. Adding a member by hand is
            # rejected, and would be overwritten by the next evaluation if it were not.
            if ($definition.MembershipType -eq 'Dynamic') { continue }

            $memberIds = @(
                foreach ($member in ($definition.Members -split ';' | Where-Object { $_ -and $usersAreKnown })) {
                    $trimmed = $member.Trim()
                    if ($userIdByKey.ContainsKey($trimmed)) {
                        $userIdByKey[$trimmed]
                    } else {
                        $missingMembers.Add("$trimmed in $key")
                    }
                }
                foreach ($member in ($definition.MemberGroups -split ';' | Where-Object { $_ })) {
                    $trimmed = $member.Trim()
                    if ($idByKey.ContainsKey($trimmed)) {
                        $idByKey[$trimmed]
                    } elseif ($definitionByKey.ContainsKey($trimmed) -or -not $nameByKey.ContainsKey($trimmed)) {
                        $missingMembers.Add("$trimmed in $key")
                    } elseif ($existingByName.ContainsKey($nameByKey[$trimmed])) {
                        # Not selected by -Tier or -GroupKey, and there from an earlier run.
                        $existingByName[$nameByKey[$trimmed]].id
                    } else {
                        Write-Verbose "Group '$trimmed' is not selected and does not exist; '$key' goes without it"
                    }
                }
            )

            foreach ($memberId in $memberIds) {
                $memberRequests.Add([PSCustomObject]@{
                        Reference = "$key/$memberId"
                        Method = 'POST'
                        Url = "/groups/$($idByKey[$key])/members/`$ref"
                        Body = @{ '@odata.id' = "$($connection.GraphBaseUri)/v1.0/directoryObjects/$memberId" }
                    })
            }
        }

        if ($missingMembers.Count -gt 0) {
            $shown = @($missingMembers | Select-Object -First 3) -join "', '"
            $more = ''
            if ($missingMembers.Count -gt 3) { $more = " and $($missingMembers.Count - 3) more" }
            $missingArgs = @{
                ErrorList = $passOn
                Message = ("$($missingMembers.Count) group member(s) in the seed data do not exist and were not " +
                    "added: '$shown'$more.")
                ErrorId = 'EntraGroupMemberNotFound'
                TargetObject = $missingMembers.ToArray()
            }
            Add-EntraMissingReference @missingArgs
        }

        # Asked here as well as at creation, because a group reused from an earlier run was never
        # asked about, and its memberships are written all the same.
        $memberTarget = '{0} group(s)' -f @($memberRequests | ForEach-Object { $_.Reference.Split('/')[0] } |
                Sort-Object -Unique).Count
        if ($memberRequests.Count -gt 0 -and
            $PSCmdlet.ShouldProcess($memberTarget, "Add $($memberRequests.Count) membership(s)")) {
            Write-Verbose "Adding $($memberRequests.Count) group membership(s)"
            $batchArgs = @{
                Request = $memberRequests.ToArray()
                Connection = $connection
                RetryOnNotFound = $true
                Activity = 'Adding group members'
                ShowProgress = $ShowProgress
            }
            $memberResults = @(Invoke-EntraBatch @batchArgs)

            $duplicate = 'already exist|added object references already exist|A conflicting object'
            $failed = @($memberResults | Where-Object { -not $_.Success -and $_.Error -notmatch $duplicate })
            if ($failed.Count -gt 0) {
                $errorArgs = @{
                    Message = ("$($failed.Count) group membership(s) could not be added. " +
                        "First error: $($failed[0].Error)")
                    ErrorId = 'EntraGroupMembershipNotAdded'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = @($failed.Reference)
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        }
    }

    # --- Phase 3: containment ----------------------------------------------------------
    if ($idByKey.Count -gt 0) {
        try {
            $containmentArgs = @{
                Type = 'Groups'
                ObjectId = @($idByKey.Values)
                What = 'groups'
                Connection = $connection
                ShowProgress = $ShowProgress
            }
            Add-EntraSeedContainment @containmentArgs
        } catch {
            $passOn.Add($_)
        }
    }

    Write-TestProgress -Activity 'Seeding groups' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) {
        foreach ($key in $idByKey.Keys) {
            $definition = $definitionByKey[$key]
            [PSCustomObject]@{
                PSTypeName = 'EntraGroup'
                Key = $key
                Id = $idByKey[$key]
                DisplayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName
                GroupKind = $definition.GroupKind
                MembershipType = $definition.MembershipType
                MembershipRule = $definition.MembershipRule
                RoleAssignable = [bool]::Parse($definition.IsAssignableToRole)
                Tier = $definition.Tier
                Purpose = $definition.Purpose
            }
        }
    }
    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
