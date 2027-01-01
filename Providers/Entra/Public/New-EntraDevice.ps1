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
    $listArgs = @{ Type = 'Devices'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
    try {
        foreach ($device in @(Get-EntraSeededObject @listArgs)) {
            $existingByName[$device.displayName] = $device
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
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
        $shown = Format-TestEnvironmentSample -Item $absent -Limit 3
        Write-Warning ("Skipping $($absent.Count) seeded device(s) that do not exist: $shown. Graph creates " +
            "a device only for Microsoft's own applications, and refuses this module whether it connects as " +
            'the service app or as a signed-in administrator.')
    }

    # Written once the result is out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with objects in the tenant and no result that names them.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # The owner that Graph answered for, by the key of the device.
    $ownerByKey = @{}

    # --- Registered owners -------------------------------------------------------------
    if (-not $SkipOwners -and $idByKey.Count -gt 0) {
        $userIdByKey = @{}
        $usersAreKnown = $true
        try {
            $userArgs = @{ Type = 'Users'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
            foreach ($user in @(Get-EntraSeededObject @userArgs)) {
                if ($user.userPrincipalName -match "^$([regex]::Escape($marker.Prefix))(?<key>.+?)@") {
                    $userIdByKey[$Matches['key']] = $user.id
                }
            }
        } catch {
            # The devices still go into their unit.
            $usersAreKnown = $false
            $errorArgs = @{
                Message = ('The seeded users could not be listed, so no device was given an owner: ' +
                    (Get-TestErrorMessage -ErrorRecord $_))
                ErrorId = 'EntraDeviceUserLookupFailed'
                Category = [System.Management.Automation.ErrorCategory]::ReadError
                TargetObject = 'Users'
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
        }

        $ownerRequests = [System.Collections.Generic.List[object]]::new()
        $missingOwners = [System.Collections.Generic.List[string]]::new()

        foreach ($key in $idByKey.Keys) {
            $owner = $definitionByKey[$key].RegisteredOwner
            if (-not $owner -or -not $usersAreKnown) { continue }
            if (-not $userIdByKey.ContainsKey($owner)) { $missingOwners.Add("$owner of $key"); continue }

            $ownerRequests.Add([PSCustomObject]@{
                    Reference = $key
                    Method = 'POST'
                    Url = "/devices/$($idByKey[$key])/registeredOwners/`$ref"
                    Body = @{ '@odata.id' = "$($connection.GraphBaseUri)/v1.0/directoryObjects/$($userIdByKey[$owner])" }
                })
        }

        if ($missingOwners.Count -gt 0) {
            $missingArgs = @{
                ErrorList = $passOn
                Message = ("$($missingOwners.Count) device(s) named an owner that does not exist and were left " +
                    "unowned: $(Format-TestEnvironmentSample -Item $missingOwners -Limit 3).")
                ErrorId = 'EntraDeviceOwnerNotFound'
                TargetObject = $missingOwners.ToArray()
            }
            Add-EntraMissingReference @missingArgs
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
            foreach ($answer in $ownerResults) {
                if ($answer.Success -or $answer.Error -match $duplicate) {
                    $ownerByKey[$answer.Reference] = $definitionByKey[$answer.Reference].RegisteredOwner
                }
            }
            if ($failed.Count -gt 0) {
                $errorArgs = @{
                    Message = "$($failed.Count) device owner(s) could not be set. First error: $($failed[0].Error)"
                    ErrorId = 'EntraDeviceOwnerNotSet'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = @($failed.Reference)
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
            Write-Verbose "Set $(@($ownerResults | Where-Object -Property Success).Count) device owner(s)"
        }
    }

    # --- Containment -------------------------------------------------------------------
    if ($idByKey.Count -gt 0) {
        try {
            $containmentArgs = @{
                Type = 'Devices'
                ObjectId = @($idByKey.Values)
                What = 'devices'
                Connection = $connection
                ShowProgress = $ShowProgress
            }
            Add-EntraSeedContainment @containmentArgs
        } catch {
            $passOn.Add($_)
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
                RegisteredOwner = $ownerByKey[$key]
                Tier = $definition.Tier
                Purpose = $definition.Purpose
            }
        }
    }
    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
