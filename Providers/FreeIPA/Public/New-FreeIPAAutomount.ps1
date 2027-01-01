function New-FreeIPAAutomount {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded automount location, maps and keys
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPAAutomountResult')]
    param(
        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPAAutomount.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPAAutomountResult'
        LocationsCreated = 0
        MapsCreated = 0
        MapsUpdated = 0
        KeysCreated = 0
        KeysUpdated = 0
        Keys = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type AutomountLocations @listArgs)) {
            $existing[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # The seed file names the NFS host against the seed domain with a prefix placeholder;
    # the seed's forward zone, where the host really lives, and the session's prefix go in.
    $zone = Get-FreeIPASeedZone -Marker $marker -Connection $connection
    $substitute = { param($text) ([string]$text).Replace('{prefix}', $marker.NamePrefix).Replace($script:FreeIPADefaultSeedDomain, $zone.Forward) }

    $keys = [System.Collections.Generic.List[object]]::new()

    foreach ($row in ($rows | Where-Object -Property Kind -EQ -Value 'Location')) {
        $location = Resolve-FreeIPASeedName -Key $row.Location -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($location, 'Create FreeIPA automount location')) { continue }
        try {
            if (-not $existing.ContainsKey($location)) {
                $null = Invoke-FreeIPARequest -Method 'automountlocation_add' -Arguments $location -Connection $connection
                $result.LocationsCreated++
                Write-Verbose "Created automount location $location"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to create automount location '$location': $($_.Exception.Message)"
                ErrorId = 'FreeIPAAutomountLocationNotCreated'
                TargetObject = $location
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    foreach ($row in ($rows | Where-Object -Property Kind -EQ -Value 'Map')) {
        $location = Resolve-FreeIPASeedName -Key $row.Location -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess("$($row.Map) in $location", 'Create FreeIPA automount map')) { continue }
        $action = 'create'
        try {
            $shown = Invoke-FreeIPARequest -Method 'automountmap_show' -Arguments @($location, $row.Map) -Connection $connection -IgnoreError 'NotFound'
            if ($shown) {
                $action = 'update'
                $null = Invoke-FreeIPARequest -Method 'automountmap_mod' -Arguments @($location, $row.Map) -Options @{ description = $row.Description } -Connection $connection -IgnoreError 'EmptyModlist'
                $result.MapsUpdated++
            } else {
                # The mount point travels as 'key', the name the API gives what the CLI calls
                # --mount: it becomes the key of the entry in the parent map.
                $null = Invoke-FreeIPARequest -Method 'automountmap_add_indirect' -Arguments @($location, $row.Map) -Connection $connection -Options @{
                    key = $row.MountPoint
                    description = $row.Description
                }
                $result.MapsCreated++
                Write-Verbose "Created automount map $($row.Map) in $location"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action automount map '$($row.Map)': $($_.Exception.Message)"
                ErrorId = 'FreeIPAAutomountMapNotCreated'
                TargetObject = $row.Map
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    foreach ($row in ($rows | Where-Object -Property Kind -EQ -Value 'Key')) {
        $location = Resolve-FreeIPASeedName -Key $row.Location -Marker $marker -Connection $connection
        $info = & $substitute $row.Info
        if (-not $PSCmdlet.ShouldProcess("$($row.Key) in $($row.Map) ($location)", 'Create FreeIPA automount key')) { continue }
        $action = 'create'
        try {
            # A missing key answers EmptyResult rather than NotFound, unlike every other show.
            $shown = Invoke-FreeIPARequest -Method 'automountkey_show' -Arguments @($location, $row.Map) -Options @{ automountkey = $row.Key } -Connection $connection -IgnoreError 'NotFound', 'EmptyResult'
            if ($shown) {
                $action = 'update'
                $null = Invoke-FreeIPARequest -Method 'automountkey_mod' -Arguments @($location, $row.Map) -Connection $connection -IgnoreError 'EmptyModlist' -Options @{
                    automountkey = $row.Key
                    automountinformation = $info
                }
                $result.KeysUpdated++
            } else {
                $null = Invoke-FreeIPARequest -Method 'automountkey_add' -Arguments @($location, $row.Map) -Connection $connection -Options @{
                    automountkey = $row.Key
                    automountinformation = $info
                }
                $result.KeysCreated++
                Write-Verbose "Created automount key $($row.Key) in $($row.Map)"
            }
            $keys.Add([PSCustomObject]@{ Location = $location; Map = $row.Map; Key = $row.Key; Info = $info })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action automount key '$($row.Key)': $($_.Exception.Message)"
                ErrorId = 'FreeIPAAutomountKeyNotCreated'
                TargetObject = $row.Key
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Keys = $keys.ToArray()
    Write-Verbose "Automount: $($result.LocationsCreated) locations, $($result.MapsCreated) maps created, $($result.KeysCreated) keys created, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
