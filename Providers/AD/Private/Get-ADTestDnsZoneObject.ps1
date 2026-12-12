function Get-ADTestDnsZoneObject {
    <#
    .SYNOPSIS
        Finds the directory object behind a DNS zone, wherever the partition it lives in

    .DESCRIPTION
        An Active Directory-integrated zone is a directory object, which is what lets this
        provider stamp it with the seed tag and prove later that it created it. Finding that
        object is not as simple as asking for it, because it does not live in the domain
        naming context: a zone replicated to the domain sits under
        `DC=DomainDnsZones,<domain>`, one replicated to the forest under
        `DC=ForestDnsZones,<forest>`, and a legacy one under `CN=MicrosoftDNS,CN=System`.

        A `Get-ADObject` with no search base only looks in the domain naming context, so it
        finds none of the first two and silently returns nothing. That is not a loud failure:
        the zone gets created, the tag never gets written, and teardown then refuses to
        remove a zone this module made because it cannot prove it. That happened, which is
        why the search base is explicit here and why all three partitions are tried.

        A partition this controller does not hold has no zone in it to find. When a partition
        could not be searched for any other reason and the others hold no such zone, the command
        ends with that error: a caller that was told "no zone" would leave a seeded one behind
        and report nothing.

    .PARAMETER ZoneName
        The DNS zone name, as the DNS server reports it.

    .PARAMETER DomainDN
        The domain's distinguished name. Defaults to the connected domain's.

    .PARAMETER ForestDN
        The forest root's distinguished name, which is where DC=ForestDnsZones hangs. Defaults
        to the connected domain's forest, and to DomainDN when that is unknown, which is exact
        only in a single-domain forest: a child domain that searched ForestDnsZones under its
        own DN would miss every forest-replicated zone.

    .INPUTS
        None.

    .OUTPUTS
        The directory object, or nothing when no partition this controller holds has the zone.

    .EXAMPLE
        Get-ADTestDnsZoneObject -ZoneName 'zz-test-lab.ad.contoso.com'

        DESCRIPTION: Finds the object so it can be tagged or checked
        OUTPUT: An ADObject with its adminDescription
        USE CASE: Called when the zone is created, and again at teardown to prove ownership

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ZoneName,

        [Parameter()]
        [string]$DomainDN,

        [Parameter()]
        [string]$ForestDN
    )

    $forestDistinguishedName = $ForestDN
    $domainDistinguishedName = $DomainDN
    if (-not $domainDistinguishedName -or -not $forestDistinguishedName) {
        $domain = Get-ADTestDomain
        if (-not $domainDistinguishedName) { $domainDistinguishedName = $domain.DomainDN }
        if (-not $forestDistinguishedName) { $forestDistinguishedName = $domain.ForestDN }
    }
    if (-not $forestDistinguishedName) { $forestDistinguishedName = $domainDistinguishedName }

    # The forest partition hangs off the forest root, not off the connected domain. The two
    # are the same DN in a single-domain forest, which is why searching under the domain
    # looked right for as long as it was only tried there.
    $searchBases = @(
        "DC=DomainDnsZones,$domainDistinguishedName"
        "DC=ForestDnsZones,$forestDistinguishedName"
        "CN=MicrosoftDNS,CN=System,$domainDistinguishedName"
    )

    $failure = $null
    foreach ($searchBase in $searchBases) {
        try {
            $objectArgs = @{
                LDAPFilter = "(&(objectClass=dnsZone)(name=$ZoneName))"
                SearchBase = $searchBase
                Properties = 'adminDescription'
                ErrorAction = 'Stop'
            }
            $found = Get-ADObject @objectArgs |
                Select-Object -First 1
            if ($found) {
                Write-Verbose "Zone '$ZoneName' found under $searchBase"
                return $found
            }
        } catch {
            # A partition the controller does not hold is answered in one of three ways: as an
            # object that is not there, as a search base outside its own partitions (an invalid
            # argument), or as a referral. A referral has the category of a server that is down,
            # so it is told apart by its code, 8235 (ERROR_DS_REFERRAL).
            $category = $_.CategoryInfo.Category
            $isElsewhere = (Test-ADTestNotFoundError -ErrorRecord $_) -or
            $category -eq [System.Management.Automation.ErrorCategory]::InvalidArgument -or
            $_.FullyQualifiedErrorId -like 'ActiveDirectoryServer:8235,*'
            if ($isElsewhere) {
                Write-Verbose "This controller does not hold $searchBase"
            } else {
                Write-Verbose "Partition $searchBase did not answer: $($_.Exception.Message)"
                if ($null -eq $failure) { $failure = $_ }
            }
        }
    }

    if ($null -ne $failure) {
        $PSCmdlet.ThrowTerminatingError($failure)
    }

    Write-Verbose "No directory object found for zone '$ZoneName'"
    return $null
}
