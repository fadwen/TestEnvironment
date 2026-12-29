function New-OneLoginApiAuthorization {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded API authorization servers and lets seeded apps use them
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OneLoginApiAuthorizationResult')]
    param(
        [Parameter()]
        [string[]]$Key,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OneLoginConnection
    $marker = Get-OneLoginSeedMarker -Prefix $connection.Prefix
    $dataPath = Get-OneLoginDataPath

    $rows = @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath 'OneLoginApiAuthorizations.csv') -Encoding UTF8)
    if ($Key) { $rows = @($rows | Where-Object { $Key -contains $_.Key }) }

    # Client links go to proved seeded apps only: linking somebody else's app would let it ask for a
    # seeded API's tokens, and let a seeded API issue tokens to it.
    $appNameByKey = @{}
    foreach ($appRow in (Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath 'OneLoginApps.csv') -Encoding UTF8)) {
        $appNameByKey[$appRow.Key] = Resolve-OneLoginSeedName -Key $appRow.Name -Kind DisplayName -Connection $connection
    }
    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $appByName = @{}
        foreach ($app in @(Get-OneLoginSeededObject -Type Apps @listArgs)) {
            $appByName[[string]$app.name] = $app
        }

        $existing = @{}
        foreach ($server in @(Invoke-OneLoginRequest -Method GET -Path 'api_authorizations' -Paginate @listArgs)) {
            if ($null -ne $server -and $server.name) { $existing[[string]$server.name] = $server }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $split = { param($value) @(([string]$value -split '\|') | Where-Object { $_ }) }
    $list = {
        param([string]$Path)
        @(Invoke-OneLoginRequest -Method GET -Path $Path @listArgs | ForEach-Object { $_ } |
                Where-Object { $null -ne $_ })
    }

    $created = [System.Collections.Generic.List[object]]::new()
    $reused = [System.Collections.Generic.List[object]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()
    $scopesAdded = 0
    $claimsAdded = 0
    $clientsLinked = 0

    foreach ($row in $rows) {
        $name = Resolve-OneLoginSeedName -Key $row.Name -Kind DisplayName -Connection $connection
        $identifier = 'https://api.{0}/{1}' -f $connection.EmailDomain, ([string]$row.Path).TrimStart('/')
        $server = $null

        if ($existing.ContainsKey($name)) {
            $server = $existing[$name]
            if (-not ([string]$server.description).Contains($marker.Tag)) {
                $message = ("API authorization '$name' already exists without the seed tag in its description. " +
                    "It is somebody else's; it is left alone.")
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
            $reused.Add([PSCustomObject]@{ Key = $row.Key; Name = $name; Id = $server.id })
        } else {
            if (-not $PSCmdlet.ShouldProcess($name, 'Create OneLogin API authorization server')) { continue }
            $body = @{
                name = $name
                description = '{0}. {1}' -f $row.Description, $marker.Description
                configuration = @{
                    resource_identifier = $identifier
                    audiences = @($identifier)
                    access_token_expiration_minutes = [int]$row.TokenMinutes
                }
            }
            try {
                $server = Invoke-OneLoginRequest -Method POST -Path 'api_authorizations' -Body $body -Connection $connection
                $created.Add([PSCustomObject]@{ Key = $row.Key; Name = $name; Id = $server.id })
                Write-Verbose "Created API authorization $name"
            } catch {
                $message = "Could not create API authorization ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
        }

        # Scopes, by value.
        # Read before anything is added. What could not be read is not known to be absent.
        try {
            $scopesThere = @(& $list "api_authorizations/$($server.id)/scopes")
            $claimsThere = @(& $list "api_authorizations/$($server.id)/claims")
            $clientsThere = @(& $list "api_authorizations/$($server.id)/clients")
        } catch {
            $message = ("Could not read what API authorization ${name} holds, so nothing was added to it: " +
                $_.Exception.Message)
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }
        $scopeByValue = @{}
        foreach ($scope in $scopesThere) { $scopeByValue[[string]$scope.value] = $scope }
        foreach ($entry in (& $split $row.Scopes)) {
            $value, $description = $entry -split '=', 2
            if ($scopeByValue.ContainsKey($value)) { continue }
            if (-not $PSCmdlet.ShouldProcess("$name : $value", 'Create OneLogin API scope')) { continue }
            try {
                $scope = Invoke-OneLoginRequest -Method POST -Path "api_authorizations/$($server.id)/scopes" -Body @{ value = $value; description = $description } -Connection $connection
                $scopeByValue[$value] = [PSCustomObject]@{ id = $scope.id; value = $value }
                $scopesAdded++
            } catch {
                $message = "Could not create scope $value on ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
            }
        }

        # Claims, by name.
        $claimNames = @($claimsThere | ForEach-Object { [string]$_.name })
        foreach ($entry in (& $split $row.Claims)) {
            $claim, $source = $entry -split '=', 2
            if ($claimNames -contains $claim) { continue }
            if (-not $PSCmdlet.ShouldProcess("$name : $claim", 'Create OneLogin API claim')) { continue }
            try {
                $null = Invoke-OneLoginRequest -Method POST -Path "api_authorizations/$($server.id)/claims" -Body @{ name = $claim; user_attribute_mappings = $source } -Connection $connection
                $claimsAdded++
            } catch {
                $message = "Could not create claim $claim on ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
            }
        }

        # Clients: seeded apps, each with the scopes the data grants it.
        $linked = @{}
        foreach ($client in $clientsThere) {
            $linked[[string]$client.app_id] = @($client.scopes | ForEach-Object { [string]$_.value })
        }
        foreach ($entry in (& $split $row.Clients)) {
            $appKey, $scopeList = $entry -split '=', 2
            $appName = $appNameByKey[$appKey]
            $app = $appByName[$appName]
            # A preview made no app and no scope, so there a missing one is no error.
            if (-not $app -and -not $WhatIfPreference) {
                $message = ("App '$appKey' for API authorization $name does not exist, or is not seeded; run " +
                    'New-OneLoginApp first')
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
            $wanted = @(([string]$scopeList -split ' ') | Where-Object { $_ })
            $scopeIds = @($wanted | ForEach-Object { if ($scopeByValue.ContainsKey($_)) { [long]$scopeByValue[$_].id } })
            if ($scopeIds.Count -ne $wanted.Count -and -not $WhatIfPreference) {
                $message = "App '$appKey' is granted a scope that API authorization $name does not have"
                Add-TestStepFailure -ErrorList $errors -Message $message
                continue
            }
            $have = $null
            if ($app -and $linked.ContainsKey([string]$app.id)) { $have = @($linked[[string]$app.id]) }
            if ($null -ne $have -and @($wanted | Where-Object { $have -notcontains $_ }).Count -eq 0) { continue }
            if (-not $PSCmdlet.ShouldProcess("$name <- $appName", 'Let a OneLogin app ask for an API')) {
                continue
            }
            try {
                if ($null -eq $have) {
                    $null = Invoke-OneLoginRequest -Method POST -Path "api_authorizations/$($server.id)/clients" -Body @{ app_id = [long]$app.id; scopes = $scopeIds } -Connection $connection
                } else {
                    $null = Invoke-OneLoginRequest -Method PUT -Path "api_authorizations/$($server.id)/clients/$($app.id)" -Body @{ scopes = $scopeIds } -Connection $connection
                }
                $clientsLinked++
            } catch {
                $message = "Could not let $($app.name) ask for ${name}: $($_.Exception.Message)"
                Add-TestStepFailure -ErrorList $errors -Message $message
            }
        }
    }

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'OneLoginApiAuthorizationResult'
            TotalApiAuthorizations = @($rows).Count
            CreatedApiAuthorizations = $created.Count
            ReusedApiAuthorizations = $reused.Count
            ScopesAdded = $scopesAdded
            ClaimsAdded = $claimsAdded
            ClientsLinked = $clientsLinked
            ApiAuthorizations = (@($created) + @($reused))
            Errors = $errors.ToArray()
        }
    }
}
