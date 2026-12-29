function New-PingOneGroup {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded groups, nests them, and gives the dynamic ones their filters
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('PingOneGroupResult')]
    param(
        [Parameter()]
        [string[]]$Key,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-PingOneConnection
    # Every listing below is a paged GET on this connection.
    $listing = @{ Method = 'GET'; Paginate = $true; Connection = $connection; ErrorAction = 'Stop' }
    $marker = Get-PingOneSeedMarker -Prefix $connection.Prefix

    $dataFile = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOneGroups.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($Key) { $rows = @($rows | Where-Object { $Key -contains $_.Key }) }

    $populationNameByKey = @{}
    $dataFile = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOnePopulations.csv'
    foreach ($populationRow in @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)) {
        $nameArgs = @{
            Key = $populationRow.Name
            Kind = 'DisplayName'
            Connection = $connection
        }
        $populationNameByKey[$populationRow.Key] = Resolve-PingOneSeedName @nameArgs
    }
    try {
        $populationId = @{}
        foreach ($population in (Invoke-PingOneRequest @listing -Path 'populations')) {
            $populationId[[string]$population.name] = $population.id
        }

        $groupByName = @{}
        foreach ($group in (Invoke-PingOneRequest @listing -Path 'groups')) {
            $groupByName[[string]$group.name] = $group
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $created = [System.Collections.Generic.List[object]]::new()
    $reused = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $idByKey = @{}

    foreach ($row in $rows) {
        $name = Resolve-PingOneSeedName -Key $row.Name -Kind DisplayName -Connection $connection

        if ($groupByName.ContainsKey($name)) {
            Write-Verbose "Group $name already exists; reusing"
            $idByKey[$row.Key] = $groupByName[$name].id
            $reused.Add([PSCustomObject]@{
                    PSTypeName = 'PingOneGroup'
                    Key = $row.Key
                    Name = $name
                    Id = $groupByName[$name].id
                    Filter = $groupByName[$name].userFilter
                })
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($name, 'Create PingOne group')) { continue }

        $body = @{
            name = $name
            description = '{0} {1}' -f $row.Description, $marker.Tag
        }

        # A group scoped to a population.
        $scopedPopulationId = $null
        if ($row.Population) {
            $scopedName = $populationNameByKey[$row.Population]
            if ($scopedName -and $populationId.ContainsKey($scopedName)) {
                $scopedPopulationId = $populationId[$scopedName]
            } else {
                $message = ("Population '$($row.Population)' for group $name does not exist; " +
                    'run New-PingOnePopulation first')
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
        }

        # The filter column names a shape rather than holding raw SCIM, because the population
        # ids it has to reference do not exist until the seed runs.
        switch ($row.UserFilter) {
            'population' {
                $body['userFilter'] = 'population.id eq "{0}"' -f $scopedPopulationId
            }
            'nobody' {
                # Valid, and matches no one. The username can never exist, because PingOne
                # refuses a username containing a space.
                $body['userFilter'] = 'username eq "{0}nobody matches this"' -f $marker.Prefix
            }
            default {
                if ($scopedPopulationId) { $body['population'] = @{ id = $scopedPopulationId } }
            }
        }

        try {
            $result = Invoke-PingOneRequest -Method POST -Path 'groups' -Body $body -Connection $connection
            $idByKey[$row.Key] = $result.id
            $created.Add([PSCustomObject]@{
                    PSTypeName = 'PingOneGroup'
                    Key = $row.Key
                    Name = $name
                    Id = $result.id
                    Filter = $body['userFilter']
                })
            Write-Verbose "Created group $name"
        } catch {
            $message = "Could not create group ${name}: $($_.Exception.Message)"
            Add-TestStepFailure -ErrorList $errors -Message $message
        }
    }

    # Nesting, once every group in the step exists, so the order of rows cannot matter.
    $nestingsApplied = 0
    foreach ($row in $rows) {
        if (-not $row.Parent) { continue }

        $childId = $idByKey[$row.Key]
        $parentId = $idByKey[$row.Parent]
        if (-not $parentId) {
            $dataFile = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOneGroups.csv'
            $parentRow = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8 |
                    Where-Object -Property Key -EQ -Value $row.Parent)
            if ($parentRow) {
                $parentKey = $parentRow[0].Name
                $parentName = Resolve-PingOneSeedName -Key $parentKey -Kind DisplayName -Connection $connection
                if ($groupByName.ContainsKey($parentName)) { $parentId = $groupByName[$parentName].id }
            }
        }

        # A preview made neither group, so there a missing one is no error.
        if ((-not $childId -or -not $parentId) -and -not $WhatIfPreference) {
            $message = "Could not nest '$($row.Key)' in '$($row.Parent)': one of them does not exist"
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }

        if (-not $PSCmdlet.ShouldProcess("$($row.Key) -> $($row.Parent)", 'Nest PingOne group')) { continue }

        try {
            $requestArgs = @{
                Method = 'POST'
                Path = "groups/$childId/memberOfGroups"
                Body = @{ id = $parentId }
                Connection = $connection
                IgnoreError = 'UNIQUENESS_VIOLATION'
            }
            $null = Invoke-PingOneRequest @requestArgs
            $nestingsApplied++
        } catch {
            $message = "Could not nest '$($row.Key)' in '$($row.Parent)': $($_.Exception.Message)"
            Add-TestStepFailure -ErrorList $errors -Message $message
        }
    }

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'PingOneGroupResult'
            TotalGroups = @($rows).Count
            CreatedGroups = $created.Count
            ReusedGroups = $reused.Count
            NestingsApplied = $nestingsApplied
            Groups = (@($created) + @($reused))
            Errors = $errors.ToArray()
        }
    }
}
