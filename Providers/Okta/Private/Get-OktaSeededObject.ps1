function Get-OktaSeededObject {
    <#
    .SYNOPSIS
    Finds the policies, zones, origins, hooks, rules or user types the seed created.

    .DESCRIPTION
    Lists every object of a type and emits the ones Test-OktaSeededObject proves. The report, the
    verifier and the teardown all find these types here, so they agree on what is seeded.

    .PARAMETER Type
    The kind of object.

    .PARAMETER Connection
    The connection, for its Prefix and SeedMarker.

    .PARAMETER SeededGroupId
    The ids of the groups proved to be the seed's, which a group rule is judged by. Looked up once,
    at the first rule with a seed name, when it is not given.

    .PARAMETER WarnUnproven
    Writes a warning for each object that has a name from the seed and not its proof, saying that
    it is left alone.

    .PARAMETER UnprovenName
    A list that receives the name of each such object. Get-OktaSeedReference tells with it an object
    that is not there from one that is not the seed's.

    .EXAMPLE
    Get-OktaSeededObject -Type NetworkZones -Connection (Get-OktaConnection) -WarnUnproven

    Emits the seeded zones, and warns about a zone that only shares their naming.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.PSCustomObject. Each proved object as Okta returned it.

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
        [hashtable]$Connection,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SeededGroupId,

        [Parameter()]
        [switch]$WarnUnproven,

        [Parameter()]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$UnprovenName
    )

    $listed = switch ($Type) {
        'UserTypes' {
            Invoke-OktaRequest -Method GET -Path '/api/v1/meta/types/user'
        }
        'Policies' {
            # The policy list endpoint requires a type; there is no "all policies" listing. The types
            # are the ones the seed data creates, so a type added there is found here too.
            $policyFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaPolicies.csv'
            $policyTypes = @(Import-Csv -LiteralPath $policyFile -Encoding UTF8 |
                    ForEach-Object { $_.Type } | Where-Object { $_ } | Sort-Object -Unique)
            foreach ($policyType in $policyTypes) {
                $query = @{ type = $policyType; limit = 200 }
                Invoke-OktaRequest -Method GET -Path '/api/v1/policies' -Query $query -Paginate
            }
        }
        default {
            $path = switch ($Type) {
                'EventHooks' { '/api/v1/eventHooks' }
                'TrustedOrigins' { '/api/v1/trustedOrigins' }
                'NetworkZones' { '/api/v1/zones' }
                'GroupRules' { '/api/v1/groups/rules' }
            }
            Invoke-OktaRequest -Method GET -Path $path -Query @{ limit = 200 } -Paginate
        }
    }

    $proofArgs = @{ Type = $Type; Connection = $Connection }
    if ($PSBoundParameters.ContainsKey('SeededGroupId')) {
        $proofArgs['SeededGroupId'] = $SeededGroupId
    }

    foreach ($item in $listed) {
        if ($null -eq $item) {
            continue
        }

        # A group rule asks for the seeded groups, so nothing is proved that has no seed name.
        $name = [string](Get-OktaObjectProperty -InputObject $item -Path 'name')
        if (-not (Test-OktaSeedName -Type $Type -Name $name -Connection $Connection)) {
            continue
        }

        if ($Type -eq 'GroupRules' -and -not $proofArgs.ContainsKey('SeededGroupId')) {
            # Without it the proof lists every group in the org again for each rule.
            $groupArgs = @{ Prefix = $Connection.Prefix; SeedMarker = $Connection.SeedMarker }
            $proofArgs['SeededGroupId'] = @(Get-OktaSeededGroup @groupArgs | ForEach-Object { [string]$_.id })
        }

        if (Test-OktaSeededObject -InputObject $item @proofArgs) {
            $item
            continue
        }
        if ($null -ne $UnprovenName) { $UnprovenName.Add($name) }
        if ($WarnUnproven) { Write-OktaUnprovedWarning -Type $Type -Name $name }
    }
}
