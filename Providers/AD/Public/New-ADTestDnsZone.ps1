function New-ADTestDnsZone {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seed's own DNS zones and records, so the seeded computers resolve
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestDnsZoneResult')]
    param(
        [Parameter()]
        [switch]$SkipDeviceRecords,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $seed = Get-ADTestSeedMarker
    $domain = Get-ADTestDomain
    $zone = Get-ADTestSeedZone -Marker $seed -Domain $domain

    $result = [PSCustomObject]@{
        PSTypeName = 'ADTestDnsZoneResult'
        DnsAvailable = $true
        ZonesCreated = 0
        ZonesExisting = 0
        DeviceRecords = 0
        ExtraRecords = 0
        Zones = [System.Collections.Generic.List[object]]::new()
        Errors = [System.Collections.Generic.List[string]]::new()
    }

    try {
        Import-Module DnsServer -ErrorAction Stop -Verbose:$false
    } catch {
        $result.DnsAvailable = $false
        Write-Warning ('The DnsServer module is not available, so no zone is created and the ' +
            "seeded computers will not resolve: $($_.Exception.Message)")
        if ($PassThru) { return Complete-TestResult -Result $result }
        return
    }

    # The DnsServer cmdlets default to the local machine, which is only the right answer when
    # this runs on a domain controller. The connection already knows which one to talk to.
    $dnsTarget = @{}
    if ($script:ADConnection -and $script:ADConnection.PSObject.Properties['Server'] -and
        $script:ADConnection.Server) {
        $dnsTarget['ComputerName'] = $script:ADConnection.Server
    }

    # Each zone's and record's error is recorded in Errors as it happens and written once every
    # one has been tried and the result has gone: under an error preference of Stop the first
    # one written ends the step, and written in the loop it would cost the rest and the result.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # --- the zones ---------------------------------------------------------------------
    $ready = @{}
    # The zones a preview would create. They hold nothing to compare with, and every record is named.
    $previewed = @{}
    foreach ($entry in @(
            @{ Name = $zone.Forward; Kind = 'Forward' }
            @{ Name = $zone.Reverse; Kind = 'Reverse' })) {
        try {
            # A server that did not answer has not said that there is no such zone.
            $existing = $null
            try {
                $existing = Get-DnsServerZone -Name $entry.Name @dnsTarget -ErrorAction Stop
            } catch {
                if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
            }
            if ($existing) {
                # Present already: ours only if it carries the tag. Anything else is somebody's
                # zone that happens to share the name, and this module does not touch it.
                $adTestDnsZoneObjectArgs = @{
                    ZoneName = $entry.Name
                    DomainDN = $domain.DomainDN
                    ForestDN = $domain.ForestDN
                }
                $zoneObject = Get-ADTestDnsZoneObject @adTestDnsZoneObjectArgs
                if ($zoneObject -and $zoneObject.adminDescription -eq $seed.Tag) {
                    $result.ZonesExisting++
                } else {
                    throw ("A zone named $($entry.Name) already exists and does not carry " +
                        "$($seed.Tag) in adminDescription, so this module cannot prove it created it. Leaving " +
                        'it alone.')
                }
            } else {
                $action = "Create $($entry.Kind.ToLowerInvariant()) DNS zone"
                if (-not $PSCmdlet.ShouldProcess($entry.Name, $action)) {
                    if ($WhatIfPreference) { $previewed[$entry.Kind] = $entry.Name }
                    continue
                }
                if ($entry.Kind -eq 'Forward') {
                    $zoneArgs = @{ Name = $entry.Name; ReplicationScope = 'Domain'; ErrorAction = 'Stop' }
                    $null = Add-DnsServerPrimaryZone @zoneArgs @dnsTarget
                } else {
                    $zoneArgs = @{ NetworkId = $zone.NetworkId; ReplicationScope = 'Domain'; ErrorAction = 'Stop' }
                    $null = Add-DnsServerPrimaryZone @zoneArgs @dnsTarget
                }
                $result.ZonesCreated++
                Write-Verbose "Created DNS zone $($entry.Name)"

                # Stamped so teardown can prove it. Without the tag the zone would be
                # removable only by its name, which is the rule this provider does not use. In a
                # try of its own, because the zone exists by now: whatever goes wrong here leaves
                # one that teardown will not remove and the next seed will refuse.
                try {
                    $adTestDnsZoneObjectArgs = @{
                        ZoneName = $entry.Name
                        DomainDN = $domain.DomainDN
                        ForestDN = $domain.ForestDN
                    }
                    $zoneObject = Get-ADTestDnsZoneObject @adTestDnsZoneObjectArgs
                    if (-not $zoneObject) { throw 'its directory object was not found' }
                    $adObjectArgs = @{
                        Identity = $zoneObject.DistinguishedName
                        Replace = @{ adminDescription = $seed.Tag }
                        ErrorAction = 'Stop'
                    }
                    Set-ADObject @adObjectArgs
                } catch {
                    $message = ("DNS zone '$($entry.Name)': it was created, but it could not be tagged, so " +
                        'teardown will not remove it and another seed will refuse it. Remove it by hand: ' +
                        $_.Exception.Message)
                    $result.Errors.Add($message)
                    $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new($message, $_.Exception),
                            'ADTestDnsZoneNotTagged', $_.CategoryInfo.Category, $entry.Name))
                    continue
                }
            }
            $ready[$entry.Kind] = $entry.Name
            $result.Zones.Add([PSCustomObject]@{ Name = $entry.Name; Kind = $entry.Kind })
        } catch {
            $message = "DNS zone '$($entry.Name)': $($_.Exception.Message)"
            $result.Errors.Add($message)
            $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    'ADTestDnsZoneNotCreated', $_.CategoryInfo.Category, $entry.Name))
        }
    }

    # --- what the zones hold -------------------------------------------------------------
    # Read once for each zone, as "name type value". A zone that could not be read is left out: its
    # records would all look missing, and each would be written beside the one that is there.
    $held = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $heldAlias = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $recordKey = { param($kind, $record) '{0} {1} {2} {3}' -f $kind, $record.Name, $record.Type, $record.Value }
    foreach ($kind in @($ready.Keys)) {
        try {
            foreach ($existingRecord in @(Get-ADTestDnsRecord -ZoneName $ready[$kind] @dnsTarget)) {
                $null = $held.Add((& $recordKey $kind $existingRecord))
                if ($existingRecord.Type -eq 'CNAME') { $null = $heldAlias.Add("$kind $($existingRecord.Name)") }
            }
        } catch {
            $message = ("DNS zone '$($ready[$kind])': its records could not be read, so none was written: " +
                $_.Exception.Message)
            $result.Errors.Add($message)
            $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    'ADTestDnsZoneNotRead', $_.CategoryInfo.Category, $ready[$kind]))
            $ready.Remove($kind)
        }
    }
    foreach ($kind in $previewed.Keys) { $ready[$kind] = $previewed[$kind] }

    # --- the records ---------------------------------------------------------------------
    # The devices come first, each address record followed by its reverse record.
    $records = @(Get-ADTestSeedDnsRecord -Zone $zone | Where-Object { -not ($SkipDeviceRecords -and $_.IsDevice) })
    $index = 0
    foreach ($record in $records) {
        $index++
        $progressArgs = @{
            Activity = 'Writing DNS records'
            Status = "$index of $($records.Count): $($record.Name)"
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $records.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        if (-not $ready.ContainsKey($record.Kind)) { continue }
        # A reverse record names a host in the forward zone. When that zone is not the seed's, the
        # host is not either, so the record is left out; the zone's own error is the report.
        if ($record.Kind -eq 'Reverse' -and -not $ready.ContainsKey('Forward')) { continue }
        if ($held.Contains((& $recordKey $record.Kind $record))) { continue }
        # A name has one alias. One that points elsewhere is left as it is, and verification names it.
        if ($record.Type -eq 'CNAME' -and $heldAlias.Contains("$($record.Kind) $($record.Name)")) { continue }

        $zoneName = $ready[$record.Kind]
        $target = "$($record.Name) ($($record.Value)) in $zoneName"
        if (-not $PSCmdlet.ShouldProcess($target, "Create DNS $($record.Type) record")) { continue }
        try {
            $addArgs = $dnsTarget + @{ ZoneName = $zoneName; Name = $record.Name; ErrorAction = 'Stop' }
            switch ($record.Type) {
                'A' { $null = Add-DnsServerResourceRecordA @addArgs -IPv4Address $record.Value }
                'CNAME' { $null = Add-DnsServerResourceRecordCName @addArgs -HostNameAlias $record.Value }
                'TXT' { $null = Add-DnsServerResourceRecord @addArgs -Txt -DescriptiveText $record.Value }
                'PTR' { $null = Add-DnsServerResourceRecordPtr @addArgs -PtrDomainName $record.Value }
                default { throw "Unknown record type '$($record.Type)'." }
            }
            if (-not $record.IsDevice) {
                $result.ExtraRecords++
            } elseif ($record.Type -eq 'A') {
                $result.DeviceRecords++
            }
        } catch {
            $message = "DNS record '$($record.Name)' ($($record.Type)) in ${zoneName}: $($_.Exception.Message)"
            $result.Errors.Add($message)
            $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    'ADTestDnsRecordNotCreated', $_.CategoryInfo.Category, $record.Name))
        }
    }
    Write-TestProgress -Activity 'Writing DNS records' -Completed -ShowProgress:$ShowProgress

    Write-Verbose ("DNS: $($result.ZonesCreated) zones created, $($result.DeviceRecords) device records, " +
        "$($result.ExtraRecords) other records, $($result.Errors.Count) problems")
    if ($PassThru) { Complete-TestResult -Result $result }

    foreach ($record in $passOn) {
        $PSCmdlet.WriteError($record)
    }
}
