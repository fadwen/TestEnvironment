function New-FreeIPAHost {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded FreeIPA hosts, in their host groups
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAHostResult')]
    param(
        [Parameter()]
        [string[]]$HostName,

        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [switch]$SkipHostgroups,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPAHosts.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($Tier) { $rows = @($rows | Where-Object { $Tier -contains $_.Tier }) }
    if ($HostName) {
        $rows = @($rows | Where-Object { $HostName -contains $_.Name })
        $unknown = @($HostName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAHostResult'
        TotalHosts = $rows.Count
        CreatedHosts = 0
        UpdatedHosts = 0
        MembershipsApplied = 0
        Hosts = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type Hosts @listArgs)) {
            $existing[[string](@($entry.fqdn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $split = { param($value) @([string]$value -split ';' | Where-Object { $_ }) }

    $hosts = [System.Collections.Generic.List[object]]::new()
    $created = @{}
    $membersOf = @{}
    $managedBy = @{}
    # Decided row by row, sent fifty to a request through the realm's batch method: 413 hosts
    # one call each was most of this step's time, and the round trip was all of it.
    $plans = [System.Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($row in $rows) {
        $fqdn = Resolve-FreeIPASeedName -Key $row.Name -Kind Host -Marker $marker -Connection $connection
        $index++
        $progressArgs = @{
            Activity = 'Seeding hosts'
            Status = "$index of $($rows.Count): $fqdn"
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $rows.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs
        if (-not $PSCmdlet.ShouldProcess($fqdn, 'Create FreeIPA host')) { continue }
        try {
            $options = @{
                description = ('{0} {1}' -f $row.Description, $marker.Marker).Trim()
                userclass = [object[]]@(@($marker.Tag) + @(& $split $row.Class))
            }
            if ($row.OperatingSystem) { $options['nsosversion'] = $row.OperatingSystem }
            if ($row.Platform) { $options['nshardwareplatform'] = $row.Platform }
            if ($row.Locality) { $options['l'] = $row.Locality }
            if ($row.Location) { $options['nshostlocation'] = $row.Location }
            if ($row.MacAddress) { $options['macaddress'] = [object[]]@(& $split $row.MacAddress) }
            if ($row.SshPublicKey) { $options['ipasshpubkey'] = [object[]]@(& $split $row.SshPublicKey) }
            if ($row.AuthIndicator) { $options['krbprincipalauthind'] = [object[]]@(& $split $row.AuthIndicator) }
            $plan = [PSCustomObject]@{
                Row = $row
                Fqdn = $fqdn
                Method = 'host_add'
                Options = $options
                IgnoreError = @()
                IPAddress = $null
            }
            if ($existing.ContainsKey($fqdn)) {
                $plan.Method = 'host_mod'
                $plan.IgnoreError = @('EmptyModlist')
            } else {
                # Force, so the realm's DNS is not consulted for a name it does not know.
                $options['force'] = $true
            }
            $plans.Add($plan)
        } catch {
            $errorArgs = @{
                Message = "Failed to create host '$fqdn': $($_.Exception.Message)"
                ErrorId = 'FreeIPAHostNotCreated'
                TargetObject = $fqdn
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }
    Write-TestProgress -Activity 'Seeding hosts' -Completed -ShowProgress:$ShowProgress

    # A new host with an address gets its A record, and its PTR, from FreeIPA on creation - but only
    # into the seed's own zones, and only if the forward one exists. Without it (DNS skipped, or a
    # realm with no DNS) every host is a record without an address, and without the reverse one a host
    # has no reverse record. The records also say which address a host that exists has. The zones are
    # read here, after every row was decided and before the first write, so -WhatIf reads nothing and a
    # refused read leaves nothing half done.
    $reversePointers = [System.Collections.Generic.List[object]]::new()
    $addressed = @($plans | Where-Object { $_.Row.IPAddress })
    if ($addressed.Count -gt 0) {
        $zone = Get-FreeIPASeedZone -Marker $marker -Connection $connection
        try {
            $zoneKinds = @(Get-FreeIPASeededObject -Type DnsZones @listArgs | ForEach-Object { $_.zonekind })
            $records = @(if ($zoneKinds -contains 'Forward') {
                    Get-FreeIPASeededObject -Type DnsRecords @listArgs
                })
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }

        if ($zoneKinds -notcontains 'Forward') {
            # A warning alone: a seed can skip DNS, and when the zone was refused, the step that
            # makes the zones has that in its Errors.
            if (@($addressed | Where-Object { $_.Method -eq 'host_add' }).Count -gt 0) {
                Write-Warning ("DNS zone $($zone.Forward) is not there, or is not the seed's, so the hosts " +
                    'are created without addresses.')
            }
        } else {
            $recordByName = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($record in $records) {
                $kind = if ($record.zonename -eq $zone.Reverse) { 'Reverse' } else { 'Forward' }
                $recordByName["$kind/$(ConvertFrom-FreeIPADnsName -Value $record.idnsname)"] = $record
            }
            $recordArgs = @{
                Zone = $zone
                RecordByName = $recordByName
                HasReverseZone = $zoneKinds -contains 'Reverse'
            }
            foreach ($plan in $addressed) {
                $address = Get-FreeIPAHostAddressPlan -Fqdn $plan.Fqdn -IPAddress $plan.Row.IPAddress @recordArgs
                # For a host that exists as well: the realm can have refused the one of a new host.
                if ($address.Pointer) { $reversePointers.Add($address.Pointer) }
                if ($plan.Method -eq 'host_mod') {
                    $plan.IPAddress = $address.Address
                    continue
                }
                if ($address.Problem) {
                    $null = $plans.Remove($plan)
                    $errorArgs = @{
                        Message = "Failed to create host '$($plan.Fqdn)': $($address.Problem)"
                        ErrorId = 'FreeIPAHostNotCreated'
                        TargetObject = $plan.Fqdn
                    }
                    Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                    continue
                }
                $plan.IPAddress = $plan.Row.IPAddress
                foreach ($key in $address.Options.Keys) { $plan.Options[$key] = $address.Options[$key] }
            }
        }
    }

    # A host the realm refused fails alone and takes no further part.
    $failed = @{}
    # The host groups that the realm put each host in, by its name.
    $placedIn = @{}
    if ($plans.Count -gt 0) {
        $commands = @($plans | ForEach-Object { @{ Method = $_.Method; Arguments = @($_.Fqdn); Options = $_.Options; IgnoreError = $_.IgnoreError; Tag = $_.Fqdn } })
        foreach ($answer in @(Invoke-FreeIPABatch -Command $commands -Connection $connection)) {
            if ($answer.Success) { continue }
            $failed[[string]$answer.Command.Tag] = $true
            $action = if ($answer.Command.Method -eq 'host_mod') { 'update' } else { 'create' }
            $errorArgs = @{
                Message = "Failed to $action host '$($answer.Command.Tag)': $($answer.ErrorMessage)"
                ErrorId = 'FreeIPAHostNotCreated'
                TargetObject = $answer.Command.Tag
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }
    foreach ($plan in @($plans | Where-Object { -not $failed.ContainsKey($_.Fqdn) })) {
        $row = $plan.Row
        $fqdn = $plan.Fqdn
        if ($plan.Method -eq 'host_mod') {
            $result.UpdatedHosts++; Write-Verbose "Updated host $fqdn"
        } else {
            $result.CreatedHosts++; Write-Verbose "Created host $fqdn"
        }
        $created[$row.Name] = $fqdn
        if (-not $SkipHostgroups) {
            foreach ($groupKey in (& $split $row.Hostgroups)) {
                if (-not $membersOf.ContainsKey($groupKey)) { $membersOf[$groupKey] = [System.Collections.Generic.List[string]]::new() }
                $membersOf[$groupKey].Add($fqdn)
            }
        }
        if ($row.ManagedBy) { $managedBy[$fqdn] = $row.ManagedBy }
        $hosts.Add([PSCustomObject]@{
                Key = $row.Name
                Name = $fqdn
                Class = $row.Class
                IPAddress = $plan.IPAddress
                Hostgroups = @()
            })
        $placedIn[$fqdn] = [System.Collections.Generic.List[string]]::new()
    }

    # A host has its address record and no reverse record: the address record outlived an earlier host,
    # or the realm refused the reverse record in an earlier run. FreeIPA writes the two together or not
    # at all, so the missing one is written by itself.
    $pointerCommands = @($reversePointers | Where-Object { -not $failed.ContainsKey($_.Fqdn) } | ForEach-Object {
            @{
                Method = 'dnsrecord_add'
                Arguments = @($_.Zone, $_.Name)
                Options = @{ ptrrecord = [object[]]@($_.Target) }
                Tag = $_.Fqdn
            }
        })
    if ($pointerCommands.Count -gt 0) {
        foreach ($answer in @(Invoke-FreeIPABatch -Command $pointerCommands -Connection $connection)) {
            if ($answer.Success) { continue }
            $errorArgs = @{
                Message = ("Could not create the reverse record of '$($answer.Command.Tag)': " +
                    $answer.ErrorMessage)
                ErrorId = 'FreeIPAHostPointerNotCreated'
                TargetObject = $answer.Command.Tag
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    # Membership, one call per host group, in chunks a single request comfortably carries.
    foreach ($groupKey in ($membersOf.Keys | Sort-Object)) {
        $groupName = Resolve-FreeIPASeedName -Key $groupKey -Marker $marker -Connection $connection
        $members = @($membersOf[$groupKey])
        if (-not $PSCmdlet.ShouldProcess($groupName, "Add $($members.Count) member host(s)")) { continue }
        for ($start = 0; $start -lt $members.Count; $start += 100) {
            $chunk = @($members[$start..([Math]::Min($start + 99, $members.Count - 1))])
            $memberArgs = @{
                Method = 'hostgroup_add_member'
                Name = $groupName
                Members = @{ host = $chunk }
                Action = "add members to host group '$groupName'"
                ErrorId = 'FreeIPAHostMemberNotAdded'
                Connection = $connection
            }
            $added = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
            $result.MembershipsApplied += $added.Completed
            foreach ($member in $chunk) {
                if (-not $added.Refused.Contains($member)) { $placedIn[$member].Add($groupKey) }
            }
        }
    }

    foreach ($fqdn in ($managedBy.Keys | Sort-Object)) {
        $managerKey = $managedBy[$fqdn]
        $managerFqdn = Resolve-FreeIPASeedName -Key $managerKey -Kind Host -Marker $marker -Connection $connection
        if (-not ($created.ContainsKey($managerKey) -or $existing.ContainsKey($managerFqdn))) {
            $message = ("Host '$fqdn' is managed by '$managerKey', which does not exist, or is not one the " +
                'seed may use. Left unmanaged.')
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($fqdn, "Managed by $managerFqdn")) { continue }
        $memberArgs = @{
            Method = 'host_add_managedby'
            Name = $fqdn
            Members = @{ host = $managerFqdn }
            Action = "set the manager of '$fqdn'"
            ErrorId = 'FreeIPAHostManagerNotSet'
            Connection = $connection
        }
        $null = Add-FreeIPAMember -ErrorList $result.Errors -RecordList $passOn @memberArgs
    }

    foreach ($entry in $hosts) { $entry.Hostgroups = $placedIn[$entry.Name].ToArray() }
    $result.Hosts = $hosts.ToArray()

    Write-Verbose ("Hosts: $($result.CreatedHosts) created, $($result.UpdatedHosts) updated, " +
        "$($result.MembershipsApplied) memberships, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
