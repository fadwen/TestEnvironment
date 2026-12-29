function New-PingOneApplication {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded applications and grants them their resource scopes
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('PingOneApplicationResult')]
    param(
        [Parameter()]
        [string[]]$Key,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-PingOneConnection
    # Every listing below is a paged GET on this connection.
    $listing = @{ Method = 'GET'; Paginate = $true; Connection = $connection; ErrorAction = 'Stop' }
    $marker = Get-PingOneSeedMarker -Prefix $connection.Prefix
    $dataPath = Get-PingOneDataPath

    $dataFile = Join-Path -Path $dataPath -ChildPath 'PingOneApplications.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($Key) { $rows = @($rows | Where-Object { $Key -contains $_.Key }) }

    # Groups and resources, by the name the seed gave them.
    $groupNameByKey = @{}
    $dataFile = Join-Path -Path $dataPath -ChildPath 'PingOneGroups.csv'
    foreach ($groupRow in @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)) {
        $seedName = Resolve-PingOneSeedName -Key $groupRow.Name -Kind DisplayName -Connection $connection
        $groupNameByKey[$groupRow.Key] = $seedName
    }
    try {
        $groupByName = @{}
        foreach ($group in (Invoke-PingOneRequest @listing -Path 'groups')) {
            $groupByName[[string]$group.name] = $group
        }

        $resourceNameByKey = @{}
        $dataFile = Join-Path -Path $dataPath -ChildPath 'PingOneResources.csv'
        foreach ($resourceRow in @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)) {
            $seedName = Resolve-PingOneSeedName -Key $resourceRow.Name -Kind DisplayName -Connection $connection
            $resourceNameByKey[$resourceRow.Key] = $seedName
        }
        $resourceByName = @{}
        foreach ($resource in (Invoke-PingOneRequest @listing -Path 'resources')) {
            $resourceByName[[string]$resource.name] = $resource
        }

        $existing = @{}
        foreach ($application in (Invoke-PingOneRequest @listing -Path 'applications')) {
            $existing[[string]$application.name] = $application
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $created = [System.Collections.Generic.List[object]]::new()
    $reused = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $grantsApplied = 0

    $split = { param($value) @(([string]$value -split ';') | Where-Object { $_ }) }
    $expand = { param($value) ([string]$value).Replace('{domain}', $connection.EmailDomain) }

    foreach ($row in $rows) {
        $name = Resolve-PingOneSeedName -Key $row.Name -Kind DisplayName -Connection $connection
        $application = $null

        if ($existing.ContainsKey($name)) {
            Write-Verbose "Application $name already exists; reusing"
            $application = $existing[$name]
            $reused.Add([PSCustomObject]@{
                    PSTypeName = 'PingOneApplication'
                    Key = $row.Key
                    Name = $name
                    Id = $application.id
                    Protocol = $application.protocol
                })
        } else {
            if (-not $PSCmdlet.ShouldProcess($name, 'Create PingOne application')) { continue }

            $body = @{
                name = $name
                description = '{0} {1}' -f $row.Purpose, $marker.Tag
                enabled = [bool]::Parse($row.Enabled)
                type = $row.Type
                protocol = $row.Protocol
            }

            if ($row.Protocol -eq 'SAML') {
                $body['spEntityId'] = & $expand $row.SpEntityId
                $body['acsUrls'] = @(& $split (& $expand $row.AcsUrls))
                $body['assertionDuration'] = 3600
            } else {
                $body['grantTypes'] = @(& $split $row.GrantTypes)
                $body['responseTypes'] = @(& $split $row.ResponseTypes)
                $body['tokenEndpointAuthMethod'] = $row.TokenAuth
                $body['redirectUris'] = @(& $split (& $expand $row.RedirectUris))

                # A public client runs safely only with PKCE, so it is never seeded without it.
                if ($row.TokenAuth -eq 'NONE') { $body['pkceEnforcement'] = 'S256_REQUIRED' }
            }

            $assignedGroupIds = foreach ($groupKey in (& $split $row.AssignGroups)) {
                $groupName = $groupNameByKey[$groupKey]
                if ($groupName -and $groupByName.ContainsKey($groupName)) {
                    @{ id = $groupByName[$groupName].id }
                } else {
                    $message = "Group '$groupKey' for application $name does not exist; run New-PingOneGroup first"
                    Add-TestStepFailure -ErrorList $errors -Message $message
                }
            }
            if (@($assignedGroupIds).Count -gt 0) {
                $body['accessControl'] = @{ group = @{ type = 'ANY_GROUP'; groups = @($assignedGroupIds) } }
            }

            try {
                $requestArgs = @{ Method = 'POST'; Path = 'applications'; Body = $body; Connection = $connection }
                $application = Invoke-PingOneRequest @requestArgs
                $created.Add([PSCustomObject]@{
                        PSTypeName = 'PingOneApplication'
                        Key = $row.Key
                        Name = $name
                        Id = $application.id
                        Protocol = $row.Protocol
                    })
                Write-Verbose "Created application $name"
            } catch {
                $message = "Could not create application ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
        }

        # Grants, one per resource. SAML applications are granted nothing, because they are
        # not issued access tokens.
        if ($row.Protocol -eq 'SAML') { continue }

        $scopesByResource = @{}
        foreach ($entry in (& $split $row.Scopes)) {
            $resourceKey, $scopeName = $entry -split ':', 2
            if (-not $scopesByResource.ContainsKey($resourceKey)) {
                $scopesByResource[$resourceKey] = [System.Collections.Generic.List[string]]::new()
            }
            $scopesByResource[$resourceKey].Add($scopeName)
        }
        if ($scopesByResource.Count -eq 0) { continue }

        try {
            $existingGrants = @(Invoke-PingOneRequest @listing -Path "applications/$($application.id)/grants")
        } catch {
            $message = ("Could not read the grants of application ${name}, so none was added: " +
                $_.Exception.Message)
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }

        foreach ($resourceKey in $scopesByResource.Keys) {
            $resourceName = $resourceNameByKey[$resourceKey]
            $resource = $null
            if ($resourceName) { $resource = $resourceByName[$resourceName] }
            # A preview made no resource and no scope, so there a missing one is no error.
            if (-not $resource -and -not $WhatIfPreference) {
                $message = ("Resource '$resourceKey' for application $name does not exist; " +
                    'run New-PingOneResource first')
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }

            $granted = @($existingGrants | Where-Object { $resource -and $_.resource.id -eq $resource.id })
            if ($granted.Count -gt 0) { continue }

            $scopeObjects = @()
            if ($resource) {
                try {
                    $scopeObjects = @(Invoke-PingOneRequest @listing -Path "resources/$($resource.id)/scopes")
                } catch {
                    $message = ("Could not read the scopes of $resourceName, so application $name was not " +
                        "granted any: $($_.Exception.Message)")
                    Add-TestStepFailure -ErrorList $errors -Message $message
                    continue
                }
            }
            $wanted = foreach ($scopeName in $scopesByResource[$resourceKey]) {
                $match = @($scopeObjects | Where-Object { $_.name -eq $scopeName })
                if ($match) {
                    @{ id = $match[0].id }
                } elseif (-not $WhatIfPreference) {
                    $message = "Scope '$scopeName' on $resourceName does not exist for application $name"
                    Add-TestStepFailure -ErrorList $errors -Message $message
                }
            }
            if (@($wanted).Count -eq 0 -and -not $WhatIfPreference) { continue }

            if (-not $PSCmdlet.ShouldProcess("$name -> $resourceName", 'Grant PingOne resource scopes')) {
                continue
            }

            try {
                $requestArgs = @{
                    Method = 'POST'
                    Path = "applications/$($application.id)/grants"
                    Body = @{ resource = @{ id = $resource.id }; scopes = @($wanted) }
                    Connection = $connection
                }
                $null = Invoke-PingOneRequest @requestArgs
                $grantsApplied++
            } catch {
                $message = "Could not grant $resourceName to ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
            }
        }
    }

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'PingOneApplicationResult'
            TotalApplications = @($rows).Count
            CreatedApplications = $created.Count
            ReusedApplications = $reused.Count
            GrantsApplied = $grantsApplied
            Applications = (@($created) + @($reused))
            Errors = $errors.ToArray()
        }
    }
}
