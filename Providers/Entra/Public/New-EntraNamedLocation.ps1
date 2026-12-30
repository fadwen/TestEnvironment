function New-EntraNamedLocation {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the named locations Conditional Access policies condition on
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraNamedLocation')]
    param(
        [Parameter()]
        [string[]]$LocationKey,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraNamedLocations')
    if ($LocationKey) {
        $definitions = @($definitions | Where-Object { $LocationKey -contains $_.Key })
        $missing = @($LocationKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for named location key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    # Entra places no uniqueness constraint on a named location's displayName, so without this
    # a re-run creates a second copy of every one of them.
    $existingByName = @{}
    try {
        $listArgs = @{ Type = 'NamedLocations'; SkipDeleted = $true; Connection = $connection }
        foreach ($location in @(Get-EntraSeededObject @listArgs -ErrorAction Stop)) {
            $existingByName[$location.displayName] = $location
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # Written once the result is out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with objects in the tenant and the rows after it not tried.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $index = 0

    foreach ($definition in $definitions) {
        $index++
        $displayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName

        $progressArgs = @{
            Activity = 'Seeding named locations'
            Status = $displayName
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $definitions.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        # Read before anything is decided, in a try, because a cell that is neither TRUE nor FALSE costs this
        # row and not the ones after it, nor the errors that were kept so far.
        $isCountry = $definition.LocationType -eq 'Country'
        try {
            $isTrusted = -not $isCountry -and [bool]::Parse($definition.IsTrusted)
            $includesUnknown = $isCountry -and [bool]::Parse($definition.IncludeUnknown)
        } catch {
            $errorArgs = @{
                Message = ("Named location '$($definition.Key)' has a flag that is neither TRUE nor FALSE: " +
                    (Get-TestErrorMessage -ErrorRecord $_))
                ErrorId = 'EntraLocationFlagInvalid'
                Category = [System.Management.Automation.ErrorCategory]::InvalidData
                TargetObject = $definition.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        if ($existingByName.ContainsKey($displayName)) {
            Write-Verbose "Named location '$displayName' already exists; reusing it"
            if ($PassThru) {
                [PSCustomObject]@{
                    PSTypeName = 'EntraNamedLocation'
                    Key = $definition.Key
                    Id = $existingByName[$displayName].id
                    DisplayName = $displayName
                    LocationType = $definition.LocationType
                    Values = @($definition.Value -split ';' | Where-Object { $_ })
                    IsTrusted = $isTrusted
                    Purpose = $definition.Purpose
                }
            }
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($displayName, 'Create named location')) { continue }

        $values = @($definition.Value -split ';' | Where-Object { $_ } | ForEach-Object { $_.Trim() })

        $body = if ($isCountry) {
            @{
                '@odata.type' = '#microsoft.graph.countryNamedLocation'
                displayName = $displayName
                countriesAndRegions = $values
                # Stated explicitly rather than left to default, because the two behave
                # differently and the difference is invisible unless it is set on purpose: a
                # sign-in Entra cannot geolocate matches a location with this set and misses
                # one without it, however long the country list is.
                includeUnknownCountriesAndRegions = $includesUnknown
            }
        } else {
            @{
                '@odata.type' = '#microsoft.graph.ipNamedLocation'
                displayName = $displayName
                isTrusted = $isTrusted
                ipRanges = @(foreach ($range in $values) {
                        # The OData type is per-range, not per-location, and Graph rejects a
                        # v4 range declared as v6 rather than inferring it.
                        $type = if ($range -like '*:*') { '#microsoft.graph.iPv6CidrRange' } else { '#microsoft.graph.iPv4CidrRange' }
                        @{ '@odata.type' = $type; cidrAddress = $range }
                    })
            }
        }

        try {
            $location = Invoke-EntraRequest -Method POST -Path '/identity/conditionalAccess/namedLocations' -Body $body
        } catch {
            $errorArgs = @{
                Message = ("Failed to create named location '${displayName}': " +
                    (Get-TestErrorMessage -ErrorRecord $_))
                ErrorId = 'EntraLocationNotCreated'
                Category = [System.Management.Automation.ErrorCategory]::WriteError
                TargetObject = $definition.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        if ($PassThru) {
            [PSCustomObject]@{
                PSTypeName = 'EntraNamedLocation'
                Key = $definition.Key
                Id = $location.id
                DisplayName = $displayName
                LocationType = $definition.LocationType
                Values = $values
                IsTrusted = $isTrusted
                Purpose = $definition.Purpose
            }
        }

        Write-Verbose "Created named location '$displayName' ($($location.id))"
    }

    Write-TestProgress -Activity 'Seeding named locations' -Completed -ShowProgress:$ShowProgress

    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
