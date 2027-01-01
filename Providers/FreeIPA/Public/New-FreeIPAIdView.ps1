function New-FreeIPAIdView {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded ID views and overrides, and applies them to hosts
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAIdViewResult')]
    param(
        [Parameter()]
        [string[]]$ViewName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection
    $dataPath = Get-FreeIPADataPath

    $viewPath = Join-Path -Path $dataPath -ChildPath 'FreeIPAIdViews.csv'
    $viewRows = @(Import-Csv -LiteralPath $viewPath -Encoding UTF8)
    $overrideFile = Join-Path -Path $dataPath -ChildPath 'FreeIPAIdOverrides.csv'
    $overrideRows = @(Import-Csv -LiteralPath $overrideFile -Encoding UTF8)
    if ($ViewName) {
        $viewRows = @($viewRows | Where-Object { $ViewName -contains $_.Name })
        $unknown = @($ViewName | Where-Object { $viewRows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $viewPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAIdViewResult'
        TotalViews = $viewRows.Count
        CreatedViews = 0
        UpdatedViews = 0
        OverridesCreated = 0
        OverridesUpdated = 0
        HostsApplied = 0
        Views = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }
    $resolve = { param($keys, $kind) @(& $split $keys | ForEach-Object { Resolve-FreeIPASeedName -Key $_ -Kind $kind -Marker $marker -Connection $connection }) }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type IdViews @listArgs)) {
            $existing[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $views = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $viewRows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA ID view')) { continue }
        $action = if ($existing.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = ('{0} {1}' -f $row.Description, $marker.Marker).Trim() }
            if ($existing.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'idview_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedViews++
            } else {
                $null = Invoke-FreeIPARequest -Method 'idview_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedViews++
                Write-Verbose "Created ID view $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action ID view '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAIdViewNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # Overrides inside the view. A user is anchored by login, a group by its name in
        # the realm, and only the fields the row fills are overridden.
        $standing = 0
        foreach ($override in ($overrideRows | Where-Object { $_.View -eq $row.Name })) {
            $isUser = $override.Kind -eq 'User'
            $anchor = $override.Anchor
            if (-not $isUser) {
                $anchor = Resolve-FreeIPASeedName -Key $override.Anchor -Marker $marker -Connection $connection
            }
            $label = '{0} override for {1} in {2}' -f $override.Kind.ToLowerInvariant(), $anchor, $name
            if (-not $PSCmdlet.ShouldProcess($label, 'Create FreeIPA ID override')) { continue }

            $fields = @{}
            if ($isUser) {
                if ($override.Login) { $fields['uid'] = $override.Login }
                if ($override.Uid -match '^\d+$') { $fields['uidnumber'] = [int]$override.Uid }
                if ($override.Gid -match '^\d+$') { $fields['gidnumber'] = [int]$override.Gid }
                if ($override.Shell) { $fields['loginshell'] = $override.Shell }
                if ($override.HomeDirectory) { $fields['homedirectory'] = $override.HomeDirectory }
                if ($override.Gecos) { $fields['gecos'] = $override.Gecos }
            } else {
                if ($override.Login) { $fields['cn'] = $override.Login }
                if ($override.Gid -match '^\d+$') { $fields['gidnumber'] = [int]$override.Gid }
            }
            if ($override.Description) { $fields['description'] = $override.Description }

            $noun = if ($isUser) { 'idoverrideuser' } else { 'idoverridegroup' }
            $outcome = 'looked up'
            try {
                $shown = Invoke-FreeIPARequest -Method "${noun}_show" -Arguments @($name, $anchor) -Connection $connection -IgnoreError 'NotFound'
                if ($shown) {
                    # Counted before the update, which can be refused and leaves the override as it was.
                    $standing++
                    $outcome = 'updated'
                    $null = Invoke-FreeIPARequest -Method "${noun}_mod" -Arguments @($name, $anchor) -Options $fields -Connection $connection -IgnoreError 'EmptyModlist'
                    $result.OverridesUpdated++
                } else {
                    $outcome = 'created'
                    $null = Invoke-FreeIPARequest -Method "${noun}_add" -Arguments @($name, $anchor) -Options $fields -Connection $connection
                    $standing++
                    $result.OverridesCreated++
                }
            } catch {
                $errorArgs = @{
                    Message = ("ID view '$name' exists, but the $label could not be ${outcome}: " +
                        $_.Exception.Message)
                    ErrorId = 'FreeIPAIdOverrideNotCreated'
                    TargetObject = $anchor
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }

        $targets = @{ host = @(& $resolve $row.Hosts 'Host'); hostgroup = @(& $resolve $row.Hostgroups 'Name') }
        $total = @($targets.Values | ForEach-Object { @($_).Count } | Measure-Object -Sum).Sum
        if ($total -gt 0 -and $PSCmdlet.ShouldProcess($name, "Apply to $total host(s) or host group(s)")) {
            $memberArgs = @{
                Method = 'idview_apply'
                Name = $name
                Members = $targets
                Action = "apply ID view '$name'"
                ErrorId = 'FreeIPAIdViewNotApplied'
                Connection = $connection
            }
            $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
            $result.HostsApplied += $added.Completed
        }

        $views.Add([PSCustomObject]@{ Key = $row.Name; Name = $name; Overrides = $standing })
    }

    $result.Views = $views.ToArray()
    Write-Verbose "ID views: $($result.CreatedViews) created, $($result.UpdatedViews) updated, $($result.OverridesCreated) overrides, $($result.HostsApplied) applied, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
