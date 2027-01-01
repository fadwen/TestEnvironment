function Get-FreeIPAHostAddressPlan {
    <#
    .SYNOPSIS
        Decides what a host's address needs, from the records that are there

    .DESCRIPTION
        FreeIPA writes the address record of a new host, and the reverse record, when host_add is given
        ip_address. It refuses the whole host when a record already holds that address, and that is so for
        the seed's own records too: host_del leaves them unless it is asked to remove them. So the address
        is sent only when it is not there yet.

        What is there and right is left as it is. When only the reverse record outlived the host, the
        address is sent with no_reverse. When only the address record did, nothing is sent, and the
        reverse record is written by itself. Where the seed has no reverse zone for the address, no
        reverse record is written: without no_reverse FreeIPA looks for a zone of the realm that covers
        the address, and writes into somebody else's. A record that says something else is a problem, and the host
        is not created: which of the two is wrong is not for the seed to decide.

        An address that a record of another name holds is not looked for here. The realm refuses it.

        A host that exists is asked about as well, for the addresses that it has and for a reverse record
        that it lacks. host_mod takes no address, so nothing of Options applies to it, and a Problem does
        not keep it from being updated.

    .PARAMETER Fqdn
        The full name of the host, under the seed's forward zone.

    .PARAMETER IPAddress
        The address that the data gives the host.

    .PARAMETER Zone
        The seed's zones, from Get-FreeIPASeedZone.

    .PARAMETER RecordByName
        The records in the seed's zones, by 'Forward' or 'Reverse', a slash and the name in the zone.

    .PARAMETER HasReverseZone
        The seed's reverse zone exists, so a reverse record can be written.

    .INPUTS
        None.

    .OUTPUTS
        FreeIPAHostAddressPlan with Address, what the forward record holds or $null, Options for host_add,
        the Pointer to write afterwards or $null, and the Problem that keeps the host from being created
        or $null.

    .EXAMPLE
        $zone = Get-FreeIPASeedZone
        Get-FreeIPAHostAddressPlan -Fqdn "zz-test-web01.$($zone.Forward)" -IPAddress 10.213.0.11 -Zone $zone -RecordByName @{}

        Options holds ip_address, because no record is there.
    #>
    [CmdletBinding()]
    [OutputType('FreeIPAHostAddressPlan')]
    param(
        [Parameter(Mandatory)]
        [string]$Fqdn,

        [Parameter(Mandatory)]
        [string]$IPAddress,

        [Parameter(Mandatory)]
        [PSObject]$Zone,

        [Parameter(Mandatory)]
        [hashtable]$RecordByName,

        [Parameter()]
        [switch]$HasReverseZone
    )

    $valuesOf = {
        param($Record, $Attribute)
        if ($Record -and $Record.PSObject.Properties[$Attribute]) {
            $Record.$Attribute | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('.') }
        }
    }
    $plan = [PSCustomObject]@{
        PSTypeName = 'FreeIPAHostAddressPlan'
        Address = $null
        Options = @{}
        Pointer = $null
        Problem = $null
    }

    $hostLabel = $Fqdn.Substring(0, $Fqdn.Length - $Zone.Forward.Length - 1)
    $addresses = @(& $valuesOf $RecordByName["Forward/$hostLabel"] 'arecord')
    if ($addresses.Count -gt 0) { $plan.Address = $addresses -join ', ' }

    # The reverse zone is for one /16, so a name in it is the last two octets, the last one first.
    $pointerName = $null
    $targets = @()
    if ($HasReverseZone -and $IPAddress.StartsWith("$($script:FreeIPASeedSubnet).", [StringComparison]::Ordinal)) {
        $octets = $IPAddress -split '\.'
        $pointerName = '{0}.{1}' -f $octets[3], $octets[2]
        $targets = @(& $valuesOf $RecordByName["Reverse/$pointerName"] 'ptrrecord')
    }

    $otherAddresses = @($addresses | Where-Object {
            -not [string]::Equals($_, $IPAddress, [StringComparison]::Ordinal)
        })
    $otherTargets = @($targets | Where-Object {
            -not [string]::Equals($_, $Fqdn, [StringComparison]::OrdinalIgnoreCase)
        })
    $advice = 'Delete the record that is wrong, and run the step again.'
    if ($otherAddresses.Count -gt 0) {
        $plan.Problem = ("the zone $($Zone.Forward) already gives it the address $($otherAddresses -join ', '), " +
            "and the data asks for $IPAddress. $advice")
        return $plan
    }
    if ($otherTargets.Count -gt 0) {
        $plan.Problem = ("the reverse record of its address $IPAddress already names " +
            "$($otherTargets -join ', '). $advice")
        return $plan
    }

    if ($addresses.Count -eq 0) {
        $plan.Options['ip_address'] = $IPAddress
        if (-not $pointerName -or $targets.Count -gt 0) { $plan.Options['no_reverse'] = $true }
    } elseif ($pointerName -and $targets.Count -eq 0) {
        $plan.Pointer = [PSCustomObject]@{ Zone = $Zone.Reverse; Name = $pointerName; Target = "$Fqdn."; Fqdn = $Fqdn }
    }
    $plan
}
