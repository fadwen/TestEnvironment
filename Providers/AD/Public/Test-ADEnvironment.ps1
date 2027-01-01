function Test-ADEnvironment {
    <#
    .SYNOPSIS
        Verifies that the seeded Active Directory domain matches the seed data
    .DESCRIPTION
        Reads the users, service accounts, computers and groups under the seed OU that carry the
        seed tag, the same way teardown finds them, and compares them with the seed files: every
        seeded account and name should be present, nothing the module owns should be there that
        the data does not describe, every user's display name should match the data by codepoint,
        and every membership the group rules define should hold.

        The password policies that carry the tag are compared with the data, and so is the group each
        one applies to: the directory drops that link when the group is deleted, so a policy can be
        there and govern nobody. Reading password policies takes an account with the right to, and
        for one without it they are all missing.

        The manager the data names for each user and service account, and the owner of each computer and
        group, is compared as well. The directory clears all four when that person is deleted, so an
        object can be there and belong to nobody.

        The principal names of each service account, and its constrained delegation, are compared with
        the data, on what is missing only. The seed keeps an account whose delegation the domain refused,
        and a name can be taken away from one or moved to another, so an account can be there without
        either.

        The DNS zones are the seed's when their directory object carries the tag. Every record the
        data describes should be in them, judged on what is missing only. The records of a zone that cannot
        be read are not judged, and a warning gives the reason. Where the DnsServer module
        is not available the seed writes no DNS either, so a warning says that and the checks of DNS are Unread.

        It also counts the tagged contacts under the seed OU without judging them, because the seed
        makes one only with -IncludeEdgeCase. The count is what shows a contact that a teardown
        left behind.

        Group memberships are rules in the data rather than lists, so the expectation is computed
        the way the seed computes it - Resolve-ADTestGroupMember over the seeded directory - and
        then compared with what the group holds. Nesting from the MemberOfGroup column is checked
        the same way. Memberships are judged on what is missing only. A group whose members cannot be
        read is not judged, and a warning gives the reason.

        The check of the records or the memberships still fails for what the other reads show to be
        missing, and is Unread when they show nothing. A zone or a group that the directory answers is not
        there was read: what belongs in it is missing, and the warning says so.

        The accounts, computers, groups and contacts are searched for under the seed OU only. When
        the seed OU is not there, none of them is seeded, and each of those checks reports the whole
        of the data as missing.
    .PARAMETER SkipMembership
        Do not compare group memberships, which costs one Get-ADGroupMember per group with a rule
    .PARAMETER Quiet
        Return the result without writing to the console
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentVerification. Passed is $true when every check passed.
    .EXAMPLE
        Test-ADEnvironment

        Prints one line per check and returns the result.
    .EXAMPLE
        (Test-ADEnvironment -Quiet).Checks | Where-Object { $_.Passed -eq $false }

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

    $domain = Get-ADTestDomain
    $marker = Get-ADTestSeedMarker
    $zone = Get-ADTestSeedZone -Marker $marker -Domain $domain
    $dataPath = Get-ADTestDataPath
    $seedRoot = "OU=$($script:ADTestRootName),$($domain.DomainDN)"
    $checks = [System.Collections.Generic.List[object]]::new()

    $read = { param($file) @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath $file) -Encoding UTF8) }
    $prefixed = { param($name) '{0}{1}' -f $marker.Prefix, $name }

    # Every search below is scoped to a child of the seed OU. A search base that does not exist
    # is an error to the AD cmdlets rather than an empty result, so the root is checked once.
    $unitArgs = @{
        Filter = "Name -eq '$($script:ADTestRootName)'"
        SearchBase = $domain.DomainDN
        SearchScope = 'OneLevel'
        ErrorAction = 'Stop'
    }
    $rootExists = @(Get-ADOrganizationalUnit @unitArgs).Count -gt 0
    if (-not $rootExists) {
        Write-Warning "The seed OU $seedRoot does not exist; nothing is seeded."
    }
    $search = {
        param($Command, $Container, $Kind, $ExtraProperty)
        if (-not $rootExists) { return @() }
        $query = @{
            Filter = '*'
            SearchBase = "OU=$Container,$seedRoot"
            Properties = @('adminDescription', 'DisplayName') + @($ExtraProperty | Where-Object { $_ })
            ErrorAction = 'Stop'
        }
        @(& $Command @query |
                Select-ADTestOwnedObject -Kind $Kind)
    }

    # --- Users and service accounts --------------------------------------------------------
    $userRows = & $read 'ADUsers.csv'
    $users = & $search Get-ADUser 'Users' 'user' 'Manager'
    $expected = @($userRows | ForEach-Object { $_.SamAccountName })
    $found = @($users | ForEach-Object { [string]$_.SamAccountName })
    $checks.Add((New-TestEnvironmentCheck -Name 'Users' -Expected $expected -Found $found -IgnoreCase))

    $userBySam = @{}
    foreach ($user in $users) {
        if ($user.SamAccountName) { $userBySam[([string]$user.SamAccountName).ToLowerInvariant()] = $user }
    }
    $compared = 0
    $mismatch = foreach ($row in $userRows) {
        $user = $userBySam[([string]$row.SamAccountName).ToLowerInvariant()]
        if (-not $user) { continue }
        $compared++
        if (-not [string]::Equals([string]$user.DisplayName, [string]$row.Name, [StringComparison]::Ordinal)) {
            "{0}: '{1}' should be '{2}'" -f $row.SamAccountName, $user.DisplayName, $row.Name
        }
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User display names' -Compared $compared -Mismatch @($mismatch)))

    $serviceRows = & $read 'ADServiceAccounts.csv'
    $serviceAccounts = & $search Get-ADUser 'ServiceAccounts' 'service account' @(
        'Manager', 'servicePrincipalName', 'msDS-AllowedToDelegateTo')
    $expected = @($serviceRows | ForEach-Object { $_.SamAccountName })
    $found = @($serviceAccounts | ForEach-Object { [string]$_.SamAccountName })
    $checks.Add((New-TestEnvironmentCheck -Name 'Service accounts' -Expected $expected -Found $found -IgnoreCase))

    # --- Computers and groups --------------------------------------------------------------
    $deviceRows = & $read 'ADDevices.csv'
    $computers = & $search Get-ADComputer 'Devices' 'computer' 'ManagedBy'
    $expected = @($deviceRows | ForEach-Object { & $prefixed $_.DeviceName })
    $found = @($computers | ForEach-Object { [string]$_.Name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Computers' -Expected $expected -Found $found -IgnoreCase))

    $groupRows = & $read 'ADSecurityGroups.csv'
    $groups = & $search Get-ADGroup 'Groups' 'group' 'ManagedBy'
    $expected = @($groupRows | ForEach-Object { & $prefixed $_.GroupName })
    $found = @($groups | ForEach-Object { [string]$_.Name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Groups' -Expected $expected -Found $found -IgnoreCase))

    # --- Owners ----------------------------------------------------------------------------
    # Read from the data, not from what exists, so a person who was deleted fails here at the first
    # verification, and a repair gives their objects back in the same pass as the person. An owner is
    # named by login, and only when it is a seeded person: one elsewhere can have the same name.
    $loginByName = [System.Collections.Generic.Dictionary[string, string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $userRows) { $loginByName[[string]$row.Name] = [string]$row.SamAccountName }
    $loginByDn = [System.Collections.Generic.Dictionary[string, string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($user in $users) { $loginByDn[[string]$user.DistinguishedName] = [string]$user.SamAccountName }
    $expectedOwner = {
        param($Name, $Owner)
        $ownerName = ([string]$Owner) -replace '^CN=', ''
        if ([string]::IsNullOrWhiteSpace($ownerName)) { return }
        if ($loginByName.ContainsKey($ownerName)) { $ownerName = $loginByName[$ownerName] }
        '{0} <- {1}' -f $Name, $ownerName
    }
    $foundOwner = {
        param($Name, $OwnerDn)
        if ($OwnerDn -and $loginByDn.ContainsKey([string]$OwnerDn)) {
            '{0} <- {1}' -f $Name, $loginByDn[[string]$OwnerDn]
        }
    }
    $pairs = @{
        Expected = @($userRows | ForEach-Object { & $expectedOwner $_.SamAccountName $_.Manager })
        Found = @($users | ForEach-Object { & $foundOwner $_.SamAccountName $_.Manager })
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User managers' @pairs))
    $pairs = @{
        Expected = @($deviceRows | ForEach-Object { & $expectedOwner (& $prefixed $_.DeviceName) $_.AssignedUser })
        Found = @($computers | ForEach-Object { & $foundOwner $_.Name $_.ManagedBy })
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'Computer owners' @pairs))
    $pairs = @{
        Expected = @($groupRows | ForEach-Object { & $expectedOwner (& $prefixed $_.GroupName) $_.ManagedBy })
        Found = @($groups | ForEach-Object { & $foundOwner $_.Name $_.ManagedBy })
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'Group owners' @pairs))
    $pairs = @{
        Expected = @($serviceRows | ForEach-Object { & $expectedOwner $_.SamAccountName $_.Manager })
        Found = @($serviceAccounts | ForEach-Object { & $foundOwner $_.SamAccountName $_.Manager })
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'Service account managers' @pairs))

    # Judged on what is missing only, because the seed keeps a name that somebody added.
    $spnArgs = @{ Prefix = $marker.Prefix; ZoneName = $zone.Forward }
    $expectedPrincipal = {
        param($Column, $Format)
        foreach ($row in $serviceRows) {
            foreach ($name in @(Resolve-ADTestSeedTemplate -Template $row.$Column @spnArgs)) {
                $Format -f $row.SamAccountName, $name
            }
        }
    }
    $foundPrincipal = {
        param($Attribute, $Format)
        foreach ($account in $serviceAccounts) {
            foreach ($name in @($account.$Attribute | Where-Object { $_ })) {
                $Format -f $account.SamAccountName, $name
            }
        }
    }
    $pairs = @{
        Expected = @(& $expectedPrincipal 'ServicePrincipalNames' '{0}: {1}')
        Found = @(& $foundPrincipal 'servicePrincipalName' '{0}: {1}')
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'Service account principal names' @pairs))
    $pairs = @{
        Expected = @(& $expectedPrincipal 'DelegateTo' '{0} -> {1}')
        Found = @(& $foundPrincipal 'msDS-AllowedToDelegateTo' '{0} -> {1}')
        IgnoreCase = $true
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'Service account delegations' @pairs))

    # Contacts are counted, not judged: the seed makes one only with -IncludeEdgeCase. The count
    # is what shows a contact left behind after a teardown, which no other check here can see.
    $contactCount = 0
    if ($rootExists) {
        $contactQuery = @{
            LDAPFilter = '(objectClass=contact)'
            SearchBase = $seedRoot
            Properties = 'adminDescription'
            ErrorAction = 'Stop'
        }
        $contactCount = @(Get-ADObject @contactQuery | Select-ADTestOwnedObject -Kind contact).Count
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'Contacts' -FoundCount $contactCount))

    # --- Password policies -----------------------------------------------------------------
    # They live in a container of the domain's own, so the tag is the whole proof, as at teardown.
    # A tagged policy without the prefix is the one -IncludeEdgeCase makes, which is not judged.
    $policyRows = & $read 'ADPasswordPolicies.csv'
    $expected = @($policyRows | ForEach-Object { & $prefixed $_.Name })
    $allPolicies = @(Get-ADFineGrainedPasswordPolicy -Filter '*' -Properties 'adminDescription' -ErrorAction Stop)
    $policies = @($allPolicies | Where-Object {
            $_.adminDescription -eq $marker.Tag -and
            ([string]$_.Name).StartsWith($marker.Prefix, [StringComparison]::OrdinalIgnoreCase)
        })
    foreach ($stray in @($allPolicies | Where-Object {
                $_.Name -in $expected -and $_.adminDescription -ne $marker.Tag
            })) {
        Write-Warning ("The password policy '$($stray.Name)' does not carry $($marker.Tag) in " +
            'adminDescription, so this module cannot prove it created it. It is counted as missing.')
    }
    $found = @($policies | ForEach-Object { [string]$_.Name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Password policies' -Expected $expected -Found $found -IgnoreCase))

    # The group is read from the data, not from what exists, so a group that was deleted fails here
    # at the first verification, and a repair runs the policies step in the same pass as the groups.
    # A subject is named only when it is a seeded group: one elsewhere can have the same name.
    $groupNameByDn = @{}
    foreach ($group in $groups) {
        $groupNameByDn[([string]$group.DistinguishedName).ToLowerInvariant()] = [string]$group.Name
    }
    $expectedSubjects = @(foreach ($row in $policyRows) {
            '{0} <- {1}' -f (& $prefixed $row.Name), (& $prefixed $row.AppliesToGroup)
        })
    $foundSubjects = @(foreach ($policy in $policies) {
            foreach ($subject in @($policy.AppliesTo | Where-Object { $_ })) {
                $subjectName = $groupNameByDn[([string]$subject).ToLowerInvariant()]
                if ($subjectName) { '{0} <- {1}' -f $policy.Name, $subjectName }
            }
        })
    $pairs = @{ Expected = $expectedSubjects; Found = $foundSubjects; IgnoreCase = $true; MissingOnly = $true }
    $checks.Add((New-TestEnvironmentCheck -Name 'Password policy subjects' @pairs))

    # --- DNS -------------------------------------------------------------------------------
    $dnsAvailable = $true
    try {
        Import-Module DnsServer -ErrorAction Stop -Verbose:$false
    } catch {
        $dnsAvailable = $false
        Write-Warning ('The DnsServer module is not available, so the DNS zones and records are not ' +
            "checked: $($_.Exception.Message)")
        $checks.Add((New-TestEnvironmentCheck -Name 'DNS zones' -Unread))
        $checks.Add((New-TestEnvironmentCheck -Name 'DNS records' -Unread))
    }
    if ($dnsAvailable) {
        $dnsTarget = @{}
        if ($script:ADConnection -and $script:ADConnection.PSObject.Properties['Server'] -and
            $script:ADConnection.Server) {
            $dnsTarget['ComputerName'] = $script:ADConnection.Server
        }

        $recordText = { param($zoneName, $record)
            '{0}: {1} {2} {3}' -f $zoneName, $record.Name, $record.Type, $record.Value
        }
        $foundZones = [System.Collections.Generic.List[string]]::new()
        $foundRecords = [System.Collections.Generic.List[string]]::new()
        $unreadZones = [System.Collections.Generic.List[string]]::new()
        foreach ($zoneName in $zone.Forward, $zone.Reverse) {
            $zoneLookup = @{ ZoneName = $zoneName; DomainDN = $domain.DomainDN; ForestDN = $domain.ForestDN }
            $zoneObject = Get-ADTestDnsZoneObject @zoneLookup
            if (-not $zoneObject) { continue }
            if ($zoneObject.adminDescription -ne $marker.Tag) {
                Write-Warning ("The DNS zone '$zoneName' does not carry $($marker.Tag) in adminDescription, so " +
                    'this module cannot prove it created it. It is counted as missing.')
                continue
            }
            $foundZones.Add($zoneName)
            try {
                foreach ($record in @(Get-ADTestDnsRecord -ZoneName $zoneName @dnsTarget)) {
                    $foundRecords.Add((& $recordText $zoneName $record))
                }
            } catch {
                $warning = @{
                    What = "the records of the DNS zone '$zoneName'"
                    Reason = Get-TestErrorMessage -ErrorRecord $_
                    NotFound = Test-ADTestNotFoundError -ErrorRecord $_
                }
                if (-not $warning.NotFound) { $unreadZones.Add($zoneName) }
                Write-TestPartialReadWarning @warning
            }
        }
        $zoneSet = @{ Expected = @($zone.Forward, $zone.Reverse); Found = $foundZones; IgnoreCase = $true }
        $checks.Add((New-TestEnvironmentCheck -Name 'DNS zones' @zoneSet))

        $seedRecords = @(Get-ADTestSeedDnsRecord -Zone $zone)
        $records = @{
            Expected = @($seedRecords | ForEach-Object { & $recordText $zone[$_.Kind] $_ })
            Found = $foundRecords
            Unknown = @($seedRecords | Where-Object { $unreadZones.Contains($zone[$_.Kind]) } |
                    ForEach-Object { & $recordText $zone[$_.Kind] $_ })
            IgnoreCase = $true
        }
        $checks.Add((New-TestEnvironmentPartialCheck -Name 'DNS records' @records))
    }

    # --- Memberships -----------------------------------------------------------------------
    if (-not $SkipMembership -and $rootExists) {
        $groupByName = @{}
        foreach ($group in $groups) {
            if ($group.Name) { $groupByName[([string]$group.Name).ToLowerInvariant()] = $group }
        }

        # A group is a parent in the rows of others as well, so its pairs are found again by its name.
        $expectedByGroup = [System.Collections.Generic.Dictionary[string, object]]::new(
            [System.StringComparer]::OrdinalIgnoreCase)
        $expect = {
            param($GroupName, $MemberDn)
            if (-not $expectedByGroup.ContainsKey($GroupName)) {
                $expectedByGroup[$GroupName] = [System.Collections.Generic.List[string]]::new()
            }
            $expectedByGroup[$GroupName].Add(('{0} <- {1}' -f $GroupName, $MemberDn))
        }
        $unreadGroups = [System.Collections.Generic.List[string]]::new()
        $foundPairs = [System.Collections.Generic.List[string]]::new()
        $read = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $collect = {
            param($GroupName)
            if (-not $read.Add($GroupName)) { return }
            $group = $groupByName[$GroupName.ToLowerInvariant()]
            if (-not $group) { return }
            try {
                foreach ($member in @(Get-ADGroupMember -Identity $group.DistinguishedName -ErrorAction Stop)) {
                    if ($member.DistinguishedName) {
                        $foundPairs.Add(('{0} <- {1}' -f $GroupName, [string]$member.DistinguishedName))
                    }
                }
            } catch {
                $warning = @{
                    What = "the members of '$GroupName'"
                    Reason = Get-TestErrorMessage -ErrorRecord $_
                    NotFound = Test-ADTestNotFoundError -ErrorRecord $_
                }
                if (-not $warning.NotFound) { $unreadGroups.Add($GroupName) }
                Write-TestPartialReadWarning @warning
            }
        }

        foreach ($row in $groupRows) {
            $groupName = & $prefixed $row.GroupName

            # The rule, evaluated over the seeded directory exactly as the seed evaluated it.
            $ruleMembers = @(Resolve-ADTestGroupMember -Rule $row -SeedRoot $seedRoot)
            foreach ($member in $ruleMembers) {
                & $expect $groupName ([string]$member.DistinguishedName)
            }
            if ($ruleMembers.Count -gt 0) { & $collect $groupName }

            # Nesting, from the child's row: the child group is a member of each parent it names.
            $child = $groupByName[$groupName.ToLowerInvariant()]
            $parentNames = @([string]$row.MemberOfGroup -split ';' | ForEach-Object { $_.Trim() } |
                    Where-Object { $_ })
            foreach ($parentName in $parentNames) {
                $parentGroupName = & $prefixed $parentName
                $childDn = if ($child) {
                    [string]$child.DistinguishedName
                } else {
                    "CN=$groupName,OU=Groups,$seedRoot"
                }
                & $expect $parentGroupName $childDn
                & $collect $parentGroupName
            }
        }
        $pairs = @{
            Expected = @($expectedByGroup.Values | ForEach-Object { $_ })
            Found = $foundPairs
            Unknown = @($unreadGroups | ForEach-Object { $expectedByGroup[$_] })
            IgnoreCase = $true
        }
        $checks.Add((New-TestEnvironmentPartialCheck -Name 'Group memberships' @pairs))
    }

    $verification = @{
        Provider = 'AD'
        Target = $domain.DNSName
        Check = $checks.ToArray()
        Quiet = $Quiet
    }
    return New-TestEnvironmentVerification @verification
}
