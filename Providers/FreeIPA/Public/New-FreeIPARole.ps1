function New-FreeIPARole {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded permissions, privileges and roles
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPARoleResult')]
    param(
        [Parameter()]
        [string[]]$RoleName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection
    $dataPath = Get-FreeIPADataPath

    $permissionFile = Join-Path -Path $dataPath -ChildPath 'FreeIPAPermissions.csv'
    $permissionRows = @(Import-Csv -LiteralPath $permissionFile -Encoding UTF8)
    $privilegeFile = Join-Path -Path $dataPath -ChildPath 'FreeIPAPrivileges.csv'
    $privilegeRows = @(Import-Csv -LiteralPath $privilegeFile -Encoding UTF8)
    $rolePath = Join-Path -Path $dataPath -ChildPath 'FreeIPARoles.csv'
    $roleRows = @(Import-Csv -LiteralPath $rolePath -Encoding UTF8)
    if ($RoleName) {
        $roleRows = @($roleRows | Where-Object { $RoleName -contains $_.Name })
        $unknown = @($RoleName | Where-Object { $roleRows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $rolePath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPARoleResult'
        TotalRoles = $roleRows.Count
        CreatedRoles = 0
        UpdatedRoles = 0
        PermissionsCreated = 0
        PrivilegesCreated = 0
        MembershipsApplied = 0
        Roles = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }
    $resolve = { param($keys, $kind) @(& $split $keys | ForEach-Object { Resolve-FreeIPASeedName -Key $_ -Kind $kind -Marker $marker -Connection $connection }) }
    $describe = { param($text) ('{0} {1}' -f $text, $marker.Marker).Trim() }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingPermissions = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type Permissions @listArgs)) {
            $existingPermissions[[string](@($entry.cn)[0])] = $entry
        }
        $existingPrivileges = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type Privileges @listArgs)) {
            $existingPrivileges[[string](@($entry.cn)[0])] = $entry
        }
        $existingRoles = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type Roles @listArgs)) {
            $existingRoles[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Permissions ----------------------------------------------------------------------------
    foreach ($row in $permissionRows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA permission')) { continue }
        $action = if ($existingPermissions.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{
                ipapermright = [object[]]@(& $split $row.Rights)
                type = $row.Type
            }
            if ($row.Attributes) { $options['attrs'] = [object[]]@(& $split $row.Attributes) }
            if ($row.Filter) { $options['extratargetfilter'] = [object[]]@($row.Filter.Replace('{tag}', $marker.Tag).Replace('{prefix}', $marker.NamePrefix)) }

            if ($existingPermissions.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'permission_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
            } else {
                $null = Invoke-FreeIPARequest -Method 'permission_add' -Arguments $name -Options $options -Connection $connection
                $result.PermissionsCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action permission '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAPermissionNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    # --- Privileges -----------------------------------------------------------------------------
    foreach ($row in $privilegeRows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA privilege')) { continue }
        $action = if ($existingPrivileges.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($existingPrivileges.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'privilege_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
            } else {
                $null = Invoke-FreeIPARequest -Method 'privilege_add' -Arguments $name -Options $options -Connection $connection
                $result.PrivilegesCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action privilege '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAPrivilegeNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }
        $memberArgs = @{
            Method = 'privilege_add_permission'
            Name = $name
            Members = @{ permission = @(& $resolve $row.Permissions 'Name') }
            Action = "add permissions to privilege '$name'"
            ErrorId = 'FreeIPARoleMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed
    }

    # --- Roles ----------------------------------------------------------------------------------
    $roles = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $roleRows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA role')) { continue }
        $action = if ($existingRoles.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($existingRoles.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'role_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedRoles++
            } else {
                $null = Invoke-FreeIPARequest -Method 'role_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedRoles++
                Write-Verbose "Created role $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action role '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPARoleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $memberArgs = @{
            Method = 'role_add_privilege'
            Name = $name
            Members = @{ privilege = @(& $resolve $row.Privileges 'Name') }
            Action = "add privileges to role '$name'"
            ErrorId = 'FreeIPARoleMemberNotAdded'
            Connection = $connection
        }
        $privileges = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $privileges.Completed

        $memberArgs = @{
            Method = 'role_add_member'
            Name = $name
            Members = @{
                user = @(& $split $row.Users)
                group = @(& $resolve $row.Groups 'Name')
                host = @(& $resolve $row.Hosts 'Host')
            }
            Action = "add members to role '$name'"
            ErrorId = 'FreeIPARoleMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed

        $held = @(foreach ($key in (& $split $row.Privileges)) {
                if (-not $privileges.Refused.Contains([string](& $resolve $key 'Name'))) { $key }
            })
        $roles.Add([PSCustomObject]@{ Key = $row.Name; Name = $name; Privileges = $held })
    }

    $result.Roles = $roles.ToArray()
    Write-Verbose "RBAC: $($result.PermissionsCreated) permissions, $($result.PrivilegesCreated) privileges, $($result.CreatedRoles) roles created, $($result.UpdatedRoles) updated, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
