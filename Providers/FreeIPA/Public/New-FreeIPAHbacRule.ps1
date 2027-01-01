function New-FreeIPAHbacRule {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded HBAC services, service groups and rules
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAHbacRuleResult')]
    param(
        [Parameter()]
        [string[]]$RuleName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection
    $dataPath = Get-FreeIPADataPath

    $serviceFile = Join-Path -Path $dataPath -ChildPath 'FreeIPAHbacServices.csv'
    $serviceRows = @(Import-Csv -LiteralPath $serviceFile -Encoding UTF8)
    $rulePath = Join-Path -Path $dataPath -ChildPath 'FreeIPAHbacRules.csv'
    $ruleRows = @(Import-Csv -LiteralPath $rulePath -Encoding UTF8)
    if ($RuleName) {
        $ruleRows = @($ruleRows | Where-Object { $RuleName -contains $_.Name })
        $unknown = @($RuleName | Where-Object { $ruleRows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $rulePath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAHbacRuleResult'
        TotalRules = $ruleRows.Count
        CreatedRules = 0
        UpdatedRules = 0
        ServicesCreated = 0
        ServiceGroupsCreated = 0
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
        $existingServices = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type HbacServices @listArgs)) {
            $existingServices[[string](@($entry.cn)[0])] = $entry
        }
        $existingGroups = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type HbacServiceGroups @listArgs)) {
            $existingGroups[[string](@($entry.cn)[0])] = $entry
        }
        $existingRules = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type HbacRules @listArgs)) {
            $existingRules[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Services, then service groups and their members ------------------------------------
    foreach ($row in ($serviceRows | Where-Object -Property Kind -EQ -Value 'Service')) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA HBAC service')) { continue }
        $action = if ($existingServices.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($existingServices.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'hbacsvc_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
            } else {
                $null = Invoke-FreeIPARequest -Method 'hbacsvc_add' -Arguments $name -Options $options -Connection $connection
                $result.ServicesCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action HBAC service '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAHbacServiceNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    foreach ($row in ($serviceRows | Where-Object -Property Kind -EQ -Value 'Group')) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA HBAC service group')) { continue }
        $action = if ($existingGroups.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($existingGroups.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'hbacsvcgroup_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
            } else {
                $null = Invoke-FreeIPARequest -Method 'hbacsvcgroup_add' -Arguments $name -Options $options -Connection $connection
                $result.ServiceGroupsCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action HBAC service group '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAHbacServiceGroupNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }
        $memberArgs = @{
            Method = 'hbacsvcgroup_add_member'
            Name = $name
            Members = @{ hbacsvc = @(& $resolve $row.Members 'Name') }
            Action = "add members to HBAC service group '$name'"
            ErrorId = 'FreeIPAHbacMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed
    }

    # --- Rules ----------------------------------------------------------------------------------
    $rules = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $ruleRows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA HBAC rule')) { continue }
        $action = if ($existingRules.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{ description = & $describe $row.Description }
            if ($row.UserCategory) { $options['usercategory'] = $row.UserCategory }
            if ($row.HostCategory) { $options['hostcategory'] = $row.HostCategory }
            if ($row.ServiceCategory) { $options['servicecategory'] = $row.ServiceCategory }

            if ($existingRules.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'hbacrule_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedRules++
            } else {
                $null = Invoke-FreeIPARequest -Method 'hbacrule_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedRules++
                Write-Verbose "Created HBAC rule $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action HBAC rule '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAHbacRuleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $clauses = @(
            @{
                Method = 'hbacrule_add_user'
                Members = @{
                    user = @(& $split $row.Users)
                    group = @(& $resolve $row.Groups 'Name')
                }
            }
            @{
                Method = 'hbacrule_add_host'
                Members = @{
                    host = @(& $resolve $row.Hosts 'Host')
                    hostgroup = @(& $resolve $row.Hostgroups 'Name')
                }
            }
            @{
                Method = 'hbacrule_add_service'
                Members = @{
                    hbacsvc = @(& $resolve $row.Services 'Name')
                    hbacsvcgroup = @(& $resolve $row.ServiceGroups 'Name')
                }
            }
        )
        foreach ($clause in $clauses) {
            $memberArgs = @{
                Method = $clause.Method
                Name = $name
                Members = $clause.Members
                Action = "add members to HBAC rule '$name'"
                ErrorId = 'FreeIPAHbacMemberNotAdded'
                Connection = $connection
            }
            $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
            $result.MembershipsApplied += $added.Completed
        }

        $stateArgs = @{
            Noun = 'hbacrule'
            Name = $name
            Disable = $row.Enabled -eq 'FALSE'
            IsNew = $action -eq 'create'
            What = "HBAC rule '$name'"
            ErrorId = 'FreeIPAHbacRuleStateNotSet'
            Connection = $connection
            # Asked for with the rule.
            Confirm = $false
        }
        $isEnabled = Set-FreeIPARuleState -ErrorList $result.Errors -RecordList $passOn @stateArgs
        $rules.Add([PSCustomObject]@{ Key = $row.Name; Name = $name; Enabled = $isEnabled })
    }

    $result.Rules = $rules.ToArray()
    Write-Verbose "HBAC: $($result.CreatedRules) rules created, $($result.UpdatedRules) updated, $($result.ServicesCreated) services, $($result.ServiceGroupsCreated) service groups, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
