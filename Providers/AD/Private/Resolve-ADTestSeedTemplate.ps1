function Resolve-ADTestSeedTemplate {
    <#
    .SYNOPSIS
        Turns a column of templates in the seed data into the names in the domain

    .DESCRIPTION
        ADServiceAccounts.csv holds the service principal names of an account, and the ones it may
        delegate to, as templates separated by semicolons, and so does ADDnsRecords.csv the values of a
        record. {prefix} becomes the prefix of the session in lower case and {zone} the seed's forward
        DNS zone, so that a name resolves to a computer this module created. The steps that write the
        names, the list of the DNS records and the verification that compares both ask here, so that the
        host in a principal name is the one in the record.

    .PARAMETER Template
        The text of the column. An empty one names nothing.

    .PARAMETER Prefix
        The prefix of the seed, as Get-ADTestSeedMarker gives it.

    .PARAMETER ZoneName
        The name of the seed's forward DNS zone, as Get-ADTestSeedZone gives it.

    .INPUTS
        None.

    .OUTPUTS
        System.String. One name for each template.

    .EXAMPLE
        Resolve-ADTestSeedTemplate -Template $row.DelegateTo -Prefix 'ZZ-TEST-' -ZoneName $zone.Forward

        DESCRIPTION: Resolves the delegation targets of one account
        OUTPUT: MSSQLSvc/zz-test-sea-sql-001.zz-test-lab.contoso.com:1433
        USE CASE: Writing the delegation, and checking that it is there

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Template,

        [Parameter(Mandatory)]
        [string]$Prefix,

        [Parameter(Mandatory)]
        [string]$ZoneName
    )

    foreach ($item in ($Template -split ';')) {
        if ($item) { $item.Replace('{prefix}', $Prefix.ToLowerInvariant()).Replace('{zone}', $ZoneName) }
    }
}
