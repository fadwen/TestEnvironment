function Test-AuthentikEnvironment {
    <#
    .SYNOPSIS
        Verifies that the seeded Authentik instance matches the seed data
    .DESCRIPTION
        Reads the users, groups and applications the module owns in the connected instance, the
        same way teardown finds them, and compares them with the seed files: every seeded username,
        group name and application name should be present, nothing the module owns should be there
        that the data does not describe, every user's name should match the data by codepoint, every
        user should have the manager the data names in the labManager attribute, every group a user
        row lists should hold that user, and every group should have the parents that its row names.

        Names are compared ordinally, not with -eq, because a decomposed and a precomposed name are
        equal to -eq and different on the wire; a name that came back mangled is the fault this
        exists to catch.

        Every other seeded type - providers, entitlements, scope mappings, roles, outposts,
        certificates, flows, stages, policies, notification rules and transports, tokens and
        invitations - is counted and reported without a verdict, because its rows do not map one
        to one onto objects. A type that could not be read has a check of the kind Unread, with a
        warning that gives the reason, and takes no part in the verdict.
    .PARAMETER SkipMembership
        Do not compare group memberships or the nesting of the groups
    .PARAMETER Quiet
        Return the result without writing to the console
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentVerification. Passed is $true when every check passed.
    .EXAMPLE
        Test-AuthentikEnvironment

        Prints one line per check and returns the result.
    .EXAMPLE
        (Test-AuthentikEnvironment -Quiet).Checks | Where-Object { $_.Passed -eq $false }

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

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection
    $dataPath = Get-AuthentikDataPath
    $checks = [System.Collections.Generic.List[object]]::new()

    $read = { param($file) @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath $file) -Encoding UTF8) }
    $prefixed = { param($name) '{0}{1}' -f $marker.Prefix, $name }

    # --- Users -----------------------------------------------------------------------------
    $userRows = & $read 'AuthentikUsers.csv'
    $users = @(Get-AuthentikSeededObject -Type Users -Connection $connection)
    $expected = @($userRows | ForEach-Object { $_.Username })
    $found = @($users | ForEach-Object { [string]$_.username })
    $checks.Add((New-TestEnvironmentCheck -Name 'Users' -Expected $expected -Found $found))

    $userByName = @{}
    foreach ($user in $users) { if ($user.username) { $userByName[[string]$user.username] = $user } }
    $compared = 0
    $mismatch = foreach ($row in $userRows) {
        $user = $userByName[$row.Username]
        if (-not $user) { continue }
        $compared++
        if (-not [string]::Equals([string]$user.name, [string]$row.Name, [StringComparison]::Ordinal)) {
            "{0}: '{1}' should be '{2}'" -f $row.Username, $user.name, $row.Name
        }
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User names' -Compared $compared -Mismatch @($mismatch)))

    $pairs = @{
        Expected = @($userRows | Where-Object { $_.Manager } |
                ForEach-Object { '{0} <- {1}' -f $_.Username, $_.Manager })
        Found = @(foreach ($user in $users) {
                $property = $user.attributes.PSObject.Properties['labManager']
                if ($null -ne $property -and $property.Value) {
                    '{0} <- {1}' -f $user.username, $property.Value
                }
            })
        MissingOnly = $true
    }
    $checks.Add((New-TestEnvironmentCheck -Name 'User managers' @pairs))

    # --- Groups and applications -----------------------------------------------------------
    $groupRows = & $read 'AuthentikGroups.csv'
    $groups = @(Get-AuthentikSeededObject -Type Groups -Connection $connection)
    $expected = @($groupRows | ForEach-Object { & $prefixed $_.DisplayName })
    $found = @($groups | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Groups' -Expected $expected -Found $found))

    $applicationRows = & $read 'AuthentikApplications.csv'
    $applications = @(Get-AuthentikSeededObject -Type Applications -Connection $connection)
    $expected = @($applicationRows | ForEach-Object { & $prefixed $_.Name })
    $found = @($applications | ForEach-Object { [string]$_.name })
    $checks.Add((New-TestEnvironmentCheck -Name 'Applications' -Expected $expected -Found $found))

    # --- Memberships -----------------------------------------------------------------------
    if (-not $SkipMembership) {
        # A user row names its groups by their row key; the instance names them by their prefixed
        # display name and holds them on the user as primary keys.
        $groupNameByKey = @{}
        foreach ($row in $groupRows) { $groupNameByKey[$row.Name] = & $prefixed $row.DisplayName }
        $groupNameByPk = @{}
        foreach ($group in $groups) { $groupNameByPk[[string]$group.pk] = [string]$group.name }

        $expectedPairs = [System.Collections.Generic.List[string]]::new()
        $foundPairs = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $userRows) {
            foreach ($key in @($row.Groups -split ';' | Where-Object { $_ })) {
                $groupName = if ($groupNameByKey.ContainsKey($key)) {
                    $groupNameByKey[$key]
                } else {
                    & $prefixed $key
                }
                $expectedPairs.Add(('{0} <- {1}' -f $groupName, $row.Username))
            }
        }
        foreach ($user in $users) {
            foreach ($pk in @($user.groups)) {
                $groupName = $groupNameByPk[[string]$pk]
                if ($groupName) { $foundPairs.Add(('{0} <- {1}' -f $groupName, [string]$user.username)) }
            }
        }
        $pairs = @{ Expected = $expectedPairs; Found = $foundPairs; MissingOnly = $true }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group memberships' @pairs))

        # Nesting. A group holds the primary keys of its direct parents, and one that has none may come
        # without the property.
        $pairs = @{
            Expected = @(foreach ($row in $groupRows) {
                    foreach ($key in @($row.Parent -split ';' | Where-Object { $_ })) {
                        '{0} <- {1}' -f $groupNameByKey[$key], $groupNameByKey[$row.Name]
                    }
                })
            Found = @(foreach ($group in $groups) {
                    $property = $group.PSObject.Properties['parents']
                    foreach ($pk in @(if ($null -ne $property) { $property.Value })) {
                        $parentName = $groupNameByPk[[string]$pk]
                        if ($parentName) { '{0} <- {1}' -f $parentName, [string]$group.name }
                    }
                })
            MissingOnly = $true
        }
        $checks.Add((New-TestEnvironmentCheck -Name 'Group nesting' @pairs))
    }

    # --- Everything else, counted ----------------------------------------------------------
    foreach ($type in 'Providers', 'Entitlements', 'ScopeMappings', 'Roles', 'Outposts', 'Certificates', 'Flows',
        'Stages', 'Policies', 'NotificationRules', 'NotificationTransports', 'Tokens', 'Invitations') {
        try {
            $count = @(Get-AuthentikSeededObject -Type $type -Connection $connection).Count
            $checks.Add((New-TestEnvironmentCheck -Name $type -FoundCount $count))
        } catch {
            Write-Warning "Could not count the seeded $type`: $($_.Exception.Message)"
            $checks.Add((New-TestEnvironmentCheck -Name $type -Unread))
        }
    }

    $verification = @{
        Provider = 'Authentik'
        Target = $connection.BaseUrl
        Check = $checks.ToArray()
        Quiet = $Quiet
    }
    return New-TestEnvironmentVerification @verification
}
