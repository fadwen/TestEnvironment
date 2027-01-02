function Test-OktaEnvironment {
    <#
    .SYNOPSIS
        Verifies that the seeded Okta org matches the seed data
    .DESCRIPTION
        Reads the users, groups, applications, user types, group rules, network zones, policies,
        trusted origins, event hooks and linked object definitions the module owns in the connected
        org, the same way teardown finds them, and compares them with the seed files: every seeded login, group
        name, application label and object name should be present, nothing the module owns should be there that
        the data does not describe, every display name should match the data by codepoint, every
        user should have the manager the data names, by login and by name, and every membership a
        group row lists and every link between two users should hold.

        Names are compared ordinally, not with -eq, because a decomposed and a precomposed name are
        equal to -eq and different on the wire; a name that came back mangled is the fault this
        exists to catch. Logins are compared case-insensitively because Okta folds them.

        An object that has a seeded name and is not proved to be the seed's counts as missing, and
        a warning names it, because teardown would leave it too.

        Memberships are judged on what is missing only: a group rule adds members the data never
        lists, and that is not a fault. A group whose members cannot be read is not judged, and a
        warning gives the reason. The check then fails for what the other groups lack, and is Unread
        when they lack nothing. A group that Okta answers is not there has no members, and they count as missing.
        The links between users are asked for one linked user at a time and judged by the same rules.

        An org whose active-user limit stopped the seed short reports the users it could not create
        as missing. That is the truth of the org, and the report says so rather than adjusting the
        expectation.
    .PARAMETER SkipMembership
        Do not read group memberships, which costs one call per seeded group, or the links between
        users, which costs one per linked user
    .PARAMETER Quiet
        Return the result without writing to the console
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentVerification. Passed is $true when every check passed.
    .EXAMPLE
        Test-OktaEnvironment

        Prints one line per check and returns the result.
    .EXAMPLE
        if (-not (Test-OktaEnvironment -Quiet).Passed) { throw 'The Okta seed is incomplete.' }

        Gates a script on the org matching the data.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironmentVerification')]
    param(
        [Parameter()]
        [switch]$SkipMembership,

        [Parameter()]
        [switch]$Quiet
    )

    $connection = Get-OktaConnection
    $dataPath = Get-OktaDataPath
    $checks = [System.Collections.Generic.List[object]]::new()

    $read = { param($file) @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath $file) -Encoding UTF8) }
    $loginOf = { param($loginPrefix) '{0}@{1}' -f $loginPrefix, $connection.EmailDomain }
    $named = { param($name) '{0}-{1}' -f $connection.Prefix, $name }

    # --- Users -----------------------------------------------------------------------------
    $userRows = & $read 'OktaUsers.csv'
    $users = @(Get-OktaSeededUser -Prefix $connection.Prefix -EmailDomain $connection.EmailDomain)
    $expected = @($userRows | ForEach-Object { & $loginOf $_.LoginPrefix })
    $found = @($users | ForEach-Object { [string]$_.profile.login })
    $checks.Add((New-TestEnvironmentCheck -Name 'Users' -Expected $expected -Found $found -IgnoreCase))

    $userByLogin = @{}
    foreach ($user in $users) {
        if ($user.profile.login) { $userByLogin[([string]$user.profile.login).ToLowerInvariant()] = $user }
    }
    $compared = 0
    $mismatch = foreach ($row in $userRows) {
        if (-not $row.DisplayName) { continue }
        $user = $userByLogin[(& $loginOf $row.LoginPrefix).ToLowerInvariant()]
        if (-not $user) { continue }
        $compared++
        $sameName = [string]::Equals(
            [string]$user.profile.displayName, [string]$row.DisplayName, [StringComparison]::Ordinal)
        if (-not $sameName) {
            "{0}: '{1}' should be '{2}'" -f $row.LoginPrefix, $user.profile.displayName, $row.DisplayName
        }
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User display names' -Compared $compared -Mismatch @($mismatch)))

    # Okta keeps a manager in two attributes that nothing ties together, the login in managerId and the
    # name in manager. The seed writes both, so a pair holds both. Okta folds the case of a login and not
    # of a name, so the logins are folded here and the pairs are compared exactly.
    $displayNameByLogin = @{}
    foreach ($row in $userRows) { $displayNameByLogin[$row.LoginPrefix] = $row.DisplayName }
    $managerPair = {
        param([string]$login, [string]$managerId, $manager)
        '{0} <- {1} ({2})' -f $login.ToLowerInvariant(), $managerId.ToLowerInvariant(), $manager
    }
    $pairs = @{
        Expected = @(foreach ($row in $userRows) {
                if (-not $row.ManagerLoginPrefix) { continue }
                $managerName = $displayNameByLogin[$row.ManagerLoginPrefix]
                & $managerPair (& $loginOf $row.LoginPrefix) (& $loginOf $row.ManagerLoginPrefix) $managerName
            })
        Found = @(foreach ($user in $users) {
                # Okta can leave out an attribute that has no value.
                $managerId, $manager = foreach ($name in 'managerId', 'manager') {
                    $property = $user.profile.PSObject.Properties[$name]
                    if ($null -ne $property) { [string]$property.Value } else { '' }
                }
                if (-not ($managerId -or $manager)) { continue }
                & $managerPair $user.profile.login $managerId $manager
            })
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User managers' @pairs))

    # --- Groups and applications -----------------------------------------------------------
    $groupRows = & $read 'OktaGroups.csv'
    $groupArgs = @{ Prefix = $connection.Prefix; SeedMarker = $connection.SeedMarker; WarnUnproven = $true }
    $groups = @(Get-OktaSeededGroup @groupArgs)
    $expected = @($groupRows | ForEach-Object { & $named $_.DisplayName })
    $found = @($groups | ForEach-Object { [string]$_.profile.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Groups' -Expected $expected -Found $found))

    $appRows = & $read 'OktaApps.csv'
    $appArgs = @{ Prefix = $connection.Prefix; EmailDomain = $connection.EmailDomain; WarnUnproven = $true }
    $apps = @(Get-OktaSeededApp @appArgs)
    $expected = @($appRows | ForEach-Object { & $named $_.Label })
    $found = @($apps | ForEach-Object { [string]$_.label })
    $checks.Add((New-TestEnvironmentCheck -Name 'Applications' -Expected $expected -Found $found))

    # --- The types Test-OktaSeededObject proves --------------------------------------------
    $seededArgs = @{ Connection = $connection; WarnUnproven = $true }
    $seedNames = {
        param($type)
        foreach ($row in (& $read "Okta$type.csv")) {
            Get-OktaSeedName -Type $type -Key $row.Name -Connection $connection
        }
    }

    $found = @(Get-OktaSeededObject -Type UserTypes @seededArgs | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'User types' -Expected @(& $seedNames 'UserTypes') -Found $found))

    $groupIds = @($groups | ForEach-Object { [string]$_.id })
    $found = @(Get-OktaSeededObject -Type GroupRules -SeededGroupId $groupIds @seededArgs |
            ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Group rules' -Expected @(& $seedNames 'GroupRules') -Found $found))

    $found = @(Get-OktaSeededObject -Type NetworkZones @seededArgs | ForEach-Object { [string]$_.name })
    $expected = @(& $seedNames 'NetworkZones')
    $checks.Add((New-TestEnvironmentCheck -Name 'Network zones' -Expected $expected -Found $found))

    $found = @(Get-OktaSeededObject -Type Policies @seededArgs | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Policies' -Expected @(& $seedNames 'Policies') -Found $found))

    $found = @(Get-OktaSeededObject -Type TrustedOrigins @seededArgs | ForEach-Object { [string]$_.name })
    $expected = @(& $seedNames 'TrustedOrigins')
    $checks.Add((New-TestEnvironmentCheck -Name 'Trusted origins' -Expected $expected -Found $found))

    $found = @(Get-OktaSeededObject -Type EventHooks @seededArgs | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Event hooks' -Expected @(& $seedNames 'EventHooks') -Found $found))

    $linkedObjectRows = & $read 'OktaLinkedObjects.csv'
    # By both names, as New-OktaLinkedObject takes a definition for the seed's.
    $definitionNames = @(Get-OktaSeededLinkedObject @seededArgs |
            ForEach-Object { '{0} / {1}' -f $_.primary.name, $_.associated.name })
    $definitionName = {
        param($row)
        $halves = foreach ($name in $row.PrimaryName, $row.AssociatedName) {
            Get-OktaLinkedObjectName -Prefix $connection.Prefix -Name $name
        }
        $halves -join ' / '
    }
    $expected = @($linkedObjectRows | ForEach-Object { & $definitionName $_ })
    $checks.Add((New-TestEnvironmentCheck -Name 'Linked objects' -Expected $expected -Found $definitionNames))

    # --- Memberships -----------------------------------------------------------------------
    if (-not $SkipMembership) {
        $groupByName = @{}
        foreach ($group in $groups) {
            if ($group.profile.name) { $groupByName[[string]$group.profile.name] = $group }
        }

        $expectedPairs = [System.Collections.Generic.List[string]]::new()
        $foundPairs = [System.Collections.Generic.List[string]]::new()
        $unknownPairs = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $groupRows) {
            $members = @($row.Members -split ';' | Where-Object { $_ })
            if ($members.Count -eq 0) { continue }
            $groupName = & $named $row.DisplayName
            $groupPairs = [string[]]@(foreach ($member in $members) {
                    '{0} <- {1}' -f $groupName, (& $loginOf $member)
                })
            $expectedPairs.AddRange($groupPairs)

            $group = $groupByName[$groupName]
            if (-not $group) { continue }
            try {
                $memberPath = "/api/v1/groups/$($group.id)/users"
                $groupUsers = @(Invoke-OktaRequest -Method GET -Path $memberPath -Query @{ limit = 200 } -Paginate)
                foreach ($user in $groupUsers) {
                    if ($user.profile.login) {
                        $foundPairs.Add(('{0} <- {1}' -f $groupName, [string]$user.profile.login))
                    }
                }
            } catch {
                $warning = @{
                    What = "the members of '$groupName'"
                    Reason = Get-TestErrorMessage -ErrorRecord $_
                    NotFound = $_.Exception.Message -match 'HTTP 404'
                }
                if (-not $warning.NotFound) { $unknownPairs.AddRange($groupPairs) }
                Write-TestPartialReadWarning @warning
            }
        }
        $pairs = @{ Expected = $expectedPairs; Found = $foundPairs; Unknown = $unknownPairs; IgnoreCase = $true }
        $checks.Add((New-TestEnvironmentPartialCheck -Name 'Group memberships' @pairs))

        $loginById = @{}
        foreach ($user in $users) { $loginById[[string]$user.id] = [string]$user.profile.login }

        $expectedLinks = [System.Collections.Generic.List[string]]::new()
        $foundLinks = [System.Collections.Generic.List[string]]::new()
        $unknownLinks = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $linkedObjectRows) {
            $primaryName = Get-OktaLinkedObjectName -Prefix $connection.Prefix -Name $row.PrimaryName
            $hasDefinition = $definitionNames -ccontains (& $definitionName $row)
            foreach ($link in @($row.Links -split ';' | Where-Object { $_ })) {
                $primaryKey, $associatedKey = $link -split '>'
                $associatedLogin = & $loginOf $associatedKey.Trim()
                $pairText = { param($login) "${primaryName}: $login -> $associatedLogin" }
                $primaryLogin = & $loginOf $primaryKey.Trim()
                $expectedLink = & $pairText $primaryLogin
                $expectedLinks.Add($expectedLink)

                # Without the definition or one of the two people there is no link, and nothing to ask for.
                $associatedUser = $userByLogin[$associatedLogin.ToLowerInvariant()]
                $hasPrimary = $userByLogin.ContainsKey($primaryLogin.ToLowerInvariant())
                if (-not $hasDefinition -or -not $associatedUser -or -not $hasPrimary) { continue }
                try {
                    $linkPath = "/api/v1/users/$($associatedUser.id)/linkedObjects/$primaryName"
                    $answers = @(Invoke-OktaRequest -Method GET -Path $linkPath | Where-Object { $null -ne $_ })
                } catch {
                    $warning = @{
                        What = "the links of '$associatedLogin'"
                        Reason = Get-TestErrorMessage -ErrorRecord $_
                        NotFound = $_.Exception.Message -match 'HTTP 404'
                    }
                    if (-not $warning.NotFound) { $unknownLinks.Add($expectedLink) }
                    Write-TestPartialReadWarning @warning
                    continue
                }

                # Okta names the other user by the address of its self link alone, which ends in the id.
                foreach ($answer in $answers) {
                    $address = Get-OktaObjectProperty -InputObject $answer -Path '_links.self.href'
                    $primaryId = "$address" -split '/' | Where-Object { $_ } | Select-Object -Last 1
                    if (-not $primaryId) {
                        $unknownLinks.Add($expectedLink)
                        $reason = 'the answer of Okta does not name the linked user.'
                        Write-TestPartialReadWarning -What "the links of '$associatedLogin'" -Reason $reason
                        continue
                    }
                    $isSeeded = $loginById.ContainsKey($primaryId)
                    $foundLogin = if ($isSeeded) { $loginById[$primaryId] } else { $primaryId }
                    $foundLinks.Add((& $pairText $foundLogin))
                }
            }
        }
        $links = @{ Expected = $expectedLinks; Found = $foundLinks; Unknown = $unknownLinks; IgnoreCase = $true }
        $checks.Add((New-TestEnvironmentPartialCheck -Name 'Linked users' @links))
    }

    $verification = @{ Provider = 'Okta'; Target = $connection.OrgUrl; Check = $checks.ToArray(); Quiet = $Quiet }
    return New-TestEnvironmentVerification @verification
}
