function Test-FreeIPAEnvironment {
    <#
    .SYNOPSIS
        Verifies that the seeded FreeIPA realm matches the seed data
    .DESCRIPTION
        Reads the users, groups, host groups and hosts the module owns in the connected realm, the
        same way teardown finds them, and compares them with the seed files: every seeded user,
        staged user, preserved user, group, host group and host should be present, nothing the
        module owns should be there that the data does not describe, every user's display name
        should match the data by codepoint, every user should have the manager the data names, every
        group a user row lists and every host group a host row lists should hold its member, every
        group and host group should be nested in the parents its row names, every group and host
        group should have the member managers its row names, the users and groups who may change its
        members, and every host whose row names another host as its manager should be managed by it.

        The managers of active, disabled and staged users are judged. Those of preserved users are
        not: a preserved entry is an audit trail that the seed never writes to again.

        Names are compared ordinally, not with -eq, because a decomposed and a precomposed name are
        equal to -eq and different on the wire; a name that came back mangled is the fault this
        exists to catch. Logins and host names are compared case-insensitively because the realm
        folds them.

        Memberships are judged on what is missing only: an automember rule adds members the data
        never lists, and that is not a fault.

        Every other seeded type is counted and reported without a verdict, because its rows do not
        map one to one onto objects. A type that could not be read has a check of the kind Unread,
        with a warning that gives the reason, and takes no part in the verdict.
    .PARAMETER SkipMembership
        Do not compare group and hostgroup memberships, nor the nesting and the member managers of
        either, nor which host manages a host
    .PARAMETER Quiet
        Return the result without writing to the console
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentVerification. Passed is $true when every check passed.
    .EXAMPLE
        Test-FreeIPAEnvironment

        Prints one line per check and returns the result.
    .EXAMPLE
        (Test-FreeIPAEnvironment -Quiet).Checks | Where-Object { $_.Passed -eq $false }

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

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection
    $dataPath = Get-FreeIPADataPath
    $checks = [System.Collections.Generic.List[object]]::new()

    $read = { param($file) @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath $file) -Encoding UTF8) }
    # FreeIPA returns every attribute as a list, even a single-valued one.
    $first = {
        param($value)
        if ($value -is [array]) {
            if ($value.Count -gt 0) { [string]$value[0] } else { '' }
        } elseif ($null -eq $value) {
            ''
        } else {
            [string]$value
        }
    }
    $nameOf = { param($key) Resolve-FreeIPASeedName -Key $key -Marker $marker -Connection $connection }
    $hostOf = { param($key) Resolve-FreeIPASeedName -Key $key -Kind Host -Marker $marker -Connection $connection }

    # --- Users, by lifecycle ---------------------------------------------------------------
    # A user's uid is its row's username as written, with no prefix: the seed prefixes the
    # names it invents - groups, hosts, rules - and leaves logins alone, the same as Authentik.
    $userRows = & $read 'FreeIPAUsers.csv'
    $activeRows = @($userRows | Where-Object { $_.Lifecycle -notin 'Staged', 'Preserved' })
    $stagedRows = @($userRows | Where-Object { $_.Lifecycle -eq 'Staged' })
    $preservedRows = @($userRows | Where-Object { $_.Lifecycle -eq 'Preserved' })

    $users = @(Get-FreeIPASeededObject -Type Users -Detail -Connection $connection)
    # The realm leaves the manager out of a listing unless every attribute is asked for.
    $staged = @(Get-FreeIPASeededObject -Type StagedUsers -Detail -Connection $connection)
    $preserved = @(Get-FreeIPASeededObject -Type PreservedUsers -Connection $connection)

    $expected = @($activeRows | ForEach-Object { $_.Username })
    $found = @($users | ForEach-Object { & $first $_.uid })
    $checks.Add((New-TestEnvironmentCheck -Name 'Users' -Expected $expected -Found $found -IgnoreCase))
    $expected = @($stagedRows | ForEach-Object { $_.Username })
    $found = @($staged | ForEach-Object { & $first $_.uid })
    $checks.Add((New-TestEnvironmentCheck -Name 'Staged users' -Expected $expected -Found $found -IgnoreCase))
    $expected = @($preservedRows | ForEach-Object { $_.Username })
    $found = @($preserved | ForEach-Object { & $first $_.uid })
    $checks.Add((New-TestEnvironmentCheck -Name 'Preserved users' -Expected $expected -Found $found -IgnoreCase))

    $userByUid = @{}
    foreach ($user in $users) {
        $uid = & $first $user.uid
        if ($uid) { $userByUid[$uid.ToLowerInvariant()] = $user }
    }
    $compared = 0
    $mismatch = foreach ($row in $activeRows) {
        $user = $userByUid[([string]$row.Username).ToLowerInvariant()]
        if (-not $user) { continue }
        $compared++
        $actual = & $first $user.displayname
        if (-not [string]::Equals($actual, [string]$row.DisplayName, [StringComparison]::Ordinal)) {
            "{0}: '{1}' should be '{2}'" -f $row.Username, $actual, $row.DisplayName
        }
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User display names' -Compared $compared -Mismatch @($mismatch)))

    # The realm answers a manager by login, as the data names one, and leaves the attribute out for a user
    # who has none.
    $pairs = @{
        Expected = @($activeRows + $stagedRows | Where-Object { $_.Manager } |
                ForEach-Object { '{0} <- {1}' -f $_.Username, $_.Manager })
        Found = @(foreach ($user in $users + $staged) {
                $property = $user.PSObject.Properties['manager']
                $manager = if ($null -ne $property) { & $first $property.Value }
                if ($manager) { '{0} <- {1}' -f (& $first $user.uid), $manager }
            })
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User managers' @pairs))

    # --- Groups, host groups and hosts -----------------------------------------------------
    # The realm leaves the parents and the member managers of a group, and the host groups and the managers of a
    # host, out of a listing unless every attribute is asked for. Only the checks under Memberships read those.
    $linkArgs = @{ Detail = -not $SkipMembership; Connection = $connection }
    $groupRows = & $read 'FreeIPAGroups.csv'
    $groups = @(Get-FreeIPASeededObject -Type Groups @linkArgs)
    $expected = @($groupRows | ForEach-Object { & $nameOf $_.Name })
    $found = @($groups | ForEach-Object { & $first $_.cn })
    $checks.Add((New-TestEnvironmentCheck -Name 'Groups' -Expected $expected -Found $found -IgnoreCase))

    $hostgroupRows = & $read 'FreeIPAHostgroups.csv'
    $hostgroups = @(Get-FreeIPASeededObject -Type Hostgroups @linkArgs)
    $expected = @($hostgroupRows | ForEach-Object { & $nameOf $_.Name })
    $found = @($hostgroups | ForEach-Object { & $first $_.cn })
    $checks.Add((New-TestEnvironmentCheck -Name 'Hostgroups' -Expected $expected -Found $found -IgnoreCase))

    $hostRows = & $read 'FreeIPAHosts.csv'
    $hosts = @(Get-FreeIPASeededObject -Type Hosts @linkArgs)
    $expected = @($hostRows | ForEach-Object { & $hostOf $_.Name })
    $found = @($hosts | ForEach-Object { & $first $_.fqdn })
    $checks.Add((New-TestEnvironmentCheck -Name 'Hosts' -Expected $expected -Found $found -IgnoreCase))

    # --- Memberships -----------------------------------------------------------------------
    if (-not $SkipMembership) {
        $expectedPairs = [System.Collections.Generic.List[string]]::new()
        $foundPairs = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $activeRows) {
            $uid = [string]$row.Username
            foreach ($key in @($row.Groups -split ';' | Where-Object { $_ })) {
                $expectedPairs.Add(('{0} <- {1}' -f (& $nameOf $key), $uid))
            }
        }
        foreach ($user in $users) {
            $uid = & $first $user.uid
            foreach ($groupName in @($user.memberof_group)) {
                if ($groupName) { $foundPairs.Add(('{0} <- {1}' -f [string]$groupName, $uid)) }
            }
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group memberships' -Expected $expectedPairs -Found $foundPairs -IgnoreCase -MissingOnly))

        $expectedHostPairs = [System.Collections.Generic.List[string]]::new()
        $foundHostPairs = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $hostRows) {
            $fqdn = & $hostOf $row.Name
            foreach ($key in @($row.Hostgroups -split ';' | Where-Object { $_ })) {
                $expectedHostPairs.Add(('{0} <- {1}' -f (& $nameOf $key), $fqdn))
            }
        }
        foreach ($seededHost in $hosts) {
            $fqdn = & $first $seededHost.fqdn
            foreach ($hostgroupName in @($seededHost.memberof_hostgroup)) {
                if ($hostgroupName) { $foundHostPairs.Add(('{0} <- {1}' -f [string]$hostgroupName, $fqdn)) }
            }
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Hostgroup memberships' -Expected $expectedHostPairs -Found $foundHostPairs -IgnoreCase -MissingOnly))

        # Nesting and member managers. The realm names the direct parents of a group apart from the ones it
        # reaches through them, answers a user by login and a group by name, and leaves an attribute out where
        # there is nothing in it. In a format {0} is the parent or the manager, and {1} the group itself.
        $expectedLink = {
            param($rows, $column, $format)
            foreach ($row in $rows) {
                foreach ($key in @($row.$column -split ';' | Where-Object { $_ })) {
                    $other = if ($column -eq 'ManagerUsers') { $key } else { & $nameOf $key }
                    $format -f $other, (& $nameOf $row.Name)
                }
            }
        }
        $foundLink = {
            param($entries, $attribute, $format)
            foreach ($entry in $entries) {
                $property = $entry.PSObject.Properties[$attribute]
                foreach ($other in @(if ($null -ne $property) { $property.Value })) {
                    if ($other) { $format -f [string]$other, (& $first $entry.cn) }
                }
            }
        }
        $format = '{0} <- {1}'
        $pairs = @{
            Expected = @(& $expectedLink $groupRows 'Parent' $format)
            Found = @(& $foundLink $groups 'memberof_group' $format)
            IgnoreCase = $true
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group nesting' @pairs))
        $pairs = @{
            Expected = @(& $expectedLink $hostgroupRows 'Parent' $format)
            Found = @(& $foundLink $hostgroups 'memberof_hostgroup' $format)
            IgnoreCase = $true
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Hostgroup nesting' @pairs))

        # The users who manage a group have a check of their own, because the users step writes them and the
        # groups step the rest.
        $format = '{1} <- {0}'
        $pairs = @{
            Expected = @(& $expectedLink $groupRows 'ManagerUsers' $format)
            Found = @(& $foundLink $groups 'membermanager_user' $format)
            IgnoreCase = $true
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group manager users' @pairs))
        $pairs = @{
            Expected = @(& $expectedLink $groupRows 'ManagerGroups' $format)
            Found = @(& $foundLink $groups 'membermanager_group' $format)
            IgnoreCase = $true
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group manager groups' @pairs))
        $pairs = @{
            Expected = @(
                & $expectedLink $hostgroupRows 'ManagerUsers' $format
                & $expectedLink $hostgroupRows 'ManagerGroups' $format
            )
            Found = @(
                & $foundLink $hostgroups 'membermanager_user' $format
                & $foundLink $hostgroups 'membermanager_group' $format
            )
            IgnoreCase = $true
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Hostgroup managers' @pairs))

        # A host always manages itself as well, which the data does not say, so that is left out.
        $pairs = @{
            Expected = @($hostRows | Where-Object { $_.ManagedBy } |
                    ForEach-Object { '{0} <- {1}' -f (& $hostOf $_.Name), (& $hostOf $_.ManagedBy) })
            Found = @(foreach ($seededHost in $hosts) {
                    $property = $seededHost.PSObject.Properties['managedby_host']
                    $fqdn = [string](& $first $seededHost.fqdn)
                    foreach ($manager in @(if ($null -ne $property) { $property.Value })) {
                        if ([string]$manager -ne $fqdn) { '{0} <- {1}' -f $fqdn, [string]$manager }
                    }
                })
            IgnoreCase = $true
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Host managers' @pairs))
    }

    # --- Everything else, counted ----------------------------------------------------------
    foreach ($type in 'Netgroups', 'HbacServices', 'HbacServiceGroups', 'HbacRules', 'SudoCommands',
        'SudoCommandGroups', 'SudoRules', 'Permissions', 'Privileges', 'Roles', 'PasswordPolicies', 'Services',
        'ServiceDelegationRules', 'ServiceDelegationTargets', 'IdViews', 'OtpTokens', 'AutomemberRules',
        'AutomountLocations', 'SelinuxUserMaps', 'CertMapRules', 'CaAcls', 'Certificates', 'DnsZones', 'DnsRecords',
        'RadiusProxies', 'IdentityProviders') {
        try {
            $count = @(Get-FreeIPASeededObject -Type $type -Connection $connection).Count
            $checks.Add((New-TestEnvironmentCheck -Name $type -FoundCount $count))
        } catch {
            Write-Warning "Could not count the seeded $type`: $($_.Exception.Message)"
            $checks.Add((New-TestEnvironmentCheck -Name $type -Unread))
        }
    }

    return New-TestEnvironmentVerification -Provider 'FreeIPA' -Target $connection.BaseUrl -Check $checks.ToArray() -Quiet:$Quiet
}
