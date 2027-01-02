function New-AuthentikGroup {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Authentik groups, nested as the seed data describes
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikGroupResult')]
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

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikGroups.csv'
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
        PSTypeName = 'AuthentikGroupResult'
        TotalGroups = $rows.Count
        CreatedGroups = 0
        UpdatedGroups = 0
        Groups = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # Groups that already exist, keyed by CSV key, so a parent created in an earlier run or
    # earlier in this loop resolves to its pk.
    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $pkByKey = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Groups @listArgs)) {
            if ($existing.attributes.PSObject.Properties['labKey']) {
                $pkByKey[[string]$existing.attributes.labKey] = [string]$existing.pk
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $groups = [System.Collections.Generic.List[object]]::new()
    $index = 0

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.DisplayName
        $index++
        $progressArgs = @{
            Activity = 'Seeding groups'
            Status = "$index of $($rows.Count): $name"
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $rows.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        $action = if ($pkByKey.ContainsKey($row.Name)) { 'update' } else { 'create' }
        if (-not $PSCmdlet.ShouldProcess($name, 'Create Authentik group')) { continue }

        $missingParents = [System.Collections.Generic.List[string]]::new()
        try {
            $parents = [System.Collections.Generic.List[string]]::new()
            $foundParents = [System.Collections.Generic.List[string]]::new()
            foreach ($parentKey in $parentsOf[$row.Name]) {
                if ($pkByKey.ContainsKey($parentKey)) {
                    $parents.Add($pkByKey[$parentKey])
                    $foundParents.Add($parentKey)
                } else {
                    $missingParents.Add($parentKey)
                }
            }

            $attributes = [ordered]@{}
            $attributes[$marker.Attribute] = $marker.Tag
            $attributes['labKey'] = $row.Name
            $attributes['labCategory'] = $row.Category
            $attributes['labDescription'] = $row.Description

            $body = @{
                name = $name
                is_superuser = $false
                parents = $parents.ToArray()
                attributes = $attributes
            }

            $group = $null
            if ($pkByKey.ContainsKey($row.Name)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/core/groups/$($pkByKey[$row.Name])/"
                    Body = $body
                    Connection = $connection
                }
                $group = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedGroups++
                Write-Verbose "Updated group $name"
            } else {
                $requestArgs = @{ Method = 'POST'; Path = '/core/groups/'; Body = $body; Connection = $connection }
                $group = Invoke-AuthentikRequest @requestArgs
                $result.CreatedGroups++
                Write-Verbose "Created group $name"
            }

            $pkByKey[$row.Name] = [string]$group.pk

            $groups.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikGroup'
                    Id = [string]$group.pk
                    Key = $row.Name
                    Name = $name
                    Parent = $foundParents -join ';'
                    Category = $row.Category
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action group '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikGroupNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # Said once the group stands, because a group that was refused is not one without a parent.
        foreach ($parentKey in $missingParents) {
            $message = ("Group '$name' names parent '$parentKey', which does not exist, or is not one the " +
                'seed may use. Left without it.')
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
        }
    }

    $result.Groups = $groups.ToArray()
    Write-TestProgress -Activity 'Seeding groups' -Completed -ShowProgress:$ShowProgress

    Write-Verbose ("Groups: $($result.CreatedGroups) created, $($result.UpdatedGroups) updated, " +
        "$($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
