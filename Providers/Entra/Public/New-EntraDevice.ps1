function New-EntraDevice {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded device objects defined in Data\EntraDevices.csv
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

    # Graph creates a device and sets its owner only for a signed-in person, never for an
    # application, so those two requests go on the delegated connection and everything else on
    # the service app's. Without one, every create would be refused one by one.
    $writeConnection = Get-EntraDeviceWriteConnection -Connection $connection
    if ($null -eq $writeConnection) {
        $errorArgs = @{
            Message = ('Graph creates a device only for a signed-in person, not for an application. ' +
                'Connect with -DeviceSignIn to sign one in for the devices, or with -Interactive -FullAccess.')
            ErrorId = 'EntraDeviceNeedsSignIn'
            Category = 'PermissionDenied'
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }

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

    Write-Verbose "Creating $($definitions.Count) device(s)"

    # Looked for first, as groups are. Each create sends a new deviceId, and whether Graph
    # refuses a second device with the same alternativeSecurityIds key or makes it has not been
    # observed: a refusal would fail every re-run, and an acceptance would double the devices.
    # A device found by its seeded name is reused, so neither can happen, and its owner and its
    # unit are put back below if they were lost.
    $existingByName = @{}
    foreach ($device in (Get-EntraSeededObject -Type Devices -Connection $connection)) {
        $existingByName[$device.displayName] = $device
    }
    if ($existingByName.Count -gt 0) {
        Write-Verbose "$($existingByName.Count) seeded device(s) already exist and will be reused"
    }

    # --- Phase 1: create ---------------------------------------------------------------
    $createRequests = [System.Collections.Generic.List[object]]::new()
    $definitionByKey = @{}
    $idByKey = @{}

    foreach ($definition in $definitions) {
        $displayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName
        $definitionByKey[$definition.Key] = $definition

        if ($existingByName.ContainsKey($displayName)) {
            Write-Verbose "Device '$displayName' already exists; reusing it"
            $idByKey[$definition.Key] = $existingByName[$displayName].id
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($displayName, 'Create device')) { continue }

        # The alternative security identifier is required and its key must be base64. The
        # content is arbitrary for a device that will never authenticate, so it carries the
        # seed marker - not a proof of ownership, since Graph will not filter on it, but it
        # does let an operator inspecting the raw object see where it came from.
        $securityIdentity = [Convert]::ToBase64String(
            [System.Text.Encoding]::UTF8.GetBytes("$($marker.Tag):$($definition.Key)"))

        $createRequests.Add([PSCustomObject]@{
                Reference = $definition.Key
                Method = 'POST'
                Url = '/devices'
                Body = @{
                    displayName = $displayName
                    deviceId = [guid]::NewGuid().ToString()
                    operatingSystem = $definition.OperatingSystem
                    operatingSystemVersion = $definition.OperatingSystemVersion
                    accountEnabled = [bool]::Parse($definition.AccountEnabled)
                    isCompliant = [bool]::Parse($definition.IsCompliant)
                    isManaged = [bool]::Parse($definition.IsManaged)
                    alternativeSecurityIds = @(@{ type = 2; key = $securityIdentity })
                }
            })
    }

    if ($createRequests.Count -eq 0 -and $idByKey.Count -eq 0) {
        Write-TestProgress -Activity 'Seeding devices' -Completed -ShowProgress:$ShowProgress
        return
    }

    if ($createRequests.Count -gt 0) {
        $batchArgs = @{
            Request = $createRequests.ToArray()
            Connection = $writeConnection
            Activity = 'Seeding devices'
            ShowProgress = $ShowProgress
        }
        $createResults = @(Invoke-EntraBatch @batchArgs)

        $created = 0
        foreach ($result in $createResults) {
            if ($result.Success -and $result.Body.id) {
                $idByKey[$result.Reference] = $result.Body.id
                $created++
            } else {
                Write-Error "Could not create device '$($result.Reference)': $($result.Error)"
            }
        }
        Write-Verbose "Created $created of $($createRequests.Count) device(s)"
    }

    # --- Phase 2: registered owners ----------------------------------------------------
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
            # -RetryOnNotFound because a device is reliably not addressable for its owner
            # reference for a few seconds after the create returns.
            $batchArgs = @{
                Request = $ownerRequests.ToArray()
                Connection = $writeConnection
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
            Write-Verbose "Set $(@($ownerResults | Where-Object Success).Count) device owner(s)"
        }
    }

    # --- Phase 3: containment ----------------------------------------------------------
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
            Write-Warning ("No $($marker.Prefix)Devices administrative unit exists, so the created devices are not " +
                "contained. Run New-EntraAdministrativeUnit first.")
        }
    }

    Write-TestProgress -Activity 'Seeding devices' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) {
        return @(foreach ($key in $idByKey.Keys) {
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
            })
    }
}
