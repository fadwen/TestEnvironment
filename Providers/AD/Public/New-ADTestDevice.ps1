function New-ADTestDevice {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates Active Directory test device objects from CSV data
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseUsingScopeModifierInNewRunspaces', '',
        Justification = 'Job blocks take param() and bind by -ArgumentList; Using: does not apply.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = 'Passed into the job and read by the preference system, not by name.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestDeviceResult')]
    param(
        [switch]$PassThru,

        [Parameter()]
        [ValidateRange(1, 100)]
        [int]$BatchSize = 17,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$ThrottleLimit = 6
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestDevice - CorrelationId: $correlationId"

        # Get data paths
        $dataPath = Get-ADTestDataPath
        $devicesCSV = Join-Path -Path $dataPath -ChildPath "ADDevices.csv"

        # Verify prerequisites
        if (-not (Test-Path -LiteralPath $devicesCSV)) {
            throw "ADDevices.csv not found at: $devicesCSV"
        }

        # Get domain information
        $domain = Get-ADTestDomain

        # Resolved once here, before any job starts, because a job runs in a fresh runspace and
        # cannot call back into the module to ask for it.
        $seedMarker = Get-ADTestSeedMarker

        # Every call in a job goes to the controller the connection chose.
        $server = $null
        if ($script:ADConnection -and $script:ADConnection.PSObject.Properties['Server']) {
            $server = $script:ADConnection.Server
        }

        # Counters
        $devicesCreated = 0
        $devicesSkipped = 0
        # The devices whose unit does not exist, by name. They are not created.
        $unitMissing = [ordered]@{}
        $ownersNotFound = [System.Collections.Generic.List[string]]::new()
        $errors = [System.Collections.Generic.List[string]]::new()
        # Untyped, so a suite can stand a recorded object in for a job.
        $processingJobs = [System.Collections.Generic.List[object]]::new()

        Write-Verbose "Batch processing configuration: BatchSize=$BatchSize, ThrottleLimit=$ThrottleLimit"
    }

    process {
        # Written after the try, so that an error from a command further down the caller's pipeline
        # is not caught there and reported as this step's.
        $results = $null
        try {
            Write-TestMessage -Message "Creating Active Directory Test Devices" -Type Header
            Write-TestMessage -Message "Loading device data from CSV..." -Type Info

            # Import device data
            $devices = @(Import-Csv -LiteralPath $devicesCSV)
            Write-Verbose "Loaded $($devices.Count) devices from CSV"

            $totalDevices = $devices.Count
            Write-TestMessage -Message "Processing $totalDevices devices in batches of $BatchSize..." -Type Info

            # A device that exists is skipped below, also when its owner was deleted and made again.
            $ownerRows = @(foreach ($device in $devices) {
                    [PSCustomObject]@{
                        Label = $device.DeviceName
                        Name = '{0}{1}' -f $seedMarker.Prefix, $device.DeviceName
                        Owner = $device.AssignedUser
                    }
                })
            $ownerUpdate = Update-ADTestOwner -Row $ownerRows -ObjectClass computer -Container Devices
            foreach ($failure in $ownerUpdate.Failures) { $errors.Add($failure.Exception.Message) }
            $ownersUpdated = @($ownerUpdate.Updated).Count

            # Group devices into batches
            $deviceBatches = @(Split-ADTestBatch -InputObject $devices -Size $BatchSize)

            Write-Verbose "Created $($deviceBatches.Count) batches for processing"

            # Process batches with throttling
            $batchNumber = 0
            $completedBatches = 0

            foreach ($batch in $deviceBatches) {
                $batchNumber++

                # Wait for available slot if at throttle limit
                while ($processingJobs.Count -ge $ThrottleLimit) {
                    Start-Sleep -Milliseconds 500

                    # One reading of the list, and the same jobs are received, removed and
                    # untracked. Taking a second reading to decide what to keep loses every
                    # job that finished between the two readings: it is no longer
                    # "not Completed", so it was dropped from tracking without ever being
                    # received, and its tally disappeared while its computers sat in the
                    # directory. That is what reported 569 of 688 devices created, with none
                    # skipped and no error raised.
                    #
                    # Failed and Stopped are drained for the same reason. They were never
                    # Completed, so the old code neither received nor removed them, and the
                    # final "while Count -gt 0" loop could not end.
                    $finished = @($processingJobs |
                            Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                    if ($finished) {
                        foreach ($job in $finished) {
                            $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                            $null = $processingJobs.Remove($job)
                            Remove-Job -Job $job -Force

                            $batchErrorArgs = @{
                                Kind = 'Device'
                                JobName = $job.Name
                                State = $job.State
                                Result = $result
                            }
                            $errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                            if ($job.State -ne 'Completed') {
                                continue
                            }

                            # Aggregate results
                            $devicesCreated += $result.Created
                            $devicesSkipped += $result.Skipped
                            $owners = [string[]]@($result.OwnersNotFound | Where-Object { $_ })
                            $ownersNotFound.AddRange($owners)
                            foreach ($row in $result.UnitMissing) { $unitMissing[$row.DeviceName] = $row }

                            $completedBatches++
                        }

                        # Update progress
                        $percentComplete = ($completedBatches / $deviceBatches.Count) * 100
                        Write-Progress -Activity "Creating Device Batches" -Status ("Completed " +
                            "$completedBatches of $($deviceBatches.Count) " +
                            "batches") -PercentComplete $percentComplete
                    }
                }

                # Start new batch job
                $jobName = "DeviceBatch_$batchNumber"
                Write-Verbose "Starting batch $batchNumber with $($batch.Count) devices"

                $jobArgs = @{
                    Name = $jobName
                    ScriptBlock = {
                        param($DeviceBatch, $Domain, $WhatIfPreference, $VerbosePreference, $RootName, $SeedPrefix,
                            $SeedTag, $Server, $FinishExisting)

                        # Import required modules in job
                        Import-Module ActiveDirectory -Verbose:$false

                        # The session's pin does not reach a job, and discovery can hand back a controller
                        # that is registered and switched off.
                        if ($Server) { $PSDefaultParameterValues['*-AD*:Server'] = $Server }

                        $batchResults = @{
                            Created = 0
                            Skipped = 0
                            OwnersSet = [System.Collections.Generic.List[string]]::new()
                            OwnersNotFound = [System.Collections.Generic.List[string]]::new()
                            UnitMissing = [System.Collections.Generic.List[object]]::new()
                            Errors = [System.Collections.Generic.List[string]]::new()
                        }

                        foreach ($device in $DeviceBatch) {
                            try {
                                # Matched on the PREFIXED name, because that is what gets created.
                                # Comparing the bare name found nothing on a re-run, so all 688
                                # devices were attempted again and the directory rejected every one
                                # with "the specified account already exists" - the sAMAccountName
                                # is unprefixed and does collide. The object counts still came out
                                # right, which is exactly why a count-based idempotency check
                                # missed it and a re-run had to be watched to find it.
                                #
                                # A filter that matches nothing answers nothing without an error, so
                                # -ErrorAction Stop fails only a lookup that could not be made, and
                                # the row's catch reports it where the retry can see it.
                                $existingDevice = Get-ADComputer -Filter ("Name -eq " +
                                    "'$SeedPrefix$($device.DeviceName)'") -ErrorAction Stop
                                # A retry finishes a device whose attributes or owner were lost after
                                # the object was made.
                                if ($existingDevice -and -not $FinishExisting) {
                                    Write-Verbose "Device $($device.DeviceName) already exists, skipping"
                                    $batchResults.Skipped++
                                    continue
                                }

                                # Determine OU path based on device type
                                $ouPath = switch ($device.DeviceType) {
                                    'Workstation' { "OU=Workstations,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Database Server' { "OU=Servers,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Domain Controller' {
                                        "OU=Servers,OU=Devices,OU=$RootName,$($Domain.DomainDN)"
                                    }
                                    'Exchange Server' { "OU=Servers,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'File Server' { "OU=Servers,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Server' { "OU=Servers,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Mobile Device' { "OU=Mobile,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Mobile' { "OU=Mobile,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Printer' { "OU=Printers,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Laptop' { "OU=Workstations,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    'Tablet' { "OU=Mobile,OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                    default { "OU=Devices,OU=$RootName,$($Domain.DomainDN)" }
                                }

                                # Verify OU exists
                                try {
                                    Get-ADOrganizationalUnit -Identity $ouPath -ErrorAction Stop | Out-Null
                                } catch {
                                    if ($_.CategoryInfo.Category -ne 'ObjectNotFound') {
                                        $batchResults.Errors.Add("OU check error for $($device.DeviceName): " +
                                            "$ouPath - $($_.Exception.Message)")
                                        continue
                                    }
                                    # The device goes nowhere else: no later step looks for one outside
                                    # the seed OU, and teardown would leave it behind. A preview of a
                                    # domain that has no seed yet has no unit either.
                                    if (-not $WhatIfPreference) {
                                        $batchResults.UnitMissing.Add(@{
                                                DeviceName = $device.DeviceName
                                                Unit = $ouPath
                                            })
                                        continue
                                    }
                                }

                                # Prepare device parameters
                                $deviceParams = @{
                                    # The prefix goes on the CN only. A computer's sAMAccountName is
                                    # capped at 20 characters including its trailing $, and
                                    # 'ZZ-TEST-' plus even the shortest device name overruns it -
                                    # verified against a live domain, which rejects it as "not a
                                    # properly formed account name". The same domain accepts a long
                                    # prefixed CN beside a short account name, and finds it by
                                    # Name -like 'ZZ-TEST-*'.
                                    Name = '{0}{1}' -f $SeedPrefix, $device.DeviceName
                                    SamAccountName = "$($device.DeviceName)$"
                                    Path = $ouPath
                                    Enabled = [bool]::Parse($device.Enabled)
                                    Description = $device.Description
                                    OtherAttributes = @{ adminDescription = $SeedTag }
                                }

                                # Create computer object
                                if (-not $WhatIfPreference) {
                                    if (-not $existingDevice) {
                                        Write-Verbose "Creating device: $($device.DeviceName) in $ouPath"
                                        New-ADComputer @deviceParams
                                        $batchResults.Created++
                                    }

                                    # Set additional attributes
                                    $additionalAttributes = @{}

                                    if (-not [string]::IsNullOrWhiteSpace($device.OperatingSystem)) {
                                        $additionalAttributes['OperatingSystem'] = $device.OperatingSystem
                                    }

                                    if (-not [string]::IsNullOrWhiteSpace($device.Office)) {
                                        $additionalAttributes['Location'] = $device.Office
                                    }

                                    # Store additional info in Description field if needed
                                    if (-not [string]::IsNullOrWhiteSpace($device.SerialNumber) -or
                                        -not [string]::IsNullOrWhiteSpace($device.AssetTag) -or
                                        -not [string]::IsNullOrWhiteSpace($device.Manufacturer) -or
                                        -not [string]::IsNullOrWhiteSpace($device.Model)) {

                                        $additionalInfo = @(
                                            if (-not [string]::IsNullOrWhiteSpace($device.SerialNumber)) {
                                                "SN:$($device.SerialNumber)"
                                            }
                                            if (-not [string]::IsNullOrWhiteSpace($device.AssetTag)) {
                                                "Asset:$($device.AssetTag)"
                                            }
                                            if (-not [string]::IsNullOrWhiteSpace($device.Manufacturer)) {
                                                "Make:$($device.Manufacturer)"
                                            }
                                            if (-not [string]::IsNullOrWhiteSpace($device.Model)) {
                                                "Model:$($device.Model)"
                                            }
                                        )

                                        # Append to existing description
                                        $enhancedDescription = ("$($device.Description) | " +
                                            "$($additionalInfo -join ' | ')")
                                        $additionalAttributes['Description'] = $enhancedDescription
                                    }

                                    if (-not [string]::IsNullOrWhiteSpace($device.Department)) {
                                        $additionalAttributes['Department'] = $device.Department
                                    }

                                    # Apply additional attributes if any
                                    if ($additionalAttributes.Count -gt 0) {
                                        Set-ADComputer -Identity $device.DeviceName -Replace $additionalAttributes
                                        Write-Verbose "Set additional attributes for $($device.DeviceName)"
                                    }

                                    # Set managed by user if specified
                                    if (-not [string]::IsNullOrWhiteSpace($device.AssignedUser)) {
                                        try {
                                            # Escape single quotes in the name for AD filter
                                            $escapedAssignedUser = $device.AssignedUser -replace "'", "''"
                                            # Scoped to the seed OU: a real account of the same
                                            # display name must never become a seeded device's owner.
                                            $assignedUserArgs = @{
                                                Filter = "Name -eq '$escapedAssignedUser'"
                                                SearchBase = "OU=$RootName,$($Domain.DomainDN)"
                                                # Stop, so a lookup that lost its connection is an
                                                # error and not an owner that is not seeded.
                                                ErrorAction = 'Stop'
                                            }
                                            $assignedUser = Get-ADUser @assignedUserArgs
                                            if ($assignedUser) {
                                                $setADComputerArgs1 = @{
                                                    Identity = $device.DeviceName
                                                    ManagedBy = $assignedUser.DistinguishedName
                                                }
                                                Set-ADComputer @setADComputerArgs1
                                                $batchResults.OwnersSet.Add($device.DeviceName)
                                                Write-Verbose ("Set managed by for $($device.DeviceName): " +
                                                    "$($device.AssignedUser)")
                                            } else {
                                                # Not an error: -Tier Core and -Skip Users leave
                                                # owners out on purpose, and a user that failed is
                                                # reported by the users step.
                                                $batchResults.OwnersNotFound.Add($device.DeviceName)
                                            }
                                        } catch {
                                            $ownerError = ("Managed by error for $($device.DeviceName): " +
                                                "$($_.Exception.Message)")
                                            $batchResults.Errors.Add($ownerError)
                                        }
                                    }
                                } else {
                                    Write-Verbose "Would create device: $($device.DeviceName) in $ouPath"
                                    $batchResults.Created++
                                }
                            } catch {
                                $batchResults.Errors.Add("Device creation error for $($device.DeviceName): " +
                                    "$($_.Exception.Message)")
                            }
                        }

                        return $batchResults
                    }
                    ArgumentList = @($batch, $domain, $WhatIfPreference, $VerbosePreference,
                        $script:ADTestRootName, $seedMarker.Prefix, $seedMarker.Tag, $server, $false)
                }
                $job = Start-Job @jobArgs

                $processingJobs.Add($job)
            }

            # Wait for all remaining jobs to complete
            Write-Verbose "Waiting for all batch jobs to complete..."
            while ($processingJobs.Count -gt 0) {
                Start-Sleep -Milliseconds 500

                # Same single reading as the throttle loop above, for the same reason.
                $finished = @($processingJobs |
                        Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                if ($finished) {
                    foreach ($job in $finished) {
                        $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                        $null = $processingJobs.Remove($job)
                        Remove-Job -Job $job -Force

                        $batchErrorArgs = @{
                            Kind = 'Device'
                            JobName = $job.Name
                            State = $job.State
                            Result = $result
                        }
                        $errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                        if ($job.State -ne 'Completed') {
                            continue
                        }

                        # Aggregate results
                        $devicesCreated += $result.Created
                        $devicesSkipped += $result.Skipped
                        $ownersNotFound.AddRange([string[]]@($result.OwnersNotFound | Where-Object { $_ }))
                        foreach ($row in $result.UnitMissing) { $unitMissing[$row.DeviceName] = $row }

                        $completedBatches++
                    }

                    # Update progress
                    $percentComplete = ($completedBatches / $deviceBatches.Count) * 100
                    Write-Progress -Activity "Creating Device Batches" -Status ("Completed $completedBatches of " +
                        "$($deviceBatches.Count) batches") -PercentComplete $percentComplete
                }
            }

            Write-Progress -Activity "Creating Device Batches" -Status "Complete" -PercentComplete 100 -Completed

            # One more attempt for the rows that lost their connection, without the load of the jobs.
            if ($deviceBatches.Count -gt 0) {
                $retryArgs = @{
                    Message = $errors.ToArray()
                    Kind = 'Device'
                    Row = $devices
                    NameProperty = 'DeviceName'
                    ScriptBlock = $jobArgs.ScriptBlock
                    ArgumentList = @($domain, $WhatIfPreference, $VerbosePreference,
                        $script:ADTestRootName, $seedMarker.Prefix, $seedMarker.Tag, $server, $true)
                }
                $retry = Invoke-ADTestTransientRetry @retryArgs
                $errors = [System.Collections.Generic.List[string]]::new([string[]]$retry.Errors)
                if ($null -ne $retry.Result) {
                    $devicesCreated += $retry.Result.Created
                    $owners = [string[]]@($retry.Result.OwnersNotFound | Where-Object { $_ })
                    $ownersNotFound.AddRange($owners)
                    foreach ($row in $retry.Result.UnitMissing) { $unitMissing[$row.DeviceName] = $row }
                    # The retry also finishes devices this run made, whose owner is not an update.
                    $failedLabels = @($ownerUpdate.Failures | ForEach-Object { $_.TargetObject })
                    $ownersUpdated += @($retry.Result.OwnersSet | Where-Object { $_ -in $failedLabels }).Count
                }
            }

            # After the retry, which takes the list of errors apart and builds it again.
            foreach ($row in $unitMissing.Values) {
                $message = ("OU not found: $($row.Unit). Skipping device creation for $($row.DeviceName). " +
                    'Please ensure OU structure is created first.')
                Add-TestStepFailure -ErrorList $errors -Message $message
            }

            # Create summary
            $results = @{
                PSTypeName = 'ADTestDeviceResult'
                CorrelationId = $correlationId
                TotalDevices = $totalDevices
                CreatedDevices = $devicesCreated
                SkippedDevices = $devicesSkipped
                BatchesProcessed = $deviceBatches.Count
                BatchSize = $BatchSize
                ThrottleLimit = $ThrottleLimit
                OwnersUpdated = $ownersUpdated
                OwnersNotFound = $ownersNotFound.ToArray()
                Errors = $errors.ToArray()
            }

            # Display summary
            Write-TestMessage -Message "Device Creation Summary (Batch Mode)" -Type Success
            Write-TestInformation "  Total Batches: $($results.BatchesProcessed)" -ForegroundColor Cyan
            Write-TestInformation "  Batch Size: $($results.BatchSize)" -ForegroundColor Cyan
            Write-TestInformation "  Devices Created: $($results.CreatedDevices)" -ForegroundColor Green
            Write-TestInformation "  Devices Skipped: $($results.SkippedDevices)" -ForegroundColor Yellow
            if ($results.OwnersUpdated -gt 0) {
                Write-TestInformation "  Owners Updated: $($results.OwnersUpdated)" -ForegroundColor Green
            }
            if ($results.OwnersNotFound.Count -gt 0) {
                Write-TestInformation ("  Devices whose owner is not seeded: " +
                    "$($results.OwnersNotFound.Count)") -ForegroundColor Yellow
            }

            if ($results.Errors.Count -gt 0) {
                Write-TestInformation "  Errors: $($results.Errors.Count)" -ForegroundColor Red
                $results.Errors | ForEach-Object { Write-TestInformation "    - $_" -ForegroundColor Red }
            }

        } catch {
            # Cleanup any remaining jobs on error
            if ($processingJobs.Count -gt 0) {
                Write-Verbose "Cleaning up $($processingJobs.Count) background jobs due to error"
                foreach ($job in $processingJobs) {
                    Stop-Job -Job $job -ErrorAction SilentlyContinue
                    Remove-Job -Job $job -ErrorAction SilentlyContinue
                }
                $processingJobs.Clear()
            }
            Write-Error "Failed to create devices: $($_.Exception.Message)" -ErrorAction Stop
        }

        if ($PassThru) {
            [PSCustomObject](Complete-TestResult -Result $results)
        }
    }

    end {
        # Cleanup any remaining background jobs
        if ($processingJobs.Count -gt 0) {
            Write-Verbose "Cleaning up $($processingJobs.Count) remaining background jobs"
            foreach ($job in $processingJobs) {
                Stop-Job -Job $job -ErrorAction SilentlyContinue
                Remove-Job -Job $job -ErrorAction SilentlyContinue
            }
            $processingJobs.Clear()
        }

        Write-Verbose "Completed New-ADTestDevice - CorrelationId: $correlationId"
    }
}
