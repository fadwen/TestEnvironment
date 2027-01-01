function New-FreeIPAGroup {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded FreeIPA groups, nested as Data\FreeIPAGroups.csv describes
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAGroupResult')]
    param(
        [Parameter()]
        [string[]]$GroupName,

        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPAGroups.csv'
    $allRows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    $rows = $allRows

    if ($Tier) { $rows = @($rows | Where-Object { $Tier -contains $_.Tier }) }
    if ($GroupName) {
        $rows = @($allRows | Where-Object { $GroupName -contains $_.Name })
        $unknown = @($GroupName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    # Depth from the full CSV, not the selection, so a partial rebuild still creates a parent
    # before its child when both are selected. A group can name more than one parent, so the
    # depth is the longest path up, and the walk is bounded in case the CSV ever holds a cycle.
    $parentsOf = @{}
    foreach ($row in $allRows) { $parentsOf[$row.Name] = @($row.Parent -split ';' | Where-Object { $_ }) }
    $depthOf = {
        param($key)
        $depth = 0
        $frontier = @($parentsOf[$key])
        while ($frontier.Count -gt 0 -and $depth -lt 20) {
            $depth++
            $frontier = @($frontier | ForEach-Object { if ($parentsOf.ContainsKey($_)) { $parentsOf[$_] } })
        }
        $depth
    }
    $rows = @($rows | Sort-Object -Property @{ Expression = { & $depthOf $_.Name } }, Name)

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAGroupResult'
        TotalGroups = $rows.Count
        CreatedGroups = 0
        UpdatedGroups = 0
        NestingsApplied = 0
        ManagersApplied = 0
        ManagersDeferred = 0
        Groups = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($group in (Get-FreeIPASeededObject -Type Groups @listArgs)) {
            $existing[[string](@($group.cn)[0])] = $group
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }
    $groups = [System.Collections.Generic.List[object]]::new()
    $created = @{}
    # The parents that the realm put each one under, by its name.
    $nestedIn = @{}
    $index = 0

    foreach ($row in $rows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        $index++
        $progressArgs = @{
            Activity = 'Seeding groups'
            Status = "$index of $($rows.Count): $name"
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $rows.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA group')) { continue }

        try {
            $description = ('{0} {1}' -f $row.Description, $marker.Marker).Trim()

            if ($existing.ContainsKey($name)) {
                $requestArgs = @{
                    Method = 'group_mod'
                    Arguments = $name
                    Connection = $connection
                    Options = @{ description = $description }
                    IgnoreError = 'EmptyModlist'
                }
                $null = Invoke-FreeIPARequest @requestArgs
                $result.UpdatedGroups++
                Write-Verbose "Updated group $name"
            } else {
                $options = @{ description = $description }
                switch ($row.Type) {
                    'nonposix' { $options['nonposix'] = $true }
                    'external' { $options['external'] = $true }
                    default { if ($row.GidNumber -match '^\d+$') { $options['gidnumber'] = [int]$row.GidNumber } }
                }
                $null = Invoke-FreeIPARequest -Method 'group_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedGroups++
                Write-Verbose "Created group $name"
            }

            $created[$row.Name] = $name
            $nestedIn[$name] = [System.Collections.Generic.List[string]]::new()
            $groups.Add([PSCustomObject]@{
                    Key = $row.Name
                    Name = $name
                    Type = $row.Type
                    Parents = @()
                    Category = $row.Category
                })
        } catch {
            $message = "Failed to create group '$name': $($_.Exception.Message)"
            $result.Errors.Add($message)
            Write-Error $message
        }
    }

    Write-TestProgress -Activity 'Seeding groups' -Completed -ShowProgress:$ShowProgress

    # Nesting, one call per parent, naming every child that exists. A parent outside the
    # selection is fine if it already exists in the realm; one that does not is skipped.
    $childrenOf = @{}
    $keyOfParent = @{}
    foreach ($row in $rows) {
        if (-not $created.ContainsKey($row.Name)) { continue }
        foreach ($parentKey in $parentsOf[$row.Name]) {
            $parentName = Resolve-FreeIPASeedName -Key $parentKey -Marker $marker -Connection $connection
            if (-not ($created.ContainsKey($parentKey) -or $existing.ContainsKey($parentName))) {
                $message = ("Group '$($created[$row.Name])' names parent '$parentKey', which does not exist. " +
                    'Left unnested.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }
            if (-not $childrenOf.ContainsKey($parentName)) { $childrenOf[$parentName] = [System.Collections.Generic.List[string]]::new() }
            $childrenOf[$parentName].Add($created[$row.Name])
            $keyOfParent[$parentName] = $parentKey
        }
    }

    foreach ($parentName in ($childrenOf.Keys | Sort-Object)) {
        if (-not $PSCmdlet.ShouldProcess($parentName, "Nest $($childrenOf[$parentName].Count) member group(s)")) { continue }
        try {
            $memberArgs = @{
                Method = 'group_add_member'
                Name = $parentName
                Members = @{ group = $childrenOf[$parentName] }
                Connection = $connection
            }
            $added = Add-FreeIPAMember @memberArgs
        } catch {
            $message = "Failed to nest under '$parentName': $($_.Exception.Message)"
            $result.Errors.Add($message)
            Write-Error $message
            continue
        }
        $result.NestingsApplied += $added.Completed
        foreach ($child in $childrenOf[$parentName]) {
            if (-not $added.Refused.Contains($child)) { $nestedIn[$child].Add($keyOfParent[$parentName]) }
        }
        foreach ($problem in $added.Errors) {
            $message = "Could not nest under '$parentName': $problem"
            $result.Errors.Add($message)
            Write-Error $message
        }
    }


    # Member managers: the users and groups who may change the membership without being
    # administrators. The groups are applied here, after every group exists; the users are
    # not, because the groups are seeded before the users - New-FreeIPAUser applies those
    # once the users are there, and they are counted here as deferred.
    foreach ($row in $rows) {
        if (-not $created.ContainsKey($row.Name)) { continue }
        $result.ManagersDeferred += @(& $split $row.ManagerUsers).Count
        $managers = @{
            user = @()
            group = @(& $split $row.ManagerGroups | ForEach-Object { Resolve-FreeIPASeedName -Key $_ -Marker $marker -Connection $connection })
        }
        if (($managers.user.Count + $managers.group.Count) -eq 0) { continue }
        $name = $created[$row.Name]
        if (-not $PSCmdlet.ShouldProcess($name, "Add $($managers.user.Count + $managers.group.Count) member manager(s)")) { continue }
        try {
            $managerArgs = @{
                Method = 'group_add_member_manager'
                Name = $name
                Members = $managers
                Connection = $connection
            }
            $added = Add-FreeIPAMember @managerArgs
        } catch {
            $message = "Failed to add member managers to group '$name': $($_.Exception.Message)"
            $result.Errors.Add($message)
            Write-Error $message
            continue
        }
        $result.ManagersApplied += $added.Completed
        foreach ($problem in $added.Errors) {
            $message = "Could not add a member manager to group '$name': $problem"
            $result.Errors.Add($message)
            Write-Error $message
        }
    }

    foreach ($entry in $groups) { $entry.Parents = $nestedIn[$entry.Name].ToArray() }
    $result.Groups = $groups.ToArray()

    Write-Verbose ("Groups: $($result.CreatedGroups) created, $($result.UpdatedGroups) updated, " +
        "$($result.NestingsApplied) nestings, $($result.Errors.Count) problems")

    if ($PassThru) { return Complete-TestResult -Result $result }
}
