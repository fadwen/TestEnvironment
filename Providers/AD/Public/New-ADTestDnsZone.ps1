function New-ADTestDnsZone {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seed's own DNS zones and records, so the seeded computers resolve
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'Colour-coded console progress is intentional; results are returned as objects.')]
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
    foreach ($entry in @(
            @{ Name = $zone.Forward; Kind = 'Forward' }
            @{ Name = $zone.Reverse; Kind = 'Reverse' })) {
        if (-not $PSCmdlet.ShouldProcess($entry.Name, "Create $($entry.Kind.ToLowerInvariant()) DNS zone")) {
            continue
        }
        try {
            $existing = Get-DnsServerZone -Name $entry.Name @dnsTarget -ErrorAction SilentlyContinue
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

    # --- a record for every addressed device ---------------------------------------------
    if (-not $SkipDeviceRecords -and $ready.ContainsKey('Forward')) {
        $devicePath = Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADDevices.csv'
        $devices = @(Import-Csv -LiteralPath $devicePath -Encoding UTF8 | Where-Object { $_.IPAddress })
        $index = 0
        foreach ($device in $devices) {
            $index++
            $recordName = ('{0}{1}' -f $seed.Prefix, $device.DeviceName).ToLowerInvariant()
            $progressArgs = @{
                Activity = 'Writing device DNS records'
                Status = "$index of $($devices.Count): $recordName"
                PercentComplete = ([int](100 * $index / [Math]::Max(1, $devices.Count)))
                ShowProgress = $ShowProgress
            }
            Write-TestProgress @progressArgs
            if (-not $PSCmdlet.ShouldProcess("$recordName ($($device.IPAddress))", 'Create DNS A record')) {
                continue
            }
            try {
                $lookupArgs = @{
                    ZoneName = $ready.Forward
                    Name = $recordName
                    RRType = 'A'
                    ErrorAction = 'SilentlyContinue'
                }
                $already = Get-DnsServerResourceRecord @lookupArgs @dnsTarget
                if ($already) { continue }
                # -CreatePtr writes the reverse record too, which is why the reverse zone is
                # created first; without it the A record is written and the PTR is silently not.
                $recordArgs = @{
                    ZoneName = $ready.Forward
                    Name = $recordName
                    IPv4Address = $device.IPAddress
                    CreatePtr = $true
                    ErrorAction = 'Stop'
                }
                $null = Add-DnsServerResourceRecordA @recordArgs @dnsTarget
                $result.DeviceRecords++
            } catch {
                $message = "DNS record '$recordName': $($_.Exception.Message)"
                $result.Errors.Add($message)
                $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new($message, $_.Exception),
                        'ADTestDnsRecordNotCreated', $_.CategoryInfo.Category, $recordName))
            }
        }
        Write-TestProgress -Activity 'Writing device DNS records' -Completed -ShowProgress:$ShowProgress
    }

    # --- the records that are not a device ------------------------------------------------
    $recordPath = Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADDnsRecords.csv'
    foreach ($row in @(Import-Csv -LiteralPath $recordPath -Encoding UTF8)) {
        if (-not $ready.ContainsKey($row.Zone)) { continue }
        # A reverse record names a host in the forward zone. When that zone is not the seed's, the
        # host is not either, so the record is left out; the zone's own error is the report.
        if ($row.Data.Contains('{zone}') -and -not $ready.ContainsKey('Forward')) { continue }
        $zoneName = $ready[$row.Zone]
        # {prefix} and {zone} become the session's prefix and the forward zone, so an alias
        # target is a seeded computer's real name.
        $values = @(($row.Data -split ';') | Where-Object { $_ } | ForEach-Object {
                $_.Replace('{prefix}', $seed.Prefix.ToLowerInvariant()).Replace('{zone}', $zone.Forward)
            })
        if (-not $PSCmdlet.ShouldProcess("$($row.Name) $($row.Type) in $zoneName", 'Create DNS record')) {
            continue
        }
        try {
            $lookupArgs = @{
                ZoneName = $zoneName
                Name = $row.Name
                RRType = $row.Type
                ErrorAction = 'SilentlyContinue'
            }
            $already = Get-DnsServerResourceRecord @lookupArgs @dnsTarget
            if ($already) { continue }
            $addArgs = @{ ZoneName = $zoneName; Name = $row.Name; ErrorAction = 'Stop' }
            foreach ($value in $values) {
                switch ($row.Type) {
                    'A' { $null = Add-DnsServerResourceRecordA @addArgs -IPv4Address $value @dnsTarget }
                    'CNAME' { $null = Add-DnsServerResourceRecordCName @addArgs -HostNameAlias $value @dnsTarget }
                    'TXT' { $null = Add-DnsServerResourceRecord @addArgs -Txt -DescriptiveText $value @dnsTarget }
                    'PTR' { $null = Add-DnsServerResourceRecordPtr @addArgs -PtrDomainName $value @dnsTarget }
                    default { throw "Unknown record type '$($row.Type)'." }
                }
                $result.ExtraRecords++
            }
        } catch {
            $message = "DNS record '$($row.Name)' ($($row.Type)) in ${zoneName}: $($_.Exception.Message)"
            $result.Errors.Add($message)
            $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    'ADTestDnsRecordNotCreated', $_.CategoryInfo.Category, $row.Name))
        }
    }

    Write-Verbose ("DNS: $($result.ZonesCreated) zones created, $($result.DeviceRecords) device records, " +
        "$($result.ExtraRecords) other records, $($result.Errors.Count) problems")
    if ($PassThru) { Complete-TestResult -Result $result }

    foreach ($record in $passOn) {
        $PSCmdlet.WriteError($record)
    }
}
