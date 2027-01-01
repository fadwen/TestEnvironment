function Test-OktaSeededObject {
    <#
    .SYNOPSIS
    Tests whether an Okta object that looks like a seeded one is the seed's.

    .DESCRIPTION
    A name is never enough: a real object can be named like a seeded one after somebody copies the
    naming convention, and Okta has no undo. Each type is proved by the prefix and by a second
    thing it holds, which depends on what Okta lets that type carry:

    - Policies: the description ends with the seed marker.
    - Groups: the description ends with the seed marker, and the group is one that was made in Okta,
      neither built in nor imported from an app.
    - Apps: the profile has the seed tag, or an address of the app is under the seed email domain.
      Okta accepts a profile on any app and discards it, without an error, for every sign-on mode
      except OPENID_CONNECT, so the tag alone found one seeded app of eight. Every seeded app has an
      address under that domain, in settings.app.url or in the redirect URIs of an OIDC app.
    - UserTypes: the name is one the seed data gives, it is not the org's default type, and the
      description ends with the seed marker. Releases before the marker was written gave the type
      its display name and description straight from the seed data, so a type that carries both
      word for word is proved as well.
    - EventHooks: the name is one the seed data gives and the hook posts to the address that row
      gives, which is under example.com.
    - TrustedOrigins: the name is one the seed data gives and the origin is the one in that row,
      which is under example.com.
    - NetworkZones: the name is one the seed data gives, and the zone has that row's usage and
      exactly its gateways, which are documentation ranges, and no proxies.
    - GroupRules: every group the rule assigns to is a seeded one. Where some or all of them no
      longer exist, as after a teardown that stopped halfway, what is left must be seeded and the
      expression must be the one in the seed data.

    An event hook, trusted origin, network zone, group rule or app without the tag that somebody changed
    to point at something real is therefore not the seed's any more. The marker of a policy, group or
    user type and the tag of an app say who made the object and nothing of what it holds, so one that
    was changed and kept them still is.

    The seed, the report, the verifier and the teardown all ask this function, so what one calls
    seeded is what the others do.

    .PARAMETER Type
    The kind of object.

    .PARAMETER InputObject
    One object as the list endpoint of its type returns it.

    .PARAMETER Connection
    The connection, for its Prefix, its SeedMarker, which an app does not need, and the EmailDomain,
    which only an app needs.

    .PARAMETER SeededGroupId
    The ids of the groups proved to be the seed's, which a group rule is judged by. Looked up when
    it is not given.

    .EXAMPLE
    Test-OktaSeededObject -Type Policies -InputObject $policy -Connection (Get-OktaConnection)

    Returns $true for a prefixed policy whose description ends with the marker.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(
            'EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones', 'GroupRules', 'UserTypes', 'Groups',
            'Apps')]
        [string]$Type,

        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SeededGroupId
    )

    $namePath = if ($script:OktaNamePath.ContainsKey($Type)) { $script:OktaNamePath[$Type] } else { 'name' }
    $name = [string](Get-OktaObjectProperty -InputObject $InputObject -Path $namePath)
    if (-not (Test-OktaSeedName -Type $Type -Name $name -Connection $Connection)) {
        return $false
    }

    if ($Type -eq 'Apps') {
        $seedTag = Get-OktaSeedTag -Prefix $Connection.Prefix
        if ((Get-OktaObjectProperty -InputObject $InputObject -Path 'profile.labSeedTag') -eq $seedTag) {
            return $true
        }

        $domain = $Connection.EmailDomain.TrimStart('@')
        $addresses = @(
            Get-OktaObjectProperty -InputObject $InputObject -Path 'settings.app.url'
            Get-OktaObjectProperty -InputObject $InputObject -Path 'settings.oauthClient.redirect_uris'
        )
        foreach ($address in ($addresses | Where-Object { $_ })) {
            $uri = $null
            if (-not [uri]::TryCreate([string]$address, [System.UriKind]::Absolute, [ref]$uri)) { continue }

            # The domain itself, or a name that ends in it after a dot. A pattern with a wildcard on
            # both sides would take notoktalab.example.com.evil.test as well.
            if ([string]::Equals($uri.Host, $domain, [System.StringComparison]::OrdinalIgnoreCase) -or
                $uri.Host.EndsWith(".$domain", [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
        return $false
    }

    $descriptionPath = if ($Type -eq 'Groups') { 'profile.description' } else { 'description' }
    $description = [string](Get-OktaObjectProperty -InputObject $InputObject -Path $descriptionPath)
    $hasMarker = (-not [string]::IsNullOrEmpty($Connection.SeedMarker) -and
        $description.EndsWith($Connection.SeedMarker, [System.StringComparison]::OrdinalIgnoreCase))
    if ($Type -eq 'Policies') {
        return $hasMarker
    }
    if ($Type -eq 'Groups') {
        return ($hasMarker -and (Get-OktaObjectProperty -InputObject $InputObject -Path 'type') -eq 'OKTA_GROUP')
    }

    $row = Get-OktaSeedRow -Type $Type -Name $name -Connection $Connection
    if ($null -eq $row -and $Type -ne 'GroupRules') {
        return $false
    }

    switch ($Type) {
        'UserTypes' {
            if (Get-OktaObjectProperty -InputObject $InputObject -Path 'default') {
                return $false
            }
            $displayName = [string](Get-OktaObjectProperty -InputObject $InputObject -Path 'displayName')
            $seedDisplayName = '{0}-{1}' -f $Connection.Prefix, $row.DisplayName
            $isUnmarkedSeed = $displayName -ceq $seedDisplayName -and $description -ceq $row.Description
            return ($hasMarker -or $isUnmarkedSeed)
        }

        'EventHooks' {
            $uri = [string](Get-OktaObjectProperty -InputObject $InputObject -Path 'channel.config.uri')
            return ($uri -eq $row.Uri)
        }

        'TrustedOrigins' {
            $origin = [string](Get-OktaObjectProperty -InputObject $InputObject -Path 'origin')
            return ($origin.TrimEnd('/') -eq $row.Origin.TrimEnd('/'))
        }

        'NetworkZones' {
            $usage = [string](Get-OktaObjectProperty -InputObject $InputObject -Path 'usage')
            $proxies = @(Get-OktaObjectProperty -InputObject $InputObject -Path 'proxies' |
                    Where-Object { $null -ne $_ })
            $gateways = @(Get-OktaObjectProperty -InputObject $InputObject -Path 'gateways' |
                    ForEach-Object { [string](Get-OktaObjectProperty -InputObject $_ -Path 'value') } |
                    Sort-Object -Unique)
            $seedGateways = @($row.Gateways -split ';' | Where-Object { $_ } | Sort-Object -Unique)
            return ($usage -eq $row.Usage -and $proxies.Count -eq 0 -and
                ($gateways -join ';') -eq ($seedGateways -join ';'))
        }

        'GroupRules' {
            $groupIds = $SeededGroupId
            if (-not $PSBoundParameters.ContainsKey('SeededGroupId')) {
                $proofArgs = @{ Prefix = $Connection.Prefix; SeedMarker = $Connection.SeedMarker }
                $groupIds = @(Get-OktaSeededGroup @proofArgs | ForEach-Object { [string]$_.id })
            }

            $targetPath = 'actions.assignUserToGroups.groupIds'
            $targets = @(Get-OktaObjectProperty -InputObject $InputObject -Path $targetPath |
                    Where-Object { $_ })
            $unseeded = @($targets | Where-Object { $groupIds -cnotcontains [string]$_ })
            if ($targets.Count -gt 0 -and $unseeded.Count -eq 0) {
                return $true
            }

            # Not every target is a seeded group that is still there. A rule that fills somebody
            # else's group is not the seed's; one whose groups are gone is judged by its expression.
            $expression = Get-OktaObjectProperty -InputObject $InputObject -Path 'conditions.expression.value'
            if ($null -eq $row -or [string]$expression -cne $row.Expression) {
                return $false
            }
            foreach ($groupId in $unseeded) {
                try {
                    $null = Invoke-OktaRequest -Method GET -Path "/api/v1/groups/$groupId"
                    return $false
                } catch {
                    # A group that is gone is the one answer that keeps the proof. Any other
                    # failure leaves the question open, and the caller has to see it.
                    if ($_.Exception.Message -notmatch 'HTTP 404') {
                        $PSCmdlet.ThrowTerminatingError($_)
                    }
                }
            }
            return $true
        }
    }
}
