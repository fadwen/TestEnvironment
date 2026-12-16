function Get-ADTestSeedDnsRecord {
    <#
    .SYNOPSIS
        Lists the DNS records the seed data describes
    .DESCRIPTION
        Reads the devices and the DNS records file and gives every record the seed's two zones should
        hold, with the prefix and the zone filled in: an address record and its reverse record for each
        device that has an address, and the records that are not a device. The seed step writes from
        this list and the verifier compares with it, so the two cannot disagree on a name.
    .PARAMETER Zone
        The zones of the seed, as Get-ADTestSeedZone returns them
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironment.ADSeedDnsRecord. An object with Kind (Forward or Reverse), Name, Type, Value
        and IsDevice, one for each value: a name with two addresses gives two.
    .EXAMPLE
        Get-ADTestSeedDnsRecord -Zone (Get-ADTestSeedZone)

        Lists every record, the devices first.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.ADSeedDnsRecord')]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Zone
    )

    $prefix = (Get-ADTestSeedMarker).Prefix.ToLowerInvariant()
    $dataPath = Get-ADTestDataPath

    $devicePath = Join-Path -Path $dataPath -ChildPath 'ADDevices.csv'
    foreach ($device in @(Import-Csv -LiteralPath $devicePath -Encoding UTF8 | Where-Object { $_.IPAddress })) {
        $name = ('{0}{1}' -f $prefix, $device.DeviceName).ToLowerInvariant()
        $octets = $device.IPAddress -split '\.'
        [PSCustomObject]@{
            PSTypeName = 'TestEnvironment.ADSeedDnsRecord'
            Kind = 'Forward'
            Name = $name
            Type = 'A'
            Value = $device.IPAddress
            IsDevice = $true
        }
        # The reverse zone covers a /16, so the name in it is the last two octets, the last one first.
        [PSCustomObject]@{
            PSTypeName = 'TestEnvironment.ADSeedDnsRecord'
            Kind = 'Reverse'
            Name = '{0}.{1}' -f $octets[3], $octets[2]
            Type = 'PTR'
            Value = '{0}.{1}.' -f $name, $Zone.Forward
            IsDevice = $true
        }
    }

    $recordPath = Join-Path -Path $dataPath -ChildPath 'ADDnsRecords.csv'
    foreach ($row in @(Import-Csv -LiteralPath $recordPath -Encoding UTF8)) {
        foreach ($value in @(($row.Data -split ';') | Where-Object { $_ })) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.ADSeedDnsRecord'
                Kind = $row.Zone
                Name = $row.Name
                Type = $row.Type
                # {prefix} and {zone} become the session's prefix and the forward zone, so an alias
                # target is a seeded computer's real name.
                Value = $value.Replace('{prefix}', $prefix).Replace('{zone}', $Zone.Forward)
                IsDevice = $false
            }
        }
    }
}
