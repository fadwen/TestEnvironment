function Test-EntraEnvironment {
    <#
    .SYNOPSIS
        Verifies that the seeded Entra tenant matches the seed data
    .DESCRIPTION
        Reads the users, groups, devices and applications the module owns in the connected tenant,
        the same way teardown finds them, and compares them with the seed files: every seeded UPN,
        group and application name should be present, nothing the module owns should be
        there that the data does not describe, every user's display name should match the data by
        codepoint, every member a group row lists should be in that group, and every guest who is there
        should be in the groups its row names.

        Names are compared ordinally, not with -eq, because a decomposed and a precomposed name are
        equal to -eq and different on the wire; a name that came back mangled is the fault this
        exists to catch. UPNs are compared case-insensitively because the directory folds them.

        An object that was deleted and that Entra still lists is not counted, so it is named as missing.

        The manager of a user is judged against the one the data names. A user who is missing has none,
        and neither has one whose manager was deleted, so both are named and one repair puts them back.

        Devices are judged only on what should not be there: Graph creates a device only for
        Microsoft's own applications, so the seed cannot create one and a missing device is not
        a fault. A seeded device the data does not describe still fails the check.

        The directory extensions are compared with the data by name. Of their values, those the seed
        writes to every user, every guest and every group are judged, and those it writes to the first
        users of the data, for having one: a user or group without one is named, a missing one
        included, as long as the attribute itself exists. A guest is judged when it is found, and named
        by the UPN that Entra gave it.

        Guests are counted rather than named, because an invited guest's UPN is minted by Entra. Their
        memberships are judged for the guests that are found, and a guest is matched with its row by the
        key in the UPN. Memberships are judged on what is missing only: a dynamic group owns its own membership.
        A group whose members cannot be read is not judged, for the guests in it either, and a warning gives
        the reason. A check then fails for what the other groups lack, and is Unread when they lack nothing.
        A 404 is no such refusal: a copy of the directory that is behind does not have the group yet, so its
        members count as missing and Test-TestEnvironment -Wait reads them again.

        Service principals, named locations, Conditional Access policies, administrative units,
        authentication strengths, directory roles and role eligibilities are counted and reported
        without a verdict: how many of them a seed can create depends on the tenant's licence, and
        a tenant without P2 or Governance is not a fault of the seed. A type that could not be read has a check
        of the kind Unread, with a warning that gives the reason, and takes no part in the verdict.
    .PARAMETER SkipMembership
        Do not read group memberships, which costs one batched request per seeded group
    .PARAMETER Quiet
        Return the result without writing to the console
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentVerification. Passed is $true when every check passed.
    .EXAMPLE
        Test-EntraEnvironment

        Prints one line per check and returns the result.
    .EXAMPLE
        (Test-EntraEnvironment -Quiet).Checks | Where-Object { $_.Passed -eq $false }

        Lists only the checks that failed, with their missing and unexpected names.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironmentVerification')]
    param(
        [Parameter()]
        [switch]$SkipMembership,

        [Parameter()]
        [switch]$Quiet
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection
    $checks = [System.Collections.Generic.List[object]]::new()

    $prefixed = { param($name) '{0}{1}' -f $marker.Prefix, $name }
    $upnOf = { param($key) '{0}{1}@{2}' -f $marker.Prefix, $key, $marker.UpnSuffix }

    # --- Applications and directory extensions ---------------------------------------------
    # Read first, because Graph returns the value of an extension only to a request that names it,
    # and its name holds the id of the application that owns it.
    $applicationRows = @(Get-EntraSeedData -Name EntraApplications)
    $extensionRows = @(Get-EntraSeedData -Name EntraDirectoryExtensions)
    $applications = @(Get-EntraSeededObject -Type Applications -SkipDeleted -Connection $connection)
    $schemaName = & $prefixed 'Schema'
    $schemaApp = $applications |
        Where-Object { [string]::Equals([string]$_.displayName, $schemaName, [StringComparison]::Ordinal) } |
        Select-Object -First 1
    $foundExtensions = @()
    $extensionPrefix = ''
    if ($schemaApp) {
        $extensionPrefix = 'extension_{0}_' -f ([string]$schemaApp.appId).Replace('-', '')
        $properties = @()
        try {
            $propertyArgs = @{ ApplicationId = $schemaApp.id; Connection = $connection; ErrorAction = 'Stop' }
            $properties = @(Get-EntraExtensionProperty @propertyArgs)
        } catch {
            # An application that was just created can be in the listing and not yet in the copy that is
            # asked here. It has no extensions then. After any other error nobody knows what it has.
            if (-not (Test-EntraNotFoundError -ErrorRecord $_)) { $PSCmdlet.ThrowTerminatingError($_) }
            Write-Verbose "The schema application '$schemaName' is listed and could not be found"
        }
        $foundExtensions = @(
            $properties | ForEach-Object { [string]$_.name } |
                Where-Object { $_.StartsWith($extensionPrefix, [StringComparison]::OrdinalIgnoreCase) } |
                ForEach-Object { $_.Substring($extensionPrefix.Length) })
    }
    # The values judged are those of the attributes the seed writes to every user and to every group, and
    # to the first users of the data, as far as the attribute exists. One that does not is named by its
    # own check, and naming it once more for each object would bury the rest. No device is judged,
    # because the seed creates none.
    $judgedNamesOf = {
        param($Target, $AppliesTo)
        $extensionRows | Where-Object {
            $_.AppliesTo -eq $AppliesTo -and $_.TargetObject -eq $Target -and $foundExtensions -ccontains $_.Name
        } | ForEach-Object { [string]$_.Name }
    }
    $userExtensions = @(& $judgedNamesOf 'User' 'all')
    $coreExtensions = @(& $judgedNamesOf 'User' 'core')
    $groupExtensions = @(& $judgedNamesOf 'Group' 'all')
    $fullNameOf = { param($name) '{0}{1}' -f $extensionPrefix, $name }

    # --- Users -----------------------------------------------------------------------------
    $userRows = @(Get-EntraSeedData -Name EntraUsers)
    $guestRows = @(Get-EntraSeedData -Name EntraGuestUsers)
    $userProperty = @(@($userExtensions) + @($coreExtensions) | ForEach-Object { & $fullNameOf $_ })
    $allUsers = @(Get-EntraSeededObject -Type Users -SkipDeleted -Property $userProperty -Connection $connection)
    # One guest is a member of the tenant by its type and one has an ordinary UPN.
    $members = @($allUsers | Where-Object { -not (Test-EntraExternalUser -User $_) })
    $guests = @($allUsers | Where-Object { Test-EntraExternalUser -User $_ })

    $expected = @($userRows | ForEach-Object { & $upnOf $_.Key })
    $found = @($members | ForEach-Object { [string]$_.userPrincipalName })
    $checks.Add((New-TestEnvironmentCheck -Name 'Users' -Expected $expected -Found $found -IgnoreCase))

    $userByUpn = @{}
    foreach ($user in $members) {
        if ($user.userPrincipalName) { $userByUpn[([string]$user.userPrincipalName).ToLowerInvariant()] = $user }
    }
    $compared = 0
    $mismatch = foreach ($row in $userRows) {
        $user = $userByUpn[(& $upnOf $row.Key).ToLowerInvariant()]
        if (-not $user) { continue }
        $compared++
        if (-not [string]::Equals([string]$user.displayName, [string]$row.DisplayName, [StringComparison]::Ordinal)) {
            "{0}: '{1}' should be '{2}'" -f $row.Key, $user.displayName, $row.DisplayName
        }
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User display names' -Compared $compared -Mismatch @($mismatch)))

    # Graph gives the manager only to a request that expands it, so the users are listed once more, by
    # the prefix of their UPN. A manager who is not a seeded user is not the one the data names.
    $upnById = @{}
    foreach ($user in $members) { $upnById[[string]$user.id] = [string]$user.userPrincipalName }
    $requestArgs = @{
        Method = 'GET'
        Path = '/users'
        Connection = $connection
        Paginate = $true
        Query = @{
            '$filter' = "startswith(userPrincipalName,'$($marker.Prefix)')"
            '$select' = 'id'
            '$expand' = 'manager($select=id)'
        }
    }
    $found = foreach ($user in @(Invoke-EntraRequest @requestArgs)) {
        $manager = $user.PSObject.Properties['manager']
        if ($null -eq $manager -or $null -eq $manager.Value) { continue }
        $ends = @($user.id, $manager.Value.id)
        if (@($ends | Where-Object { -not $upnById.ContainsKey([string]$_) }).Count -gt 0) { continue }
        '{0} <- {1}' -f $upnById[[string]$ends[0]], $upnById[[string]$ends[1]]
    }
    $expected = $userRows | Where-Object { $_.Manager } |
        ForEach-Object { '{0} <- {1}' -f (& $upnOf $_.Key), (& $upnOf $_.Manager) }
    $pairs = @{ Expected = @($expected); Found = @($found); IgnoreCase = $true; MissingOnly = $true }
    $checks.Add((New-TestEnvironmentCheck -Name 'User managers' @pairs))
    $checks.Add((New-TestEnvironmentCheck -Name 'Guests' -FoundCount $guests.Count -ExpectedCount $guestRows.Count))

    # --- Groups, devices, applications -----------------------------------------------------
    $groupRows = @(Get-EntraSeedData -Name EntraGroups)
    $groupProperty = @($groupExtensions | ForEach-Object { & $fullNameOf $_ })
    $groups = @(Get-EntraSeededObject -Type Groups -SkipDeleted -Property $groupProperty -Connection $connection)
    $expected = @($groupRows | ForEach-Object { & $prefixed $_.DisplayName })
    $found = @($groups | ForEach-Object { [string]$_.displayName })
    $checks.Add((New-TestEnvironmentCheck -Name 'Groups' -Expected $expected -Found $found))

    $deviceRows = @(Get-EntraSeedData -Name EntraDevices)
    $devices = @(Get-EntraSeededObject -Type Devices -SkipDeleted -Connection $connection)
    $found = @($devices | ForEach-Object { [string]$_.displayName })
    # Only the devices that exist are expected, because the seed cannot create a device; see the
    # description. A found name the data does not describe is still reported as unexpected.
    $described = @($deviceRows | ForEach-Object { & $prefixed $_.DisplayName })
    $foundSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$found, [System.StringComparer]::Ordinal)
    $expected = @($described | Where-Object { $foundSet.Contains($_) })
    $checks.Add((New-TestEnvironmentCheck -Name 'Devices' -Expected $expected -Found $found))

    $expectedApplications = @($applicationRows | ForEach-Object { & $prefixed $_.DisplayName })
    # The directory extensions live on a schema application of their own, which the extension
    # step creates and no row names.
    if ($extensionRows.Count -gt 0) { $expectedApplications += $schemaName }
    $found = @($applications | ForEach-Object { [string]$_.displayName })
    $checks.Add((New-TestEnvironmentCheck -Name 'Applications' -Expected $expectedApplications -Found $found))

    # --- Directory extensions and their values ---------------------------------------------
    $expected = @($extensionRows | ForEach-Object { [string]$_.Name })
    $checkArgs = @{ Name = 'Directory extensions'; Expected = $expected; Found = $foundExtensions }
    $checks.Add((New-TestEnvironmentCheck @checkArgs))

    # A user or group that is missing has no value either, so one repair writes the values of an
    # object that it puts back.
    $hasValue = {
        param($Object, $Name)
        if (-not $Object) { return $false }
        $property = $Object.PSObject.Properties[(& $fullNameOf $Name)]
        $null -ne $property -and $null -ne $property.Value -and '' -ne $property.Value
    }
    $compared = 0
    $mismatch = @(
        $rowNumber = 0
        foreach ($row in $userRows) {
            $rowNumber++
            $upn = & $upnOf $row.Key
            $names = $userExtensions
            if ($rowNumber -le $script:EntraCoreExtensionUserCount) { $names = @($names) + @($coreExtensions) }
            foreach ($name in $names) {
                $compared++
                if (-not (& $hasValue $userByUpn[$upn.ToLowerInvariant()] $name)) { '{0}: no {1}' -f $upn, $name }
            }
        }
        # The guests that are there. One that is not is counted above, and its invitation can have been
        # refused by the tenant's policy.
        foreach ($guest in $guests) {
            foreach ($name in $userExtensions) {
                $compared++
                if (-not (& $hasValue $guest $name)) { '{0}: no {1}' -f $guest.userPrincipalName, $name }
            }
        }
        $ordinal = [System.StringComparison]::Ordinal
        foreach ($row in $groupRows) {
            $groupName = & $prefixed $row.DisplayName
            $group = $groups | Where-Object { [string]::Equals([string]$_.displayName, $groupName, $ordinal) } |
                Select-Object -First 1
            foreach ($name in $groupExtensions) {
                $compared++
                if (-not (& $hasValue $group $name)) { '{0}: no {1}' -f $groupName, $name }
            }
        }
    )
    $checkArgs = @{ Name = 'Directory extension values'; Compared = $compared; Mismatch = $mismatch }
    $checks.Add((New-TestEnvironmentCheck @checkArgs))

    # --- Memberships -----------------------------------------------------------------------
    if (-not $SkipMembership) {
        # A group row names its members by user key and its member groups by group key; the
        # directory answers with UPNs and display names. A guest names its groups in its own row.
        $groupNameByKey = @{}
        foreach ($row in $groupRows) { $groupNameByKey[$row.Key] = & $prefixed $row.DisplayName }
        $groupByName = @{}
        foreach ($group in $groups) { if ($group.displayName) { $groupByName[[string]$group.displayName] = $group } }

        $guestRowByKey = @{}
        foreach ($row in $guestRows) { $guestRowByKey[$row.Key] = $row }
        $guestUpns = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $guestPairs = @(foreach ($guest in $guests) {
                $upn = [string]$guest.userPrincipalName
                $null = $guestUpns.Add($upn)
                $row = $guestRowByKey[(ConvertFrom-EntraSeedUpn -UserPrincipalName $upn -Prefix $marker.Prefix)]
                if (-not $row) { continue }
                foreach ($key in @($row.Groups -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim() })) {
                    [PSCustomObject]@{ GroupKey = $key; Upn = $upn }
                }
            })

        $expectedPairs = [System.Collections.Generic.List[string]]::new()
        $expectedGuestPairs = [System.Collections.Generic.List[string]]::new()
        $unknownPairs = [System.Collections.Generic.List[string]]::new()
        $unknownGuestPairs = [System.Collections.Generic.List[string]]::new()
        $requests = [System.Collections.Generic.List[object]]::new()
        $pairsByGroup = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
        foreach ($row in $groupRows) {
            if ($row.MembershipType -eq 'Dynamic') { continue }
            $memberKeys = @($row.Members -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim() })
            $memberGroupKeys = @($row.MemberGroups -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim() })
            $guestsOfGroup = @($guestPairs | Where-Object { $_.GroupKey -eq $row.Key })
            if ($memberKeys.Count + $memberGroupKeys.Count + $guestsOfGroup.Count -eq 0) { continue }

            $groupName = & $prefixed $row.DisplayName
            $ofGuests = [string[]]@($guestsOfGroup | ForEach-Object { '{0} <- {1}' -f $groupName, $_.Upn })
            $ofMembers = [string[]]@(
                foreach ($key in $memberKeys) { '{0} <- {1}' -f $groupName, (& $upnOf $key) }
                foreach ($key in $memberGroupKeys) {
                    $memberGroupName = if ($groupNameByKey.ContainsKey($key)) { $groupNameByKey[$key] } else { & $prefixed $key }
                    '{0} <- {1}' -f $groupName, $memberGroupName
                }
            )
            $expectedGuestPairs.AddRange($ofGuests)
            $expectedPairs.AddRange($ofMembers)

            $group = $groupByName[$groupName]
            if ($group) {
                $pairsByGroup[$groupName] = @{ Guest = $ofGuests; Member = $ofMembers }
                $requests.Add([PSCustomObject]@{
                        Reference = $groupName
                        Method = 'GET'
                        Url = "/groups/$($group.id)/members?`$select=id,displayName,userPrincipalName&`$top=999"
                    })
            }
        }

        # The members of a group can name an object that was deleted and that the listings above have left out,
        # under a login or a name that another object has by now. So a member counts by its id.
        $foundId = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($object in $allUsers + $groups) { $null = $foundId.Add([string]$object.id) }

        $foundPairs = [System.Collections.Generic.List[string]]::new()
        $foundGuestPairs = [System.Collections.Generic.List[string]]::new()
        if ($requests.Count -gt 0) {
            foreach ($result in (Invoke-EntraBatch -Request $requests.ToArray() -Connection $connection -Activity 'Reading memberships')) {
                if (-not $result.Success) {
                    # A 404 is an answer: right after a seed, the copy that was asked does not have the
                    # group yet. Its members are then missing, and -Wait reads them again.
                    $notFound = $result.Status -eq 404
                    if (-not $notFound) {
                        $unknownPairs.AddRange($pairsByGroup[$result.Reference].Member)
                        $unknownGuestPairs.AddRange($pairsByGroup[$result.Reference].Guest)
                    }
                    $what = "the members of '$($result.Reference)'"
                    Write-TestPartialReadWarning -What $what -Reason $result.Error -NotFound:$notFound
                    continue
                }
                foreach ($member in @($result.Body.value)) {
                    if ($null -eq $member -or -not $foundId.Contains([string]$member.id)) { continue }
                    $identifier = [string]$member.displayName
                    if ($member.userPrincipalName) { $identifier = [string]$member.userPrincipalName }
                    if (-not $identifier) { continue }
                    $pair = '{0} <- {1}' -f $result.Reference, $identifier
                    if ($guestUpns.Contains($identifier)) {
                        $foundGuestPairs.Add($pair)
                    } else {
                        $foundPairs.Add($pair)
                    }
                }
            }
        }
        $checkArgs = @{ Expected = $expectedPairs; Found = $foundPairs; Unknown = $unknownPairs; IgnoreCase = $true }
        $checks.Add((New-TestEnvironmentPartialCheck -Name 'Group memberships' @checkArgs))
        $checkArgs = @{
            Expected = $expectedGuestPairs; Found = $foundGuestPairs; Unknown = $unknownGuestPairs; IgnoreCase = $true
        }
        $checks.Add((New-TestEnvironmentPartialCheck -Name 'Guest memberships' @checkArgs))
    }

    # --- Everything the licence decides, counted -------------------------------------------
    $capability = $connection.Capabilities
    foreach ($type in 'ServicePrincipals', 'NamedLocations', 'ConditionalAccessPolicies', 'AdministrativeUnits',
        'AuthenticationStrengths', 'DirectoryRoles', 'RoleEligibilities') {
        if ($type -eq 'RoleEligibilities' -and $capability -and $capability.Known -and -not $capability.EntraP2) {
            # Without P2 or Governance there can be none, and the read would be refused.
            $checks.Add((New-TestEnvironmentCheck -Name $type -FoundCount 0))
            continue
        }
        try {
            $count = @(Get-EntraSeededObject -Type $type -SkipDeleted -Connection $connection).Count
            $checks.Add((New-TestEnvironmentCheck -Name $type -FoundCount $count))
        } catch {
            Write-Warning "Could not count the seeded $type`: $($_.Exception.Message)"
            $checks.Add((New-TestEnvironmentCheck -Name $type -Unread))
        }
    }

    return New-TestEnvironmentVerification -Provider 'Entra' -Target $connection.TenantId -Check $checks.ToArray() -Quiet:$Quiet
}
