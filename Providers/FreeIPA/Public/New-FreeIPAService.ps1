function New-FreeIPAService {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Kerberos services and delegation rules
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAServiceResult')]
    param(
        [Parameter()]
        [string[]]$Principal,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection
    $dataPath = Get-FreeIPADataPath

    $servicePath = Join-Path -Path $dataPath -ChildPath 'FreeIPAServices.csv'
    $serviceRows = @(Import-Csv -LiteralPath $servicePath -Encoding UTF8)
    $delegationFile = Join-Path -Path $dataPath -ChildPath 'FreeIPAServiceDelegation.csv'
    $delegationRows = @(Import-Csv -LiteralPath $delegationFile -Encoding UTF8)
    if ($Principal) {
        $serviceRows = @($serviceRows | Where-Object { $Principal -contains $_.Principal })
        $unknown = @($Principal | Where-Object { $serviceRows.Principal -notcontains $_ })
        if ($unknown) { throw "No definition in $servicePath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAServiceResult'
        TotalServices = $serviceRows.Count
        CreatedServices = 0
        UpdatedServices = 0
        DelegationRulesCreated = 0
        DelegationTargetsCreated = 0
        MembershipsApplied = 0
        Services = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }

    # 'HTTP/web01' -> 'HTTP/zz-test-web01.zz-test-lab.ipa.example.com', and with the realm for membership.
    $principalOf = {
        param($key)
        $type, $hostKey = $key -split '/', 2
        '{0}/{1}' -f $type, (Resolve-FreeIPASeedName -Key $hostKey -Kind Host -Marker $marker -Connection $connection)
    }
    $qualified = { param($name) if ($connection.Realm) { '{0}@{1}' -f $name, $connection.Realm } else { $name } }

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingServices = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type Services @listArgs)) {
            $name = [string](@($entry.krbcanonicalname)[0])
            $existingServices[($name -split '@')[0]] = $entry
        }
        $existingTargets = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type ServiceDelegationTargets @listArgs)) {
            $existingTargets[[string](@($entry.cn)[0])] = $entry
        }
        $existingRules = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type ServiceDelegationRules @listArgs)) {
            $existingRules[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Services -------------------------------------------------------------------------------
    $services = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $serviceRows) {
        $name = & $principalOf $row.Principal
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA service')) { continue }
        $action = if ($existingServices.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{}
            if ($row.AuthIndicators) { $options['krbprincipalauthind'] = [object[]]@(& $split $row.AuthIndicators) }

            if ($existingServices.ContainsKey($name)) {
                if ($options.Count -gt 0) {
                    $null = Invoke-FreeIPARequest -Method 'service_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                }
                $result.UpdatedServices++
            } else {
                # Force, because the host is a record in the seed's own zone, not a machine.
                $options['force'] = $true
                $null = Invoke-FreeIPARequest -Method 'service_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedServices++
                Write-Verbose "Created service $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action service '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPAServiceNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        if ($row.ManagedBy) {
            $managers = @(& $split $row.ManagedBy | ForEach-Object {
                    Resolve-FreeIPASeedName -Key $_ -Kind Host -Marker $marker -Connection $connection
                })
            $memberArgs = @{
                Method = 'service_add_host'
                Name = $name
                Members = @{ host = $managers }
                Action = "let hosts manage service '$name'"
                ErrorId = 'FreeIPAServiceMemberNotAdded'
                Connection = $connection
            }
            $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
            $result.MembershipsApplied += $added.Completed
        }

        $services.Add([PSCustomObject]@{ Key = $row.Principal; Principal = $name })
    }

    # --- Delegation: targets first, then the rules that name them -----------------------------
    foreach ($row in ($delegationRows | Where-Object -Property Kind -EQ -Value 'Target')) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA service delegation target')) { continue }
        try {
            if (-not $existingTargets.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'servicedelegationtarget_add' -Arguments $name -Connection $connection
                $result.DelegationTargetsCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to create delegation target '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPADelegationTargetNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }
        $members = @(& $split $row.Members | ForEach-Object { & $qualified (& $principalOf $_) })
        $memberArgs = @{
            Method = 'servicedelegationtarget_add_member'
            Name = $name
            Members = @{ principal = $members }
            Action = "add members to delegation target '$name'"
            ErrorId = 'FreeIPAServiceMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed
    }

    foreach ($row in ($delegationRows | Where-Object -Property Kind -EQ -Value 'Rule')) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA service delegation rule')) { continue }
        try {
            if (-not $existingRules.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'servicedelegationrule_add' -Arguments $name -Connection $connection
                $result.DelegationRulesCreated++
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to create delegation rule '$name': $($_.Exception.Message)"
                ErrorId = 'FreeIPADelegationRuleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }
        $members = @(& $split $row.Members | ForEach-Object { & $qualified (& $principalOf $_) })
        $memberArgs = @{
            Method = 'servicedelegationrule_add_member'
            Name = $name
            Members = @{ principal = $members }
            Action = "add members to delegation rule '$name'"
            ErrorId = 'FreeIPAServiceMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed

        $targets = @(& $split $row.Targets | ForEach-Object {
                Resolve-FreeIPASeedName -Key $_ -Marker $marker -Connection $connection
            })
        $memberArgs = @{
            Method = 'servicedelegationrule_add_target'
            Name = $name
            Members = @{ servicedelegationtarget = $targets }
            Action = "add targets to delegation rule '$name'"
            ErrorId = 'FreeIPAServiceMemberNotAdded'
            Connection = $connection
        }
        $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
        $result.MembershipsApplied += $added.Completed
    }

    $result.Services = $services.ToArray()
    Write-Verbose "Services: $($result.CreatedServices) created, $($result.UpdatedServices) updated, $($result.DelegationTargetsCreated) targets, $($result.DelegationRulesCreated) rules, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
