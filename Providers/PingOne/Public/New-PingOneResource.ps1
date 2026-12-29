function New-PingOneResource {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded custom resources and the scopes on them
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('PingOneResourceResult')]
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

    $dataFile = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOneResources.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($Key) { $rows = @($rows | Where-Object { $Key -contains $_.Key }) }

    try {
        $existing = @{}
        foreach ($resource in (Invoke-PingOneRequest @listing -Path 'resources')) {
            $existing[[string]$resource.name] = $resource
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $created = [System.Collections.Generic.List[object]]::new()
    $reused = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $scopesCreated = 0

    foreach ($row in $rows) {
        $name = Resolve-PingOneSeedName -Key $row.Name -Kind DisplayName -Connection $connection
        $resource = $null

        if ($existing.ContainsKey($name)) {
            Write-Verbose "Resource $name already exists; reusing"
            $resource = $existing[$name]
            $reused.Add([PSCustomObject]@{
                    PSTypeName = 'PingOneResource'
                    Key = $row.Key
                    Name = $name
                    Id = $resource.id
                })
        } else {
            if (-not $PSCmdlet.ShouldProcess($name, 'Create PingOne resource')) { continue }

            # The audience takes the prefix too, because it is the value an access token names
            # and two environments seeded from the same data must not mint look-alike tokens.
            $body = @{
                name = $name
                description = '{0} {1}' -f $row.Description, $marker.Tag
                audience = ('{0}{1}' -f $marker.Prefix, $row.Audience).ToLowerInvariant()
                accessTokenValiditySeconds = [int]$row.TokenSeconds
            }

            try {
                $requestArgs = @{ Method = 'POST'; Path = 'resources'; Body = $body; Connection = $connection }
                $resource = Invoke-PingOneRequest @requestArgs
                $created.Add([PSCustomObject]@{
                        PSTypeName = 'PingOneResource'
                        Key = $row.Key
                        Name = $name
                        Id = $resource.id
                    })
                Write-Verbose "Created resource $name"
            } catch {
                $message = "Could not create resource ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
        }

        $existingScopes = @{}
        try {
            foreach ($scope in (Invoke-PingOneRequest @listing -Path "resources/$($resource.id)/scopes")) {
                $existingScopes[[string]$scope.name] = $scope
            }
        } catch {
            $message = ("Could not read the scopes of resource ${name}, so none was added: " +
                $_.Exception.Message)
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }

        foreach ($scopeName in @(($row.Scopes -split ';') | Where-Object { $_ })) {
            if ($existingScopes.ContainsKey($scopeName)) { continue }
            if (-not $PSCmdlet.ShouldProcess("$name/$scopeName", 'Create PingOne resource scope')) { continue }

            try {
                $requestArgs = @{
                    Method = 'POST'
                    Path = "resources/$($resource.id)/scopes"
                    Body = @{ name = $scopeName; description = $marker.Tag }
                    Connection = $connection
                }
                $null = Invoke-PingOneRequest @requestArgs
                $scopesCreated++
            } catch {
                $message = "Could not create scope $scopeName on ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
            }
        }
    }

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'PingOneResourceResult'
            TotalResources = @($rows).Count
            CreatedResources = $created.Count
            ReusedResources = $reused.Count
            ScopesCreated = $scopesCreated
            Resources = (@($created) + @($reused))
            Errors = $errors.ToArray()
        }
    }
}
