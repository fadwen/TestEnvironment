function New-FreeIPAAutomemberRule {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded automember rules and rebuilds the seeded entries against them
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAAutomemberRuleResult')]
    param(
        [Parameter()]
        [string[]]$Target,

        [Parameter()]
        [switch]$SkipRebuild,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPAAutomemberRules.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    if ($Target) {
        $rows = @($rows | Where-Object { $Target -contains $_.Target })
        $unknown = @($Target | Where-Object { $rows.Target -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAAutomemberRuleResult'
        TotalRules = $rows.Count
        CreatedRules = 0
        UpdatedRules = 0
        ConditionsApplied = 0
        EntriesRebuilt = 0
        Rules = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }
    $first = { param($value) if ($value -is [array]) { if ($value.Count -gt 0) { [string]$value[0] } else { '' } } else { [string]$value } }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type AutomemberRules @listArgs)) {
            $existing['{0}/{1}' -f $entry.automembertype, (& $first $entry.cn)] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $rules = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $rows) {
        $name = Resolve-FreeIPASeedName -Key $row.Target -Marker $marker -Connection $connection
        $type = $row.Kind
        if (-not $PSCmdlet.ShouldProcess("$name ($type)", 'Create FreeIPA automember rule')) { continue }
        $action = if ($existing.ContainsKey("$type/$name")) { 'update' } else { 'create' }
        try {
            $options = @{ type = $type; description = ('{0} {1}' -f $row.Description, $marker.Marker).Trim() }
            if ($existing.ContainsKey("$type/$name")) {
                $null = Invoke-FreeIPARequest -Method 'automember_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedRules++
            } else {
                $null = Invoke-FreeIPARequest -Method 'automember_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedRules++
                Write-Verbose "Created automember rule $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action automember rule '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAAutomemberRuleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # One condition per call. A leading '!' is an exclusive regex; anything else is
        # inclusive. A condition that already exists is the normal answer on a re-run.
        $conditions = [System.Collections.Generic.List[string]]::new()
        foreach ($condition in (& $split $row.Conditions)) {
            $exclusive = $condition.StartsWith('!')
            $attribute, $pattern = $condition.TrimStart('!') -split '=', 2
            $conditionOptions = @{ type = $type; key = $attribute }
            if ($exclusive) {
                $conditionOptions['automemberexclusiveregex'] = [object[]]@($pattern)
            } else {
                $conditionOptions['automemberinclusiveregex'] = [object[]]@($pattern)
            }
            try {
                $requestArgs = @{
                    Method = 'automember_add_condition'
                    Arguments = $name
                    Options = $conditionOptions
                    Connection = $connection
                }
                $outcome = Invoke-FreeIPARequest @requestArgs
            } catch {
                $errorArgs = @{
                    Message = ("Automember rule '$name' exists, but condition '$condition' could not be added: " +
                        $_.Exception.Message)
                    ErrorId = 'FreeIPAAutomemberConditionNotAdded'
                    TargetObject = $name
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                continue
            }
            if ($outcome -and $outcome.PSObject.Properties['completed']) {
                $result.ConditionsApplied += [int]$outcome.completed
            }
            $refusals = @(Get-FreeIPAMemberFailure -Outcome $outcome |
                    Where-Object { $_ -notlike '*already exists*' })
            foreach ($refusal in $refusals) {
                $errorArgs = @{
                    Message = ("Automember rule '$name' exists, but condition '$condition' could not be added: " +
                        $refusal)
                    ErrorId = 'FreeIPAAutomemberConditionNotAdded'
                    TargetObject = $name
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
            if ($refusals.Count -eq 0) { $conditions.Add($condition) }
        }

        $rules.Add([PSCustomObject]@{
                Key = $row.Target
                Name = $name
                Type = $type
                Conditions = $conditions.ToArray()
            })
    }

    # The rebuild, scoped to the module's own entries by name and in batches. A rebuild
    # without a list would walk every user or host in the realm.
    if (-not $SkipRebuild -and $rules.Count -gt 0) {
        $kinds = @(
            @{ Type = 'group'; Option = 'users'; Seeded = 'Users'; Attribute = 'uid' }
            @{ Type = 'hostgroup'; Option = 'hosts'; Seeded = 'Hosts'; Attribute = 'fqdn' }
        )
        $rebuilds = foreach ($kind in $kinds) {
            if (@($rules | Where-Object -Property Type -EQ -Value $kind.Type).Count -eq 0) { continue }
            try {
                $names = @(Get-FreeIPASeededObject -Type $kind.Seeded @listArgs |
                        ForEach-Object { & $first $_.($kind.Attribute) })
                @{ Type = $kind.Type; Option = $kind.Option; Names = $names }
            } catch {
                # The rules are written by now, so the step still gives their result.
                $errorArgs = @{
                    Message = ("Could not list the seeded $($kind.Option), so none was rebuilt: " +
                        $_.Exception.Message)
                    ErrorId = 'FreeIPAAutomemberNotRebuilt'
                    TargetObject = $kind.Option
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }
        foreach ($rebuild in $rebuilds) {
            $names = @($rebuild.Names)
            if ($names.Count -eq 0) { continue }
            if (-not $PSCmdlet.ShouldProcess("$($names.Count) seeded $($rebuild.Option)", 'Rebuild automember membership')) { continue }
            for ($start = 0; $start -lt $names.Count; $start += 100) {
                $chunk = @($names[$start..([Math]::Min($start + 99, $names.Count - 1))])
                try {
                    $rebuildOptions = @{ type = $rebuild.Type }
                    $rebuildOptions[$rebuild.Option] = [object[]]$chunk
                    $null = Invoke-FreeIPARequest -Method 'automember_rebuild' -Options $rebuildOptions -Connection $connection
                    $result.EntriesRebuilt += $chunk.Count
                } catch {
                    $errorArgs = @{
                        Message = "Failed to rebuild $($chunk.Count) $($rebuild.Option): $($_.Exception.Message)"
                        ErrorId = 'FreeIPAAutomemberNotRebuilt'
                        TargetObject = $rebuild.Option
                        InnerException = $_.Exception
                    }
                    Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                }
            }
        }
    }

    $result.Rules = $rules.ToArray()
    Write-Verbose "Automember: $($result.CreatedRules) rules created, $($result.UpdatedRules) updated, $($result.ConditionsApplied) conditions, $($result.EntriesRebuilt) entries rebuilt, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
