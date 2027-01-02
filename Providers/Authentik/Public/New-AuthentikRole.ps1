function New-AuthentikRole {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Authentik RBAC roles and assigns them to groups
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('AuthentikRoleResult')]
    param(
        [Parameter()]
        [string[]]$RoleName,

        [Parameter()]
        [switch]$SkipGroups,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikRoles.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($RoleName) {
        $rows = @($rows | Where-Object { $RoleName -contains $_.Name })
        $unknown = @($RoleName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikRoleResult'
        TotalRoles = $rows.Count
        CreatedRoles = 0
        UpdatedRoles = 0
        PermissionsAssigned = 0
        GroupsAssigned = 0
        Roles = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Roles @listArgs)) {
            $existingByName[[string]$existing.name] = $existing
        }

        $groupByKey = @{}
        if (-not $SkipGroups) {
            foreach ($group in (Get-AuthentikSeededObject -Type Groups @listArgs)) {
                if ($group.attributes.PSObject.Properties['labKey']) {
                    $groupByKey[[string]$group.attributes.labKey] = $group
                }
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $roles = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.DisplayName

        if (-not $PSCmdlet.ShouldProcess($name, 'Create Authentik role')) { continue }

        try {
            $role = $null
            if ($existingByName.ContainsKey($name)) {
                $role = $existingByName[$name]
                $result.UpdatedRoles++
                Write-Verbose "Role $name already exists"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/rbac/roles/'
                    Body = @{ name = $name }
                    Connection = $connection
                }
                $role = Invoke-AuthentikRequest @requestArgs
                $result.CreatedRoles++
                Write-Verbose "Created role $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to create role '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikRoleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # The role stands from here on, so it is in the result whatever becomes of its permissions and groups.
        $seededRole = [PSCustomObject]@{
            PSTypeName = 'AuthentikRole'
            Id = [string]$role.pk
            Key = $row.Name
            Name = $name
            Permissions = @()
            Groups = @()
        }
        $roles.Add($seededRole)

        # Global permissions, by codename. Assigning one already held is not an error.
        $permissions = @($row.Permissions -split ';' | Where-Object { $_ })
        if ($permissions.Count -gt 0) {
            try {
                $requestArgs = @{
                    Method = 'POST'
                    Path = "/rbac/permissions/assigned_by_roles/$($role.pk)/assign/"
                    Body = @{ permissions = $permissions }
                    Connection = $connection
                }
                $null = Invoke-AuthentikRequest @requestArgs
                $result.PermissionsAssigned += $permissions.Count
                $seededRole.Permissions = $permissions
            } catch {
                $errorArgs = @{
                    Message = ("Role '$name' exists, but its permissions could not be assigned: " +
                        $_.Exception.Message)
                    ErrorId = 'AuthentikRolePermissionNotAssigned'
                    TargetObject = $name
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }

        if ($SkipGroups) { continue }
        $assigned = [System.Collections.Generic.List[string]]::new()
        foreach ($key in @($row.Groups -split ';' | Where-Object { $_ })) {
            if (-not $groupByKey.ContainsKey($key)) {
                $message = ("Role '$name' names group '$key', which does not exist, or is not one the seed " +
                    'may use. Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }
            $group = $groupByKey[$key]
            $current = @($group.roles | ForEach-Object { [string]$_ })
            if ($current -notcontains [string]$role.pk) {
                try {
                    $requestArgs = @{
                        Method = 'PATCH'
                        Path = "/core/groups/$($group.pk)/"
                        Body = @{ roles = @($current + [string]$role.pk) }
                        Connection = $connection
                    }
                    $null = Invoke-AuthentikRequest @requestArgs
                    $group.roles = @($current + [string]$role.pk)
                } catch {
                    $errorArgs = @{
                        Message = ("Role '$name' exists, but could not be given to group '${key}': " +
                            $_.Exception.Message)
                        ErrorId = 'AuthentikRoleGroupNotAssigned'
                        TargetObject = $name
                        InnerException = $_.Exception
                    }
                    Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                    continue
                }
            }
            $assigned.Add($key)
            $result.GroupsAssigned++
        }
        $seededRole.Groups = $assigned.ToArray()
    }

    $result.Roles = $roles.ToArray()

    Write-Verbose ("Roles: $($result.CreatedRoles) created, $($result.UpdatedRoles) existing, " +
        "$($result.PermissionsAssigned) permissions, $($result.GroupsAssigned) group assignments, " +
        "$($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
