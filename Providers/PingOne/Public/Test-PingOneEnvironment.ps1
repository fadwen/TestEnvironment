function Test-PingOneEnvironment {
    <#
    .SYNOPSIS
        Verifies that the seeded PingOne environment matches the seed data
    .DESCRIPTION
        Reads the populations, users, groups, applications, resources and attributes the module
        owns in the connected environment, the same way teardown finds them, and compares them with
        the seed files: every seeded name should be present, nothing the module owns should be
        there that the data does not describe, every user's given and family name should match the
        data by codepoint, every group a user row lists should hold that user, and every group should
        be in the parent that its row names.

        Names are compared ordinally, not with -eq, because a decomposed and a precomposed name are
        equal to -eq and different on the wire; a name that came back mangled is the fault this
        exists to catch, and it is the fault the PingOne provider once shipped. Usernames are
        compared case-insensitively because PingOne folds them.

        Memberships are read one user at a time, for the users the data puts in a group, and are
        judged on what is missing only: a dynamic group's filter and a nested group add members
        the data never lists, and that is not a fault. The nesting is read one nested group at a time.
        When one of those reads fails the nesting has a check of the kind Unread, with a warning that
        gives the reason, and takes no part in the verdict.
    .PARAMETER SkipMembership
        Do not read group memberships, which costs one call per seeded user that has any, or the nesting
        of the groups
    .PARAMETER Quiet
        Return the result without writing to the console
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentVerification. Passed is $true when every check passed.
    .EXAMPLE
        Test-PingOneEnvironment

        Prints one line per check and returns the result.
    .EXAMPLE
        Test-PingOneEnvironment -SkipMembership -Quiet | Select-Object -ExpandProperty Checks

        The object checks alone, as objects.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironmentVerification')]
    param(
        [Parameter()]
        [switch]$SkipMembership,

        [Parameter()]
        [switch]$Quiet
    )

    $connection = Get-PingOneConnection
    # Every listing below is a paged GET on this connection.
    $listing = @{ Method = 'GET'; Paginate = $true; Connection = $connection }
    $dataPath = Get-PingOneDataPath
    $checks = [System.Collections.Generic.List[object]]::new()

    $read = { param($file) @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath $file) -Encoding UTF8) }
    $displayOf = { param($key) Resolve-PingOneSeedName -Key $key -Kind DisplayName -Connection $connection }
    $usernameOf = { param($key) Resolve-PingOneSeedName -Key $key -Kind Username -Connection $connection }

    # --- Populations -----------------------------------------------------------------------
    $populationRows = & $read 'PingOnePopulations.csv'
    $populations = @(Get-PingOneSeededObject -Type Populations -Connection $connection)
    $expected = @($populationRows | ForEach-Object { & $displayOf $_.Name })
    $found = @($populations | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Populations' -Expected $expected -Found $found))

    # --- Users -----------------------------------------------------------------------------
    $userRows = & $read 'PingOneUsers.csv'
    $users = @(Get-PingOneSeededObject -Type Users -Connection $connection)
    $expected = @($userRows | ForEach-Object { & $usernameOf $_.Key })
    $found = @($users | ForEach-Object { [string]$_.username })
    $checks.Add((New-TestEnvironmentCheck -Name 'Users' -Expected $expected -Found $found -IgnoreCase))

    $userByName = @{}
    foreach ($user in $users) {
        if ($user.username) { $userByName[([string]$user.username).ToLowerInvariant()] = $user }
    }
    $compared = 0
    $mismatch = foreach ($row in $userRows) {
        $user = $userByName[(& $usernameOf $row.Key).ToLowerInvariant()]
        if (-not $user) { continue }
        $compared++
        $given = [string]$user.name.given
        $family = [string]$user.name.family
        if ($row.GivenName -and
            -not [string]::Equals($given, [string]$row.GivenName, [StringComparison]::Ordinal)) {
            "{0}: given name '{1}' should be '{2}'" -f $row.Key, $given, $row.GivenName
        }
        if ($row.FamilyName -and
            -not [string]::Equals($family, [string]$row.FamilyName, [StringComparison]::Ordinal)) {
            "{0}: family name '{1}' should be '{2}'" -f $row.Key, $family, $row.FamilyName
        }
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User names' -Compared $compared -Mismatch @($mismatch)))

    # --- Groups, applications, resources, attributes ---------------------------------------
    $groupRows = & $read 'PingOneGroups.csv'
    $groups = @(Get-PingOneSeededObject -Type Groups -Connection $connection)
    $expected = @($groupRows | ForEach-Object { & $displayOf $_.Name })
    $found = @($groups | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Groups' -Expected $expected -Found $found))

    $applicationRows = & $read 'PingOneApplications.csv'
    $applications = @(Get-PingOneSeededObject -Type Applications -Connection $connection)
    $expected = @($applicationRows | ForEach-Object { & $displayOf $_.Name })
    $found = @($applications | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Applications' -Expected $expected -Found $found))

    $resourceRows = & $read 'PingOneResources.csv'
    $resources = @(Get-PingOneSeededObject -Type Resources -Connection $connection)
    $expected = @($resourceRows | ForEach-Object { & $displayOf $_.Name })
    $found = @($resources | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Resources' -Expected $expected -Found $found))

    $attributeRows = & $read 'PingOneProfileAttributes.csv'
    $attributes = @(Get-PingOneSeededObject -Type Attributes -Connection $connection)
    $found = $attributes.Count
    $expected = $attributeRows.Count
    $checks.Add((New-TestEnvironmentCheck -Name 'Attributes' -FoundCount $found -ExpectedCount $expected))

    # --- Memberships -----------------------------------------------------------------------
    if (-not $SkipMembership) {
        # A user row names its groups by their row key; the environment names them by display name.
        $groupNameByKey = @{}
        foreach ($row in $groupRows) { $groupNameByKey[$row.Key] = & $displayOf $row.Name }
        $groupNameById = @{}
        foreach ($group in $groups) { $groupNameById[[string]$group.id] = [string]$group.name }

        $expectedPairs = [System.Collections.Generic.List[string]]::new()
        $foundPairs = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $userRows) {
            $keys = @($row.Groups -split ';' | Where-Object { $_ })
            if ($keys.Count -eq 0) { continue }
            $username = & $usernameOf $row.Key
            foreach ($key in $keys) {
                $groupName = if ($groupNameByKey.ContainsKey($key)) {
                    $groupNameByKey[$key]
                } else {
                    & $displayOf $key
                }
                $expectedPairs.Add(('{0} <- {1}' -f $groupName, $username))
            }

            $user = $userByName[$username.ToLowerInvariant()]
            if (-not $user) { continue }
            try {
                $memberships = @(Invoke-PingOneRequest @listing -Path "users/$($user.id)/memberOfGroups")
                foreach ($membership in $memberships) {
                    if ($null -eq $membership) { continue }
                    $groupName = if ($membership.name) {
                        [string]$membership.name
                    } else {
                        $groupNameById[[string]$membership.id]
                    }
                    if ($groupName) { $foundPairs.Add(('{0} <- {1}' -f $groupName, [string]$user.username)) }
                }
            } catch {
                Write-Warning ("Could not read the groups of '$username': " +
                    "$(Get-TestErrorMessage -ErrorRecord $_). They are counted as missing.")
            }
        }
        $pairs = @{ Expected = $expectedPairs; Found = $foundPairs; IgnoreCase = $true; MissingOnly = $true }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group memberships' @pairs))

        # Nesting, read from each child that is there. PingOne also names the groups that a parent is in,
        # as INDIRECT, and one of those does not stand for a link that was removed.
        $nestedRows = @($groupRows | Where-Object { $_.Parent })
        $groupByName = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        foreach ($group in $groups) { $groupByName[[string]$group.name] = $group }
        $foundPairs = [System.Collections.Generic.List[string]]::new()
        $isRead = $true
        foreach ($row in $nestedRows) {
            $childName = $groupNameByKey[$row.Key]
            $child = $null
            if (-not $groupByName.TryGetValue($childName, [ref]$child)) { continue }
            try {
                foreach ($parent in @(Invoke-PingOneRequest @listing -Path "groups/$($child.id)/memberOfGroups")) {
                    if ($null -eq $parent) { continue }
                    $kind = $parent.PSObject.Properties['type']
                    if ($null -ne $kind -and $kind.Value -eq 'INDIRECT') { continue }
                    $parentName = $groupNameById[[string]$parent.id]
                    if ($parentName) { $foundPairs.Add(('{0} <- {1}' -f $parentName, $childName)) }
                }
            } catch {
                $isRead = $false
                Write-Warning ("Could not read the parents of group '$childName', so the nesting is not " +
                    "judged: $(Get-TestErrorMessage -ErrorRecord $_)")
            }
        }
        if ($isRead) {
            $pairs = @{
                Expected = @($nestedRows | ForEach-Object {
                        '{0} <- {1}' -f $groupNameByKey[$_.Parent], $groupNameByKey[$_.Key]
                    })
                Found = $foundPairs
                MissingOnly = $true
            }
            $checks.Add((New-TestEnvironmentCheck -Name 'Group nesting' @pairs))
        } else {
            $checks.Add((New-TestEnvironmentCheck -Name 'Group nesting' -Unread))
        }
    }

    $verification = @{
        Provider = 'PingOne'
        Target = $connection.EnvironmentId
        Check = $checks.ToArray()
        Quiet = $Quiet
    }
    return New-TestEnvironmentVerification @verification
}
