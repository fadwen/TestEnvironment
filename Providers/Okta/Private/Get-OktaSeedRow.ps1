function Get-OktaSeedRow {
    <#
    .SYNOPSIS
    Gets the seed data row an object's name belongs to.

    .DESCRIPTION
    Reads the data file of the type and returns the row whose name, built the way the seed step
    builds it, is the one given. Returns nothing when no row has that name.

    .PARAMETER Type
    The kind of object.

    .PARAMETER Name
    The name the object has in Okta.

    .PARAMETER Connection
    The connection, for its Prefix.

    .EXAMPLE
    Get-OktaSeedRow -Type EventHooks -Name 'ZZ-TEST-Group-Watcher' -Connection $connection

    Returns the Group-Watcher row of OktaEventHooks.csv.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.PSCustomObject. The row, or nothing.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones', 'GroupRules', 'UserTypes')]
        [string]$Type,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Name,

        [Parameter(Mandatory)]
        [hashtable]$Connection
    )

    $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath "Okta$Type.csv"
    foreach ($row in (Import-Csv -LiteralPath $dataFile -Encoding UTF8)) {
        if ($Name -eq (Get-OktaSeedName -Type $Type -Key $row.Name -Connection $Connection)) {
            return $row
        }
    }
}
