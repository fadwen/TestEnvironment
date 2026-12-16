function Get-ADTestDnsRecord {
    <#
    .SYNOPSIS
        Reads the records of one DNS zone as plain names and values
    .DESCRIPTION
        Asks the DNS server for every record of the zone in one call and gives the types the seed
        writes, A, CNAME, TXT and PTR, in the shape of Get-ADTestSeedDnsRecord. A zone that cannot be
        read is a terminating error, because an empty answer would read as a zone without records.
    .PARAMETER ZoneName
        The name of the zone
    .PARAMETER ComputerName
        The DNS server to ask. Without it the DnsServer cmdlets ask the local computer
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironment.ADDnsRecord. An object with Name, Type and Value.
    .EXAMPLE
        Get-ADTestDnsRecord -ZoneName 'zz-test-lab.contoso.com'

        Lists the records of the seed's forward zone.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.ADDnsRecord')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ZoneName,

        [Parameter()]
        [string]$ComputerName
    )

    $readArgs = @{ ZoneName = $ZoneName; ErrorAction = 'Stop' }
    if ($ComputerName) { $readArgs['ComputerName'] = $ComputerName }
    try {
        $records = @(Get-DnsServerResourceRecord @readArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    foreach ($record in $records) {
        $value = switch ($record.RecordType) {
            'A' { $record.RecordData.IPv4Address }
            'CNAME' { $record.RecordData.HostNameAlias }
            'TXT' { $record.RecordData.DescriptiveText }
            'PTR' { $record.RecordData.PtrDomainName }
        }
        if ($null -eq $value) { continue }
        [PSCustomObject]@{
            PSTypeName = 'TestEnvironment.ADDnsRecord'
            Name = [string]$record.HostName
            Type = [string]$record.RecordType
            Value = [string]$value
        }
    }
}
