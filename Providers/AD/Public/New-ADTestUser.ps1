function New-ADTestUser {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates Active Directory test user accounts from CSV data
    #>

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

        # The one password every user of the run is created with. Without it the run generates
        # one, which Save-TestUserPassword keeps where the caller asked.
        [Parameter()]
        [ValidateNotNull()]
        [System.Security.SecureString]$AccountPassword,

        # One tier or both. Core is the eleven people every provider holds, written in other
        # writing systems; Bulk is the three hundred generated for volume. Both by default, and
        # the same words the other providers use, so -Tier Core means the same people everywhere.
        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [switch]$PassThru,

        [switch]$ExportPasswordFile,

        # The file the seed chose before its steps ran, so that the service account step adds to
        # the same one whether or not this step came to a result.
        [Parameter()]
        [string]$ExportFilePath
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

        # The password of the run: the caller's, or one generated once the names it must not
        # contain are known. $passwordInUse is true from the first job that is given a generated
        # one, because an account may hold it from then on, and turns false only when every user
        # was found there already or has no unit to be created in. The count of created users cannot
        # decide it: a creation whose answer was lost is counted as skipped by the retry, and one in
        # a job that failed is not counted at all. $keepPassword is true for as long as a failure
        # would lose the password: until it is in a file, or a warning has said that it is kept
        # nowhere.
        $userPassword = $AccountPassword
        $generatedPassword = $null
        $passwordInUse = $false
        $keepPassword = $false
        $passwordFile = $null

        # Counters
        $usersCreated = 0
        $usersSkipped = 0
        $photosAdded = 0
        $managersSet = 0
        # The users whose unit does not exist, by sAMAccountName. They are not created.
        $unitMissing = [ordered]@{}
        $errors = [System.Collections.Generic.List[string]]::new()
        # Untyped, so a suite can stand a recorded object in for a job.
        $processingJobs = [System.Collections.Generic.List[object]]::new()
        # Assigned here and not where the manager pass starts: the catch in process reads both
        # lists, and a name that nothing has assigned yet is looked up in the caller's scopes.
        $managerJobs = [System.Collections.Generic.List[object]]::new()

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

            if (-not $userPassword) {
                # Windows complexity refuses a password that contains a part of the user's name, and
                # one password serves every user here, so it may contain a part of nobody's.
                $forbidden = @(
                    foreach ($user in $sortedUsers) {
                        Get-ADTestNameToken -DisplayName $user.Name -SamAccountName $user.SamAccountName
                    }
                )
                $plainText = New-TestPassword -Length 16 -NotContaining $forbidden
                $generatedPassword = ConvertTo-TestSecureString -PlainText $plainText
                $userPassword = $generatedPassword
            }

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
                while ($processingJobs.Count -ge $ThrottleLimit) {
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
                    $finished = @($processingJobs |
                            Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                    if ($finished) {
                        foreach ($job in $finished) {
                            $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                            $null = $processingJobs.Remove($job)
                            Remove-Job -Job $job -Force

                            $batchErrorArgs = @{
                                Kind = 'User'
                                JobName = $job.Name
                                State = $job.State
                                Result = $result
                            }
                            $errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                            if ($job.State -ne 'Completed') {
                                continue
                            }

                            # Aggregate results
                            $usersCreated += $result.Created
                            $usersSkipped += $result.Skipped
                            $photosAdded += $result.PhotosAdded
                            foreach ($row in $result.UnitMissing) { $unitMissing[$row.SamAccountName] = $row }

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
                            UnitMissing = [System.Collections.Generic.List[object]]::new()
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
                                    if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { throw }
                                    # The user goes nowhere else: no later step looks for one outside
                                    # the seed OU, and teardown would leave it behind. A preview of a
                                    # domain that has no seed yet has no unit either.
                                    if (-not $WhatIfPreference) {
                                        $batchResults.UnitMissing.Add(@{
                                                Name = $user.Name
                                                SamAccountName = $user.SamAccountName
                                                Unit = $ouPath
                                            })
                                        continue
                                    }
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
                        $WhatIfPreference, $VerbosePreference, $userPassword,
                        $script:ADTestRootName, $seedMarker.Tag, $server)
                }
                $passwordInUse = $null -ne $generatedPassword -and -not $WhatIfPreference
                $keepPassword = $passwordInUse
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
                            Kind = 'User'
                            JobName = $job.Name
                            State = $job.State
                            Result = $result
                        }
                        $errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                        if ($job.State -ne 'Completed') {
                            continue
                        }

                        # Aggregate results
                        $usersCreated += $result.Created
                        $usersSkipped += $result.Skipped
                        $photosAdded += $result.PhotosAdded
                        foreach ($row in $result.UnitMissing) { $unitMissing[$row.SamAccountName] = $row }

                        $completedBatches++
                    }

                    # Update progress
                    $percentComplete = ($completedBatches / $userBatches.Count) * 80
                    Write-Progress -Activity "Creating User Batches" -Status ("Completed $completedBatches of " +
                        "$($userBatches.Count) batches") -PercentComplete $percentComplete
                }
            }

            # Read before the retry, which counts a user it finds as skipped although the first
            # attempt may have created it.
            $foundAtFirst = $usersSkipped

            # One more attempt for the users whose creation lost its connection, before the pass that
            # looks them up as managers.
            if ($userBatches.Count -gt 0) {
                $retryArgs = @{
                    Message = $errors.ToArray()
                    Kind = 'User'
                    Row = $sortedUsers
                    NameProperty = 'Name'
                    ScriptBlock = $jobArgs.ScriptBlock
                    ArgumentList = @($domain, $IncludePhotos, $imageFolder,
                        $WhatIfPreference, $VerbosePreference, $userPassword,
                        $script:ADTestRootName, $seedMarker.Tag, $server)
                }
                $retry = Invoke-ADTestTransientRetry @retryArgs
                $errors = [System.Collections.Generic.List[string]]::new([string[]]$retry.Errors)
                if ($null -ne $retry.Result) {
                    $usersCreated += $retry.Result.Created
                    $usersSkipped += $retry.Result.Skipped
                    $photosAdded += $retry.Result.PhotosAdded
                    foreach ($row in $retry.Result.UnitMissing) { $unitMissing[$row.SamAccountName] = $row }
                }
            }
            # A user without a unit was never sent, whichever attempt found that out.
            if ($foundAtFirst + $unitMissing.Count -ge $totalUsers) {
                $passwordInUse = $false
                $keepPassword = $false
            }

            # After the retry, which takes the list of errors apart and builds it again.
            foreach ($row in $unitMissing.Values) {
                $message = ("OU not found: $($row.Unit). Skipping user creation for $($row.Name). " +
                    'Please ensure OU structure is created first.')
                Add-TestStepFailure -ErrorList $errors -Message $message
            }

            # Before the manager pass, so that a failure there does not cost the password of
            # users that exist.
            if ($passwordInUse) {
                $keepPassword = $false
                $saveArgs = @{
                    Password = $generatedPassword
                    ExportPasswordFile = $ExportPasswordFile
                    FilePath = $ExportFilePath
                    ResultReturned = $PassThru
                }
                $passwordFile = Save-TestUserPassword @saveArgs
                # Only the result has it then, and a failure in the manager pass returns none.
                $keepPassword = $PassThru -and -not $passwordFile
            }

            # Second pass: Set manager relationships using batch processing
            if (-not $WhatIfPreference) {
                Write-TestMessage -Message "Setting manager relationships..." -Type Info
                Write-Progress -Activity "Creating Users" -Status ("Setting manager " +
                    "relationships") -PercentComplete 85

                # Filter users that need manager assignments
                $usersWithManagers = @($selection.ManagerAssignments |
                        Where-Object { -not $unitMissing.Contains($_.SamAccountName) })

                if ($usersWithManagers.Count -gt 0) {
                    Write-Verbose "Processing manager assignments for $($usersWithManagers.Count) users"

                    # Group manager assignments into batches
                    $managerBatchSize = [Math]::Min($BatchSize, 20)  # Smaller batches for manager operations

                    $managerBatches = @(Split-ADTestBatch -InputObject $usersWithManagers -Size $managerBatchSize)

                    Write-Verbose ("Created $($managerBatches.Count) manager assignment batches of size " +
                        "$managerBatchSize")

                    # Process manager batches with throttling
                    $managerBatchNumber = 0
                    $completedManagerBatches = 0

                    foreach ($batch in $managerBatches) {
                        $managerBatchNumber++

                        # Wait for available slot if at throttle limit
                        while ($managerJobs.Count -ge $ThrottleLimit) {
                            Start-Sleep -Milliseconds 300

                            # The same single reading as the user batches above. This loop took two
                            # readings after the user loop was fixed, and lost the tally of every
                            # manager batch that finished between them: two runs over the same 311
                            # rows, 310 of which name a manager, reported 220 and 160 managers set.
                            $finished = @($managerJobs |
                                    Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                            if ($finished) {
                                foreach ($job in $finished) {
                                    $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                                    $null = $managerJobs.Remove($job)
                                    Remove-Job -Job $job -Force

                                    $batchErrorArgs = @{
                                        Kind = 'Manager'
                                        JobName = $job.Name
                                        State = $job.State
                                        Result = $result
                                    }
                                    $errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                                    if ($job.State -ne 'Completed') {
                                        continue
                                    }

                                    # Aggregate results
                                    $managersSet += $result.ManagersSet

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

                        $managerJobs.Add($job)
                    }

                    # Wait for all manager assignment jobs to complete
                    Write-Verbose "Waiting for all manager assignment jobs to complete..."
                    while ($managerJobs.Count -gt 0) {
                        Start-Sleep -Milliseconds 300

                        # Same single reading as the throttle loop above, for the same reason.
                        $finished = @($managerJobs |
                                Where-Object { $_.State -in 'Completed', 'Failed', 'Stopped' })
                        if ($finished) {
                            foreach ($job in $finished) {
                                $result = Receive-Job -Job $job -ErrorAction SilentlyContinue
                                $null = $managerJobs.Remove($job)
                                Remove-Job -Job $job -Force

                                $batchErrorArgs = @{
                                    Kind = 'Manager'
                                    JobName = $job.Name
                                    State = $job.State
                                    Result = $result
                                }
                                $errors.AddRange([string[]]@(Get-ADTestBatchError @batchErrorArgs))
                                if ($job.State -ne 'Completed') {
                                    continue
                                }

                                # Aggregate results
                                $managersSet += $result.ManagersSet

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
                        Message = $errors.ToArray()
                        Kind = 'Manager'
                        Row = $usersWithManagers
                        NameProperty = 'Name'
                        ScriptBlock = $managerJobArgs.ScriptBlock
                        ArgumentList = @($VerbosePreference,
                            "OU=$($script:ADTestRootName),$($domain.DomainDN)", $server)
                    }
                    $retry = Invoke-ADTestTransientRetry @retryArgs
                    $errors = [System.Collections.Generic.List[string]]::new([string[]]$retry.Errors)
                    if ($null -ne $retry.Result) {
                        $managersSet += $retry.Result.ManagersSet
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
                CreatedUsers = $usersCreated
                SkippedUsers = $usersSkipped
                BatchesProcessed = $userBatches.Count
                BatchSize = $BatchSize
                ThrottleLimit = $ThrottleLimit
                PhotosAdded = if ($IncludePhotos) { $photosAdded } else { 0 }
                ManagersSet = $managersSet
                GeneratedPassword = if ($passwordInUse) { $generatedPassword } else { $null }
                PasswordFile = $passwordFile
                Errors = $errors.ToArray()
            }

            # Display summary
            Write-TestMessage -Message "User Creation Summary (Batch Mode)" -Type Success
            Write-TestInformation "  User Creation Batches: $($results.BatchesProcessed)" -ForegroundColor Cyan
            Write-TestInformation "  Batch Size: $($results.BatchSize)" -ForegroundColor Cyan
            Write-TestInformation "  Users Created: $($results.CreatedUsers)" -ForegroundColor Green
            Write-TestInformation "  Users Skipped: $($results.SkippedUsers)" -ForegroundColor Yellow
            if ($IncludePhotos) {
                Write-TestInformation "  Photos Added: $($results.PhotosAdded)" -ForegroundColor Green
            }
            Write-TestInformation "  Managers Set: $($results.ManagersSet)" -ForegroundColor Green

            if ($passwordFile) {
                Write-TestInformation "  Password File (plain text): $passwordFile" -ForegroundColor Yellow
            }

            if ($results.Errors.Count -gt 0) {
                Write-TestInformation "  Errors: $($results.Errors.Count)" -ForegroundColor Red
                $results.Errors | ForEach-Object { Write-TestInformation "    - $_" -ForegroundColor Red }
            }

        } catch {
            # Cleanup any remaining jobs on error
            if ($processingJobs.Count -gt 0) {
                Write-Verbose ("Cleaning up $($processingJobs.Count) user creation background jobs due " +
                    "to error")
                foreach ($job in $processingJobs) {
                    Stop-Job -Job $job -ErrorAction SilentlyContinue
                    Remove-Job -Job $job -ErrorAction SilentlyContinue
                }
                $processingJobs.Clear()
            }

            if ($managerJobs.Count -gt 0) {
                Write-Verbose ("Cleaning up $($managerJobs.Count) manager assignment background jobs due " +
                    "to error")
                foreach ($job in $managerJobs) {
                    Stop-Job -Job $job -ErrorAction SilentlyContinue
                    Remove-Job -Job $job -ErrorAction SilentlyContinue
                }
                $managerJobs.Clear()
            }

            # Users may exist that have the generated password, and no result leaves this command.
            if ($keepPassword) {
                $saveArgs = @{
                    Password = $generatedPassword
                    ExportPasswordFile = $ExportPasswordFile
                    FilePath = $ExportFilePath
                }
                $null = Save-TestUserPassword @saveArgs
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
