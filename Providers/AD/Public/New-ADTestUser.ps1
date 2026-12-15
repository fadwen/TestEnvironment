function New-ADTestUser {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates Active Directory test user accounts from CSV data
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'Colour-coded console progress is intentional; results are returned as objects.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseUsingScopeModifierInNewRunspaces', '',
        Justification = 'Job blocks take param() and bind by -ArgumentList; Using: does not apply.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
        Justification = 'Passed into the job and read by the preference system, not by name.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '',
        Justification = 'AccountPassword arrives as a SecureString through -ArgumentList.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestUserResult')]
    param(
        [switch]$IncludePhotos,

        [Parameter()]
        [ValidateRange(1, 50)]
        [int]$BatchSize = 15,

        [Parameter()]
        [ValidateRange(1, 8)]
        [int]$ThrottleLimit = 4,

        # Password every generated user is created with.
        #
        # A parameter rather than a literal buried in the job script block below, so a
        # caller who wants something other than the documented default can say so without
        # editing the module. The default is deliberately a known, weak, shared value: these
        # are lab accounts and being able to sign in as one is usually the point. Anything
        # random would have to be recorded somewhere to be usable, and this module already
        # has a vault for the accounts where that matters - the service accounts.
        [Parameter()]
        [ValidateNotNull()]
        [System.Security.SecureString]$AccountPassword = (ConvertTo-TestSecureString -PlainText 'Password123!'),

        # One tier or both. Core is the eleven people every provider holds, written in other
        # writing systems; Bulk is the three hundred generated for volume. Both by default, and
        # the same words the other providers use, so -Tier Core means the same people everywhere.
        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [switch]$PassThru
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestUser - CorrelationId: $correlationId"

        # Get data paths
        $dataPath = Get-ADTestDataPath
        $usersCSV = Join-Path -Path $dataPath -ChildPath "ADUsers.csv"
        $imageFolder = Join-Path -Path $dataPath -ChildPath "UserImages"

        # Verify prerequisites
        if (-not (Test-Path -LiteralPath $usersCSV)) {
            throw "ADUsers.csv not found at: $usersCSV"
        }

        # Get domain information
        $domain = Get-ADTestDomain

        # Resolved once here: a job runs in a fresh runspace and cannot call back into the
        # module to ask for the marker.
        $seedMarker = Get-ADTestSeedMarker

        # Every call in a job goes to the controller the connection chose.
        $server = $null
        if ($script:ADConnection -and $script:ADConnection.PSObject.Properties['Server']) {
            $server = $script:ADConnection.Server
        }

        # Counters
        $script:UsersCreated = 0
        $script:UsersSkipped = 0
        $script:PhotosAdded = 0
        $script:ManagersSet = 0
        $script:Errors = [System.Collections.Generic.List[string]]::new()
        # Untyped, so a suite can stand a recorded object in for a job.
        $script:ProcessingJobs = [System.Collections.Generic.List[object]]::new()

        Write-Verbose "Batch processing configuration: BatchSize=$BatchSize, ThrottleLimit=$ThrottleLimit"
    }

    process {
        # Written after the try, so that an error from a command further down the caller's pipeline
        # is not caught there and reported as this step's.
        $results = $null
        try {
            Write-TestMessage -Message "Creating Active Directory Test Users" -Type Header
            Write-TestMessage -Message "Loading user data from CSV..." -Type Info

            # The rows to create and the manager assignments among them, chosen in one place so
            # the tier and the managers-first order are decided, and tested, without a job.
            $selection = Select-ADTestSeedUser -Path $usersCSV -Tier $Tier
            $sortedUsers = @($selection.Users)
            Write-Verbose ("Loaded $($sortedUsers.Count) users from " +
                "CSV$(if ($Tier) { ' in tier ' + ($Tier -join ', ') })")

            $totalUsers = $sortedUsers.Count
            Write-TestMessage -Message "Processing $totalUsers users in batches of $BatchSize..." -Type Info

            # Group users into batches
            $userBatches = @(Split-ADTestBatch -InputObject $sortedUsers -Size $BatchSize)

            Write-Verbose "Created $($userBatches.Count) batches for processing"

            # Process batches with throttling
            $batchNumber = 0
            $completedBatches = 0

            foreach ($batch in $userBatches) {
                $batchNumber++

                # Wait for available slot if at throttle limit
                while ($script:ProcessingJobs.Count -ge $ThrottleLimit) {
                    Start-Sleep -Milliseconds 500

                    # One reading of the list, and the same jobs are received, removed and
                    # untracked. Taking a second reading to decide what to keep loses every
                    # job that finished between the two readings: it is no longer
                    # "not Completed", so it was dropped from tracking without ever being
                    # received, and its tally disappeared while its users sat in the
                    # directory. That is what reported 176 of 311 users created, with none
                    # skipped and no error raised.
                    #
                    # Failed and Stopped are drained for the same reason. They were never
                    # Completed, so the old code neither received nor removed them, and the
                    # final "while Count -gt 0" loop could not end.
                    $finished = @($script:ProcessingJobs |
                            Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                    if ($finished) {
                        foreach ($job in $finished) {
                            $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                            $null = $script:ProcessingJobs.Remove($job)
                            Remove-Job -Job $job -Force

                            $batchErrorArgs = @{
                                Kind = 'User'
                                JobName = $job.Name
                                State = $job.State
                                Result = $result
                            }
                            $script:Errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                            if ($job.State -ne 'Completed') {
                                continue
                            }

                            # Aggregate results
                            $script:UsersCreated += $result.Created
                            $script:UsersSkipped += $result.Skipped
                            $script:PhotosAdded += $result.PhotosAdded

                            $completedBatches++
                        }

                        # Update progress
                        # Reserve the last 20% for manager relationships
                        $percentComplete = ($completedBatches / $userBatches.Count) * 80
                        Write-Progress -Activity "Creating User Batches" -Status ("Completed $completedBatches " +
                            "of $($userBatches.Count) batches") -PercentComplete $percentComplete
                    }
                }

                # Start new batch job
                $jobName = "UserBatch_$batchNumber"
                Write-Verbose "Starting batch $batchNumber with $($batch.Count) users"

                $jobArgs = @{
                    Name = $jobName
                    ScriptBlock = {
                        # $RootName is passed in because a job runs in a fresh runspace: module
                        # scope does not travel, so $script:ADTestRootName is empty inside here and
                        # every OU path built from it would be 'OU=Users,OU=,DC=...'.
                        param($BatchRecord, $Domain, $IncludePhotos, $imageFolder,
                            $WhatIfPreference, $VerbosePreference, $AccountPassword, $RootName, $SeedTag, $Server)

                        # Import required modules in job
                        Import-Module ActiveDirectory -Verbose:$false

                        # The session's pin does not reach a job, and discovery can hand back a controller
                        # that is registered and switched off.
                        if ($Server) { $PSDefaultParameterValues['*-AD*:Server'] = $Server }

                        $batchResults = @{
                            Created = 0
                            Skipped = 0
                            PhotosAdded = 0
                            Errors = [System.Collections.Generic.List[string]]::new()
                        }

                        foreach ($user in $BatchRecord) {
                            try {
                                # Debug: Check if required objects are available
                                if (-not $Domain) {
                                    throw "Domain parameter is null"
                                }
                                if (-not $Domain.DomainDN) {
                                    throw "Domain.DomainDN is null"
                                }
                                if (-not $user) {
                                    throw "User object is null"
                                }

                                # Skip if user already exists. Stop fails only a lookup that could not
                                # be made, which the retry can then see; no match is no error.
                                #
                                # A retry does not finish a user that exists, as the device step
                                # finishes a computer. This check is domain-wide by sAMAccountName,
                                # so the account it finds may be a real person's, and the only thing
                                # left to write after New-ADUser is the photo.
                                $existingUser = Get-ADUser -Filter ("SamAccountName -eq " +
                                    "'$($user.SamAccountName)'") -ErrorAction Stop
                                if ($existingUser) {
                                    Write-Verbose "User $($user.SamAccountName) already exists, skipping"
                                    $batchResults.Skipped++
                                    continue
                                }

                                # Determine OU path
                                $ouPath = "OU=$($user.Department),OU=Users,OU=$RootName,$($Domain.DomainDN)"

                                # Verify OU exists
                                try {
                                    Get-ADOrganizationalUnit -Identity $ouPath -ErrorAction Stop | Out-Null
                                } catch {
                                    # Only an OU that is not there. A lost connection would otherwise
                                    # put the user outside the seed's own tree.
                                    if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw }
                                    Write-Verbose "OU not found: $ouPath. Using default Users container."
                                    $ouPath = "CN=Users,$($Domain.DomainDN)"
                                }

                                # Generate domain-dependent fields dynamically
                                $dynamicEmail = if ([string]::IsNullOrWhiteSpace($user.mail)) {
                                    "$($user.SamAccountName)@$($Domain.DNSName)"
                                } else {
                                    "$($user.mail)@$($Domain.DNSName)"
                                }

                                $dynamicUPN = if ([string]::IsNullOrWhiteSpace($user.UserPrincipalName)) {
                                    $dynamicEmail
                                } else {
                                    "$($user.UserPrincipalName)@$($Domain.DNSName)"
                                }

                                # Prepare user parameters
                                $userParams = @{
                                    Name = $user.Name
                                    SamAccountName = $user.SamAccountName
                                    UserPrincipalName = $dynamicUPN
                                    GivenName = $user.GivenName
                                    Surname = $user.Surname
                                    DisplayName = $user.Name
                                    EmailAddress = $dynamicEmail
                                    Title = $user.Title
                                    Department = $user.Department
                                    OfficePhone = $user.OfficePhone
                                    MobilePhone = $user.MobilePhone
                                    Office = $user.Office
                                    StreetAddress = $user.StreetAddress
                                    City = $user.City
                                    State = $user.State
                                    PostalCode = $user.PostalCode
                                    Description = $user.Description
                                    EmployeeID = $user.EmployeeID
                                    # adminDescription carries the seed tag. The seeded people are the
                                    # one thing this module does not prefix, so this attribute is what
                                    # proves the account is ours once it is out of its container.
                                    OtherAttributes = @{
                                        EmployeeType = $user.EmployeeType
                                        adminDescription = $SeedTag
                                    }
                                    Path = $ouPath
                                    Enabled = if ([string]::IsNullOrWhiteSpace($user.Enabled)) {
                                        $true
                                    } else {
                                        [bool]::Parse($user.Enabled)
                                    }
                                    PasswordNeverExpires = $true
                                    CannotChangePassword = $false
                                    # Built by the caller and passed in. A SecureString survives
                                    # Start-Job -ArgumentList intact - verified, not assumed -
                                    # so the value never has to exist as plain text in here.
                                    AccountPassword = $AccountPassword
                                }

                                # Create user
                                if (-not $WhatIfPreference) {
                                    Write-Verbose "Creating user: $($user.Name) in $ouPath"
                                    New-ADUser @userParams
                                    $batchResults.Created++

                                    # Add photo if requested and available
                                    if ($IncludePhotos) {
                                        $photoPath = Join-Path -Path $imageFolder -ChildPath "$($user.Name).jpg"
                                        if (Test-Path -LiteralPath $photoPath) {
                                            try {
                                                $photo = [System.IO.File]::ReadAllBytes($photoPath)
                                                Set-ADUser -Identity $user.SamAccountName -Replace @{
                                                    thumbnailPhoto = $photo
                                                }
                                                Write-Verbose "Added photo for $($user.Name)"
                                                $batchResults.PhotosAdded++
                                            } catch {
                                                $batchResults.Errors.Add("Photo error for $($user.Name): " +
                                                    "$($_.Exception.Message)")
                                            }
                                        }
                                    }
                                } else {
                                    Write-Verbose "Would create user: $($user.Name) in $ouPath"
                                    $batchResults.Created++
                                }
                            } catch {
                                $batchResults.Errors.Add("User creation error for $($user.Name): " +
                                    "$($_.Exception.Message)")
                            }
                        }

                        return $batchResults
                    }
                    ArgumentList = @($batch, $domain, $IncludePhotos, $imageFolder,
                        $WhatIfPreference, $VerbosePreference, $AccountPassword,
                        $script:ADTestRootName, $seedMarker.Tag, $server)
                }
                $job = Start-Job @jobArgs

                $script:ProcessingJobs.Add($job)
            }

            # Wait for all remaining jobs to complete
            Write-Verbose "Waiting for all batch jobs to complete..."
            while ($script:ProcessingJobs.Count -gt 0) {
                Start-Sleep -Milliseconds 500

                # Same single reading as the throttle loop above, for the same reason.
                $finished = @($script:ProcessingJobs |
                        Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                if ($finished) {
                    foreach ($job in $finished) {
                        $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                        $null = $script:ProcessingJobs.Remove($job)
                        Remove-Job -Job $job -Force

                        $batchErrorArgs = @{
                            Kind = 'User'
                            JobName = $job.Name
                            State = $job.State
                            Result = $result
                        }
                        $script:Errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                        if ($job.State -ne 'Completed') {
                            continue
                        }

                        # Aggregate results
                        $script:UsersCreated += $result.Created
                        $script:UsersSkipped += $result.Skipped
                        $script:PhotosAdded += $result.PhotosAdded

                        $completedBatches++
                    }

                    # Update progress
                    $percentComplete = ($completedBatches / $userBatches.Count) * 80
                    Write-Progress -Activity "Creating User Batches" -Status ("Completed $completedBatches of " +
                        "$($userBatches.Count) batches") -PercentComplete $percentComplete
                }
            }

            # One more attempt for the users whose creation lost its connection, before the pass that
            # looks them up as managers.
            if ($userBatches.Count -gt 0) {
                $retryArgs = @{
                    Message = $script:Errors.ToArray()
                    Kind = 'User'
                    Row = $sortedUsers
                    NameProperty = 'Name'
                    ScriptBlock = $jobArgs.ScriptBlock
                    ArgumentList = @($domain, $IncludePhotos, $imageFolder,
                        $WhatIfPreference, $VerbosePreference, $AccountPassword,
                        $script:ADTestRootName, $seedMarker.Tag, $server)
                }
                $retry = Invoke-ADTestTransientRetry @retryArgs
                $script:Errors = [System.Collections.Generic.List[string]]::new([string[]]$retry.Errors)
                if ($null -ne $retry.Result) {
                    $script:UsersCreated += $retry.Result.Created
                    $script:UsersSkipped += $retry.Result.Skipped
                    $script:PhotosAdded += $retry.Result.PhotosAdded
                }
            }

            # Second pass: Set manager relationships using batch processing
            if (-not $WhatIfPreference) {
                Write-TestMessage -Message "Setting manager relationships..." -Type Info
                Write-Progress -Activity "Creating Users" -Status ("Setting manager " +
                    "relationships") -PercentComplete 85

                # Filter users that need manager assignments
                $usersWithManagers = @($selection.ManagerAssignments)

                if ($usersWithManagers.Count -gt 0) {
                    Write-Verbose "Processing manager assignments for $($usersWithManagers.Count) users"

                    # Group manager assignments into batches
                    $managerBatchSize = [Math]::Min($BatchSize, 20)  # Smaller batches for manager operations

                    $managerBatches = @(Split-ADTestBatch -InputObject $usersWithManagers -Size $managerBatchSize)

                    Write-Verbose ("Created $($managerBatches.Count) manager assignment batches of size " +
                        "$managerBatchSize")

                    # Process manager batches with throttling
                    $script:ManagerJobs = [System.Collections.Generic.List[object]]::new()
                    $managerBatchNumber = 0
                    $completedManagerBatches = 0

                    foreach ($batch in $managerBatches) {
                        $managerBatchNumber++

                        # Wait for available slot if at throttle limit
                        while ($script:ManagerJobs.Count -ge $ThrottleLimit) {
                            Start-Sleep -Milliseconds 300

                            # The same single reading as the user batches above. This loop took two
                            # readings after the user loop was fixed, and lost the tally of every
                            # manager batch that finished between them: two runs over the same 311
                            # rows, 310 of which name a manager, reported 220 and 160 managers set.
                            $finished = @($script:ManagerJobs |
                                    Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                            if ($finished) {
                                foreach ($job in $finished) {
                                    $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                                    $null = $script:ManagerJobs.Remove($job)
                                    Remove-Job -Job $job -Force

                                    $batchErrorArgs = @{
                                        Kind = 'Manager'
                                        JobName = $job.Name
                                        State = $job.State
                                        Result = $result
                                    }
                                    $script:Errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                                    if ($job.State -ne 'Completed') {
                                        continue
                                    }

                                    # Aggregate results
                                    $script:ManagersSet += $result.ManagersSet

                                    $completedManagerBatches++
                                }

                                # Update progress
                                $percentComplete = 85 + (($completedManagerBatches / $managerBatches.Count) * 10)
                                Write-Progress -Activity "Creating Users" -Status ("Manager assignments: " +
                                    "$completedManagerBatches of $($managerBatches.Count) " +
                                    "batches") -PercentComplete $percentComplete
                            }
                        }

                        # Start new manager batch job
                        $jobName = "ManagerBatch_$managerBatchNumber"
                        Write-Verbose "Starting manager batch $managerBatchNumber with $($batch.Count) assignments"

                        $managerJobArgs = @{
                            Name = $jobName
                            ScriptBlock = {
                                # $SeedRoot scopes the manager lookup to the seed's own OU. A lookup by
                                # display name across the whole domain would give a seeded person a real
                                # account of the same name as their manager.
                                param($BatchRecord, $VerbosePreference, $SeedRoot, $Server)

                                # Import required modules in job
                                Import-Module ActiveDirectory -Verbose:$false

                                # The session's pin does not reach a job, and discovery can hand back a controller
                                # that is registered and switched off.
                                if ($Server) { $PSDefaultParameterValues['*-AD*:Server'] = $Server }

                                $batchResults = @{
                                    ManagersSet = 0
                                    Errors = [System.Collections.Generic.List[string]]::new()
                                }

                                foreach ($user in $BatchRecord) {
                                    try {
                                        # Extract manager name from CN format
                                        $managerName = $user.Manager -replace "^CN=", ""
                                        # Escape single quotes in the name for AD filter
                                        $escapedManagerName = $managerName -replace "'", "''"
                                        $managerArgs = @{
                                            Filter = "Name -eq '$escapedManagerName'"
                                            SearchBase = $SeedRoot
                                            # Stop, so a lookup that lost its connection is
                                            # retried and not reported as a missing manager.
                                            ErrorAction = 'Stop'
                                        }
                                        $managerUser = Get-ADUser @managerArgs

                                        if ($managerUser) {
                                            $setADUserArgs1 = @{
                                                Identity = $user.SamAccountName
                                                Manager = $managerUser.DistinguishedName
                                            }
                                            Set-ADUser @setADUserArgs1
                                            Write-Verbose "Set manager for $($user.Name): $managerName"
                                            $batchResults.ManagersSet++
                                        } else {
                                            $batchResults.Errors.Add(("Manager not found for $($user.Name): " +
                                                    "$managerName"))
                                        }
                                    } catch {
                                        $batchResults.Errors.Add("Manager assignment error for $($user.Name): " +
                                            "$($_.Exception.Message)")
                                    }
                                }

                                return $batchResults
                            }
                            ArgumentList = @($batch, $VerbosePreference,
                                "OU=$($script:ADTestRootName),$($domain.DomainDN)", $server)
                        }
                        $job = Start-Job @managerJobArgs

                        $script:ManagerJobs.Add($job)
                    }

                    # Wait for all manager assignment jobs to complete
                    Write-Verbose "Waiting for all manager assignment jobs to complete..."
                    while ($script:ManagerJobs.Count -gt 0) {
                        Start-Sleep -Milliseconds 300

                        # Same single reading as the throttle loop above, for the same reason.
                        $finished = @($script:ManagerJobs |
                                Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                        if ($finished) {
                            foreach ($job in $finished) {
                                $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                                $null = $script:ManagerJobs.Remove($job)
                                Remove-Job -Job $job -Force

                                $batchErrorArgs = @{
                                    Kind = 'Manager'
                                    JobName = $job.Name
                                    State = $job.State
                                    Result = $result
                                }
                                $script:Errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                                if ($job.State -ne 'Completed') {
                                    continue
                                }

                                # Aggregate results
                                $script:ManagersSet += $result.ManagersSet

                                $completedManagerBatches++
                            }

                            # Update progress
                            $percentComplete = 85 + (($completedManagerBatches / $managerBatches.Count) * 10)
                            Write-Progress -Activity "Creating Users" -Status ("Manager assignments: " +
                                "$completedManagerBatches of $($managerBatches.Count) " +
                                "batches") -PercentComplete $percentComplete
                        }
                    }

                    $retryArgs = @{
                        Message = $script:Errors.ToArray()
                        Kind = 'Manager'
                        Row = $usersWithManagers
                        NameProperty = 'Name'
                        ScriptBlock = $managerJobArgs.ScriptBlock
                        ArgumentList = @($VerbosePreference,
                            "OU=$($script:ADTestRootName),$($domain.DomainDN)", $server)
                    }
                    $retry = Invoke-ADTestTransientRetry @retryArgs
                    $script:Errors = [System.Collections.Generic.List[string]]::new([string[]]$retry.Errors)
                    if ($null -ne $retry.Result) {
                        $script:ManagersSet += $retry.Result.ManagersSet
                    }

                    Write-Verbose "Manager assignment processing completed"
                } else {
                    Write-Verbose "No users require manager assignments"
                }
            }

            Write-Progress -Activity "Creating Users" -Status "Complete" -PercentComplete 100 -Completed

            # Create summary
            $results = @{
                PSTypeName = 'ADTestUserResult'
                CorrelationId = $correlationId
                TotalUsers = $totalUsers
                CreatedUsers = $script:UsersCreated
                SkippedUsers = $script:UsersSkipped
                BatchesProcessed = $userBatches.Count
                BatchSize = $BatchSize
                ThrottleLimit = $ThrottleLimit
                PhotosAdded = if ($IncludePhotos) { $script:PhotosAdded } else { 0 }
                ManagersSet = $script:ManagersSet
                Errors = $script:Errors.ToArray()
            }

            # Display summary
            Write-TestMessage -Message "User Creation Summary (Batch Mode)" -Type Success
            Write-Host "  User Creation Batches: $($results.BatchesProcessed)" -ForegroundColor Cyan
            Write-Host "  Batch Size: $($results.BatchSize)" -ForegroundColor Cyan
            Write-Host "  Users Created: $($results.CreatedUsers)" -ForegroundColor Green
            Write-Host "  Users Skipped: $($results.SkippedUsers)" -ForegroundColor Yellow
            if ($IncludePhotos) {
                Write-Host "  Photos Added: $($results.PhotosAdded)" -ForegroundColor Green
            }
            Write-Host "  Managers Set: $($results.ManagersSet)" -ForegroundColor Green

            if ($results.Errors.Count -gt 0) {
                Write-Host "  Errors: $($results.Errors.Count)" -ForegroundColor Red
                $results.Errors | ForEach-Object { Write-Host "    - $_" -ForegroundColor Red }
            }

        } catch {
            # Cleanup any remaining jobs on error
            if ($script:ProcessingJobs.Count -gt 0) {
                Write-Verbose ("Cleaning up $($script:ProcessingJobs.Count) user creation background jobs due " +
                    "to error")
                foreach ($job in $script:ProcessingJobs) {
                    Stop-Job -Job $job -ErrorAction SilentlyContinue
                    Remove-Job -Job $job -ErrorAction SilentlyContinue
                }
                $script:ProcessingJobs.Clear()
            }

            # Cleanup manager assignment jobs if they exist.
            #
            # Guarded on the variable itself. This used to read
            #   if (Get-Variable -Name 'script:ManagerJobs' -ErrorAction SilentlyContinue
            #       -and $script:ManagerJobs.Count -gt 0)
            # where -and binds as a PARAMETER to Get-Variable rather than as an operator.
            # Get-Variable has no -and, so this line threw "A parameter cannot be found that
            # matches parameter name 'and'" every time the handler ran - replacing the real
            # failure with a confusing one and leaking the jobs it exists to stop. The
            # scope-qualified name would not have resolved through -Name either.
            if ($script:ManagerJobs -and $script:ManagerJobs.Count -gt 0) {
                Write-Verbose ("Cleaning up $($script:ManagerJobs.Count) manager assignment background jobs due " +
                    "to error")
                foreach ($job in $script:ManagerJobs) {
                    Stop-Job -Job $job -ErrorAction SilentlyContinue
                    Remove-Job -Job $job -ErrorAction SilentlyContinue
                }
                $script:ManagerJobs.Clear()
            }

            Write-Error "Failed to create users: $($_.Exception.Message)" -ErrorAction Stop
        }

        if ($PassThru) {
            [PSCustomObject](Complete-TestResult -Result $results)
        }
    }

    end {
        Write-Verbose "Completed New-ADTestUser - CorrelationId: $correlationId"
    }
}
