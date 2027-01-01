function New-FreeIPASudoRule {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded sudo commands, command groups and rules
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPASudoRuleResult')]
    param(
        [Parameter()]
        [string[]]$RuleName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection
    $dataPath = Get-FreeIPADataPath

    $commandFile = Join-Path -Path $dataPath -ChildPath 'FreeIPASudoCommands.csv'
    $commandRows = @(Import-Csv -LiteralPath $commandFile -Encoding UTF8)
    $rulePath = Join-Path -Path $dataPath -ChildPath 'FreeIPASudoRules.csv'
    $ruleRows = @(Import-Csv -LiteralPath $rulePath -Encoding UTF8)
    if ($RuleName) {
        $ruleRows = @($ruleRows | Where-Object { $RuleName -contains $_.Name })
        $unknown = @($RuleName | Where-Object { $ruleRows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $rulePath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPASudoRuleResult'
        TotalRules = $ruleRows.Count
        CreatedRules = 0
        UpdatedRules = 0
        CommandsCreated = 0
        CommandsReused = 0
        CommandGroupsCreated = 0
        MembershipsApplied = 0
        Rules = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }
    $resolve = { param($keys, $kind) @(& $split $keys | ForEach-Object { Resolve-FreeIPASeedName -Key $_ -Kind $kind -Marker $marker -Connection $connection }) }
    $describe = { param($text) ('{0} {1}' -f $text, $marker.Marker).Trim() }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingCommands = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type SudoCommands @listArgs)) {
            $existingCommands[[string](@($entry.sudocmd)[0])] = $entry
        }
        $existingGroups = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type SudoCommandGroups @listArgs)) {
            $existingGroups[[string](@($entry.cn)[0])] = $entry
        }
        $existingRules = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type SudoRules @listArgs)) {
            $existingRules[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Commands -------------------------------------------------------------------------------
    # A command that exists without the marker belongs to the realm: reused, never modified.
    foreach ($row in ($commandRows | Where-Object -Property Kind -EQ -Value 'Command')) {
        $path = $row.Name
        if (-not $PSCmdlet.ShouldProcess($path, 'Create FreeIPA sudo command')) { continue }
        $action = if ($existingCommands.ContainsKey($path)) { 'update' } else { 'create' }
        try {
            if ($existingCommands.ContainsKey($path)) {
                $null = Invoke-FreeIPARequest -Method 'sudocmd_mod' -Arguments $path -Options @{ description = & $describe $row.Description } -Connection $connection -IgnoreError 'EmptyModlist'
                continue
            }
            $shown = Invoke-FreeIPARequest -Method 'sudocmd_show' -Arguments $path -Connection $connection -IgnoreError 'NotFound'
            if ($shown) {
                $result.CommandsReused++
                Write-Verbose "Sudo command $path already exists in the realm and is reused as it is"
                continue
            }
            $null = Invoke-FreeIPARequest -Method 'sudocmd_add' -Arguments $path -Options @{ description = & $describe $row.Description } -Connection $connection
            $result.CommandsCreated++
        } catch {
            $errorArgs = @{
                Message = "Failed to $action sudo command '$path': $($_.Exception.Message)"
                ErrorId = 'FreeIPASudoCommandNotCreated'
                TargetObject = $path
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    foreach ($row in ($commandRows | Where-Object -Property Kind -EQ -Value 'Group')) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA sudo command group')) { continue }
        $action = if ($existingGroups.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($existingGroups.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'sudocmdgroup_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
            } else {
                $null = Invoke-FreeIPARequest -Method 'sudocmdgroup_add' -Arguments $name -Options $options -Connection $connection
                $result.CommandGroupsCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action sudo command group '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPASudoCommandGroupNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }
        $memberArgs = @{
            Method = 'sudocmdgroup_add_member'
            Name = $name
            Members = @{ sudocmd = @(& $split $row.Members) }
            Action = "add members to sudo command group '$name'"
            ErrorId = 'FreeIPASudoMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed
    }

    # --- Rules ----------------------------------------------------------------------------------
    $rules = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $ruleRows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA sudo rule')) { continue }
        $action = if ($existingRules.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($row.Order -match '^\d+$') { $options['sudoorder'] = [int]$row.Order }
            if ($row.UserCategory) { $options['usercategory'] = $row.UserCategory }
            if ($row.HostCategory) { $options['hostcategory'] = $row.HostCategory }
            if ($row.CommandCategory) { $options['cmdcategory'] = $row.CommandCategory }
            if ($row.RunAsUserCategory) { $options['ipasudorunasusercategory'] = $row.RunAsUserCategory }

            if ($existingRules.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'sudorule_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedRules++
            } else {
                $null = Invoke-FreeIPARequest -Method 'sudorule_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedRules++
                Write-Verbose "Created sudo rule $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action sudo rule '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPASudoRuleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $clauses = @(
            @{
                Method = 'sudorule_add_user'
                Members = @{
                    user = @(& $split $row.Users)
                    group = @(& $resolve $row.Groups 'Name')
                }
            }
            @{
                Method = 'sudorule_add_host'
                Members = @{
                    host = @(& $resolve $row.Hosts 'Host')
                    hostgroup = @(& $resolve $row.Hostgroups 'Name')
                }
            }
            @{
                Method = 'sudorule_add_allow_command'
                Members = @{
                    sudocmd = @(& $split $row.AllowCommands)
                    sudocmdgroup = @(& $resolve $row.AllowCommandGroups 'Name')
                }
            }
            @{ Method = 'sudorule_add_deny_command'; Members = @{ sudocmd = @(& $split $row.DenyCommands) } }
            @{ Method = 'sudorule_add_runasuser'; Members = @{ user = @(& $split $row.RunAsUsers) } }
        )
        foreach ($clause in $clauses) {
            $memberArgs = @{
                Method = $clause.Method
                Name = $name
                Members = $clause.Members
                Action = "add members to sudo rule '$name'"
                ErrorId = 'FreeIPASudoMemberNotAdded'
                Connection = $connection
            }
            $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
            $result.MembershipsApplied += $added.Completed
        }

        foreach ($option in (& $split $row.Options)) {
            try {
                $requestArgs = @{
                    Method = 'sudorule_add_option'
                    Arguments = $name
                    Options = @{ ipasudoopt = $option }
                    IgnoreError = 'DuplicateEntry'
                    Connection = $connection
                }
                $null = Invoke-FreeIPARequest @requestArgs
            } catch {
                $errorArgs = @{
                    Message = ("Sudo rule '$name' exists, but option '$option' could not be added: " +
                        $_.Exception.Message)
                    ErrorId = 'FreeIPASudoOptionNotAdded'
                    TargetObject = $name
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }

        $stateArgs = @{
            Noun = 'sudorule'
            Name = $name
            Disable = $row.Enabled -eq 'FALSE'
            IsNew = $action -eq 'create'
            What = "Sudo rule '$name'"
            ErrorId = 'FreeIPASudoRuleStateNotSet'
            Connection = $connection
            # Asked for with the rule.
            Confirm = $false
        }
        $isEnabled = Set-FreeIPARuleState -ErrorList $result.Errors -RecordList $passOn @stateArgs
        $rules.Add([PSCustomObject]@{ Key = $row.Name; Name = $name; Enabled = $isEnabled; Order = $row.Order })
    }

    $result.Rules = $rules.ToArray()
    Write-Verbose "Sudo: $($result.CreatedRules) rules created, $($result.UpdatedRules) updated, $($result.CommandsCreated) commands created, $($result.CommandsReused) reused, $($result.CommandGroupsCreated) groups, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
