function New-EntraDevice {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Restores the owners and unit of the seeded devices, which Graph cannot create
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraDevice')]
    param(
        [Parameter()]
        [string[]]$DeviceKey,

        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [switch]$SkipOwners,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraDevices')
    if ($Tier) { $definitions = @($definitions | Where-Object { $Tier -contains $_.Tier }) }
    if ($DeviceKey) {
        $definitions = @($definitions | Where-Object { $DeviceKey -contains $_.Key })
        $missing = @($DeviceKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for device key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    # Graph creates a device only for one of Microsoft's own applications. Asked by any other
    # caller, the app or a signed-in administrator alike, POST /devices is refused with
    # "Only first-party applications can write alternative security identifiers on devices",
    # and left without that property it is refused because the property is required. So
    # nothing here creates a device: a seeded device that already exists is reused, its
    # owner and its unit put back below, and the ones that do not exist are skipped with one
    # warning rather than one refusal each.
    $existingByName = @{}
    foreach ($device in (Get-EntraSeededObject -Type Devices -Connection $connection)) {
        $existingByName[$device.displayName] = $device
    }
    if ($existingByName.Count -gt 0) {
        Write-Verbose "$($existingByName.Count) seeded device(s) already exist and will be reused"
    }

    $definitionByKey = @{}
    $idByKey = @{}
    $absent = [System.Collections.Generic.List[string]]::new()

    foreach ($definition in $definitions) {
        $displayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName
        $definitionByKey[$definition.Key] = $definition

        if ($existingByName.ContainsKey($displayName)) {
            Write-Verbose "Device '$displayName' already exists; reusing it"
            $idByKey[$definition.Key] = $existingByName[$displayName].id
        } else {
            $absent.Add($displayName)
        }
    }

    if ($absent.Count -gt 0) {
        $shown = @($absent | Select-Object -First 3) -join "', '"
        $more = ''
        if ($absent.Count -gt 3) { $more = " and $($absent.Count - 3) more" }
        Write-Warning ("Skipping $($absent.Count) seeded device(s) that do not exist: '$shown'$more. Graph creates " +
            "a device only for Microsoft's own applications, and refuses this module whether it connects as " +
            'the service app or as a signed-in administrator.')
    }

    # --- Registered owners -------------------------------------------------------------
    if (-not $SkipOwners -and $idByKey.Count -gt 0) {
        $userIdByKey = @{}
        foreach ($user in (Get-EntraSeededObject -Type Users -Connection $connection)) {
            if ($user.userPrincipalName -match "^$([regex]::Escape($marker.Prefix))(?<key>.+?)@") {
                $userIdByKey[$Matches['key']] = $user.id
            }
        }

        $ownerRequests = [System.Collections.Generic.List[object]]::new()
        $missingOwners = 0

        foreach ($key in $idByKey.Keys) {
            $owner = $definitionByKey[$key].RegisteredOwner
            if (-not $owner) { continue }
            if (-not $userIdByKey.ContainsKey($owner)) { $missingOwners++; continue }

            $ownerRequests.Add([PSCustomObject]@{
                    Reference = $key
                    Method = 'POST'
                    Url = "/devices/$($idByKey[$key])/registeredOwners/`$ref"
                    Body = @{ '@odata.id' = "$($connection.GraphBaseUri)/v1.0/directoryObjects/$($userIdByKey[$owner])" }
                })
        }

        if ($missingOwners -gt 0) {
            Write-Warning "$missingOwners device(s) named an owner that does not exist and were left unowned."
        }

        # Asked once for the batch, because a device that was reused was not asked about when it
        # was found, and -WhatIf must still send nothing.
        $ownerTarget = "$($ownerRequests.Count) device(s)"
        if ($ownerRequests.Count -gt 0 -and
            $PSCmdlet.ShouldProcess($ownerTarget, "Set $($ownerRequests.Count) registered owner(s)")) {
            $batchArgs = @{
                Request = $ownerRequests.ToArray()
                Connection = $connection
                # The owner is a user the Users step may have created moments before, and its
                # directoryObjects reference can answer 404 until that user has replicated.
                RetryOnNotFound = $true
                Activity = 'Assigning device owners'
                ShowProgress = $ShowProgress
            }
            $ownerResults = @(Invoke-EntraBatch @batchArgs)

            $duplicate = 'already exist|added object references already exist|A conflicting object'
            $failed = @($ownerResults | Where-Object { -not $_.Success -and $_.Error -notmatch $duplicate })
            if ($failed.Count -gt 0) {
                Write-Error "$($failed.Count) device owner(s) could not be set. First error: $($failed[0].Error)"
            }
            Write-Verbose "Set $(@($ownerResults | Where-Object -Property Success).Count) device owner(s)"
        }
    }

    # --- Containment -------------------------------------------------------------------
    if ($idByKey.Count -gt 0) {
        $unit = @(Get-EntraSeededObject -Type AdministrativeUnits -Connection $connection) |
            Where-Object { $_.displayName -eq ('{0}Devices' -f $marker.Prefix) } | Select-Object -First 1

        if ($unit) {
            $memberArgs = @{
                UnitId = $unit.id
                UnitName = $unit.displayName
                ObjectId = @($idByKey.Values)
                Connection = $connection
                Activity = 'Placing devices in their administrative unit'
                ShowProgress = $ShowProgress
            }
            $placed = Add-EntraUnitMember @memberArgs
            Write-Verbose "Placed $placed device(s) in '$($unit.displayName)'"
        } else {
            Write-Warning ("No $($marker.Prefix)Devices administrative unit exists, so the seeded devices found are not " +
                "contained. Run New-EntraAdministrativeUnit first.")
        }
    }

    Write-TestProgress -Activity 'Seeding devices' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) {
        foreach ($key in $idByKey.Keys) {
            $definition = $definitionByKey[$key]
            [PSCustomObject]@{
                PSTypeName = 'EntraDevice'
                Key = $key
                Id = $idByKey[$key]
                DisplayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName
                OperatingSystem = $definition.OperatingSystem
                IsCompliant = [bool]::Parse($definition.IsCompliant)
                IsManaged = [bool]::Parse($definition.IsManaged)
                AccountEnabled = [bool]::Parse($definition.AccountEnabled)
                RegisteredOwner = $definition.RegisteredOwner
                Tier = $definition.Tier
                Purpose = $definition.Purpose
            }
        }
    }
}
