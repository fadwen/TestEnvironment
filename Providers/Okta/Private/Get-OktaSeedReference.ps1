function Get-OktaSeedReference {
    <#
    .SYNOPSIS
    Finds the seeded groups or network zones that other seed rows name by key.

    .DESCRIPTION
    A group rule, a policy and an app name a group in the seed data by its key, and a policy names a
    network zone. This lists the objects once and maps each key to the one that is proved to be the
    seed's. It also keeps the keys whose object is there and is not proved, because a step that says
    such an object does not exist sends a person to create what Okta already has.

    Get-OktaMissingReferenceReason words both cases for a key that has no object here.

    .PARAMETER Type
    The kind of object.

    .PARAMETER Connection
    The connection, for its Prefix and SeedMarker.

    .EXAMPLE
    $groups = Get-OktaSeedReference -Type Groups -Connection $connection -ErrorAction Stop
    $groups.ByKey['App-Admins'].id

    Gets the id of the group that the seed data calls App-Admins.

    .INPUTS
    None.

    .OUTPUTS
    OktaSeedReference. Type is the kind of object, Object every proved one as Okta returned it, ByKey the
    one of each key, KeyById the key of each id, and Unproved the name of each key that has only an object
    without the proof, spelled as the seed spells it. RowByKey is the seed row of each key, and SeedMarker
    the marker of the connection, which both say what would prove such an object.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType('OktaSeedReference')]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Groups', 'NetworkZones')]
        [string]$Type,

        [Parameter(Mandatory)]
        [hashtable]$Connection
    )

    $unprovenName = [System.Collections.Generic.List[string]]::new()
    try {
        $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath "Okta$Type.csv"
        $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8 -ErrorAction Stop)
        $found = @(
            if ($Type -eq 'Groups') {
                $groupArgs = @{
                    Prefix = $Connection.Prefix
                    SeedMarker = $Connection.SeedMarker
                    UnprovenName = $unprovenName
                    ErrorAction = 'Stop'
                }
                Get-OktaSeededGroup @groupArgs
            } else {
                $objectArgs = @{
                    Type = $Type
                    Connection = $Connection
                    UnprovenName = $unprovenName
                    ErrorAction = 'Stop'
                }
                Get-OktaSeededObject @objectArgs
            }
        )
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # Okta's own names, which New-OktaGroup compares without regard to case.
    $ignoreCase = [System.StringComparer]::OrdinalIgnoreCase
    $objectByName = [System.Collections.Generic.Dictionary[string, object]]::new($ignoreCase)
    $namePath = if ($script:OktaNamePath.ContainsKey($Type)) { $script:OktaNamePath[$Type] } else { 'name' }
    foreach ($item in $found) {
        $objectByName[[string](Get-OktaObjectProperty -InputObject $item -Path $namePath)] = $item
    }
    $unprovenSet = [System.Collections.Generic.HashSet[string]]::new($unprovenName, $ignoreCase)

    $byKey = @{}
    $keyById = @{}
    $unproved = @{}
    $rowByKey = @{}
    foreach ($row in $rows) {
        $rowByKey[$row.Name] = $row
        # The data names a group by an ASCII key, and Okta knows it by its display name.
        $suffix = if ($Type -eq 'Groups') { $row.DisplayName } else { $row.Name }
        $name = '{0}-{1}' -f $Connection.Prefix, $suffix
        if ($objectByName.ContainsKey($name)) {
            $byKey[$row.Name] = $objectByName[$name]
            $keyById[[string]$objectByName[$name].id] = $row.Name
        } elseif ($unprovenSet.Contains($name)) {
            $unproved[$row.Name] = $name
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'OktaSeedReference'
        Type = $Type
        Object = $found
        ByKey = $byKey
        KeyById = $keyById
        Unproved = $unproved
        RowByKey = $rowByKey
        SeedMarker = $Connection.SeedMarker
    }
}
