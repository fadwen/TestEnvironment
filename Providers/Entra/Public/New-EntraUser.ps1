function New-EntraUser {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded users defined in Data\EntraUsers.csv
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraUser')]
    param(
        [Parameter()]
        [string[]]$UserKey,

        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [switch]$SkipManagers,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraUsers')
    if ($Tier) { $definitions = @($definitions | Where-Object { $Tier -contains $_.Tier }) }
    if ($UserKey) {
        $definitions = @($definitions | Where-Object { $UserKey -contains $_.Key })
        $missing = @($UserKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for user key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    Write-Verbose "Creating $($definitions.Count) user(s)"

    # A user that exists from an earlier run is reused rather than created again, so that the
    # tag, manager and unit phases still reach it: a run that stopped part way, or a create whose
    # reply was lost, leaves a user without them. Found the way teardown finds them, so a user
    # this step reuses is one teardown would remove. A UPN is case-insensitive in Entra.
    $upnComparer = [System.StringComparer]::OrdinalIgnoreCase
    $existingByUpn = [System.Collections.Generic.Dictionary[string, object]]::new($upnComparer)
    $listArgs = @{ Type = 'Users'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
    try {
        foreach ($user in @(Get-EntraSeededObject @listArgs)) {
            $upnProperty = $user.PSObject.Properties['userPrincipalName']
            if ($null -ne $upnProperty -and $upnProperty.Value) {
                $existingByUpn[[string]$upnProperty.Value] = $user
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if ($existingByUpn.Count -gt 0) {
        Write-Verbose "$($existingByUpn.Count) seeded user(s) already exist and will be reused"
    }

    # Written once the result is out. Under -ErrorAction Stop a report written where the failure
    # is found would end the step there, before the later phases reach the users that did work.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # --- Phase 1: create ---------------------------------------------------------------
    $createRequests = [System.Collections.Generic.List[object]]::new()
    $definitionByKey = @{}
    $idByKey = @{}

    foreach ($definition in $definitions) {
        $upn = '{0}{1}@{2}' -f $marker.Prefix, $definition.Key, $marker.UpnSuffix
        $definitionByKey[$definition.Key] = $definition

        if ($existingByUpn.ContainsKey($upn)) {
            # Asked here, because the later phases change the user and -WhatIf must send nothing.
            if ($PSCmdlet.ShouldProcess($upn, 'Tag, set the manager of and contain existing user')) {
                Write-Verbose "User '$upn' already exists; reusing it"
                $idByKey[$definition.Key] = $existingByUpn[$upn].id
            }
            continue
        }

        # ShouldProcess is asked per object even though the send is batched, so -WhatIf still
        # names every user and -Confirm can still decline one.
        if (-not $PSCmdlet.ShouldProcess($upn, 'Create user')) { continue }

        $body = @{
            accountEnabled = [bool]::Parse($definition.AccountEnabled)

            # The one object that does NOT take the seed prefix on its name. Seeded people carry
            # real names on purpose: the same person exists in the AD lab, and matching them by
            # display name is what makes hybrid identity testable. Prefixing here broke that for
            # no gain, because a user's ownership is proved by the administrative unit holding
            # it and by the prefix still present on its UPN - neither of which a human reads.
            displayName = $definition.DisplayName
            mailNickname = ('{0}{1}' -f $marker.Prefix, $definition.Key) -replace '[^A-Za-z0-9]', ''
            userPrincipalName = $upn
            passwordProfile = @{
                forceChangePasswordNextSignIn = $false
                password = New-TestPassword
            }
        }

        # Only send optional properties that carry a value. Sending an empty string is not the
        # same as omitting it - Entra stores the empty string, and 'set to nothing' then looks
        # different from 'never set' to anything reading the directory afterwards.
        if ($definition.GivenName) { $body.givenName = $definition.GivenName }
        if ($definition.Surname) { $body.surname = $definition.Surname }
        if ($definition.Department) { $body.department = $definition.Department }
        if ($definition.JobTitle) { $body.jobTitle = $definition.JobTitle }
        if ($definition.EmployeeId) { $body.employeeId = $definition.EmployeeId }
        if ($definition.EmployeeType) { $body.employeeType = $definition.EmployeeType }

        # Owen deliberately has none. Entra accepts the user and then refuses every licence
        # assignment for it, which is the most common licensing failure there is.
        if ($definition.UsageLocation) { $body.usageLocation = $definition.UsageLocation }

        $createRequests.Add([PSCustomObject]@{
                Reference = $definition.Key
                Method = 'POST'
                Url = '/users'
                Body = $body
            })
    }

    $createResults = @()
    if ($createRequests.Count -gt 0) {
        $batchArgs = @{
            Request = $createRequests
            Connection = $connection
            Activity = 'Seeding users'
            ShowProgress = $ShowProgress
        }
        $createResults = @(Invoke-EntraBatch @batchArgs)
    }

    $createdCount = 0
    foreach ($result in $createResults) {
        if ($result.Success -and $result.Body.id) {
            $idByKey[$result.Reference] = $result.Body.id
            $createdCount++
        } elseif ([string]$result.Error -match 'same value for property userPrincipalName already exists') {
            # The lookup above claims every listed user with a UPN of the seed, so the holder was not
            # listed. Graph lists a user some seconds after it was created, so this is one that was made
            # just now, by an interrupted or parallel run or by this one: Invoke-EntraBatch sends a create
            # again after a server error, and the first can have done its work. Or it was deleted a moment
            # ago, and its UPN is free again within seconds: a user in the recycle bin has another UPN. It
            # is not adopted, and the next run finds it.
            $upn = '{0}{1}@{2}' -f $marker.Prefix, $result.Reference, $marker.UpnSuffix
            $errorArgs = @{
                Message = ("User '$upn' was not created: the UPN is held by a user that Entra does not list, " +
                    'most likely one that this run or another has just created, or one deleted a moment ago. ' +
                    'Wait a few minutes and run again.')
                ErrorId = 'EntraUserUpnTaken'
                Category = [System.Management.Automation.ErrorCategory]::ResourceExists
                TargetObject = $upn
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
        } else {
            $errorArgs = @{
                Message = "Could not create user '$($result.Reference)': $($result.Error)"
                ErrorId = 'EntraUserNotCreated'
                Category = [System.Management.Automation.ErrorCategory]::WriteError
                TargetObject = $result.Reference
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
        }
    }
    Write-Verbose "Created $createdCount of $($createRequests.Count) user(s)"

    # --- Phase 2: seed tag -------------------------------------------------------------
    # Separate because Graph rejects onPremisesExtensionAttributes on POST /users.
    if ($idByKey.Count -gt 0) {
        $tagRequests = foreach ($key in $idByKey.Keys) {
            [PSCustomObject]@{
                Reference = $key
                Method = 'PATCH'
                Url = "/users/$($idByKey[$key])"
                Body = @{
                    onPremisesExtensionAttributes = @{ extensionAttribute15 = $marker.Tag }
                    companyName = $marker.Tag
                }
            }
        }

        $batchArgs = @{
            Request = @($tagRequests)
            Connection = $connection
            # A user created moments before is a 404 to a copy of the directory it has not reached.
            RetryOnNotFound = $true
            Activity = 'Tagging users'
            ShowProgress = $ShowProgress
        }
        $tagResults = @(Invoke-EntraBatch @batchArgs)
        $untagged = @($tagResults | Where-Object { -not $_.Success })
        if ($untagged.Count -gt 0) {
            $errorArgs = @{
                Message = ("$($untagged.Count) user(s) could not be tagged. They remain identifiable by " +
                    'their prefixed UPN and their administrative unit, so teardown will still find them. ' +
                    "First error: $($untagged[0].Error)")
                ErrorId = 'EntraUserNotTagged'
                Category = [System.Management.Automation.ErrorCategory]::WriteError
                TargetObject = @($untagged.Reference)
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
        }
    }

    # --- Phase 3: managers -------------------------------------------------------------
    if (-not $SkipManagers -and $idByKey.Count -gt 0) {
        $managerRequests = [System.Collections.Generic.List[object]]::new()

        foreach ($key in $idByKey.Keys) {
            $definition = $definitionByKey[$key]
            if (-not $definition.Manager) { continue }

            # A manager outside -UserKey or -Tier may still exist from an earlier run.
            $managerId = $null
            $managerUpn = '{0}{1}@{2}' -f $marker.Prefix, $definition.Manager, $marker.UpnSuffix
            if ($idByKey.ContainsKey($definition.Manager)) {
                $managerId = $idByKey[$definition.Manager]
            } elseif ($existingByUpn.ContainsKey($managerUpn)) {
                $managerId = $existingByUpn[$managerUpn].id
            }
            if (-not $managerId) {
                Write-Verbose "User '$key' names manager '$($definition.Manager)', who does not exist."
                continue
            }

            $managerRequests.Add([PSCustomObject]@{
                    Reference = $key
                    Method = 'PUT'
                    Url = "/users/$($idByKey[$key])/manager/`$ref"
                    Body = @{ '@odata.id' = "$($connection.GraphBaseUri)/v1.0/users/$managerId" }
                })
        }

        if ($managerRequests.Count -gt 0) {
            $batchArgs = @{
                Request = $managerRequests.ToArray()
                Connection = $connection
                # For the same reason, and here there are two users who may not have arrived.
                RetryOnNotFound = $true
                Activity = 'Setting managers'
                ShowProgress = $ShowProgress
            }
            $managerResults = @(Invoke-EntraBatch @batchArgs)
            $failed = @($managerResults | Where-Object { -not $_.Success })
            if ($failed.Count -gt 0) {
                $errorArgs = @{
                    Message = ("$($failed.Count) manager relationship(s) could not be set. First error: " +
                        $failed[0].Error)
                    ErrorId = 'EntraUserManagerNotSet'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = @($failed.Reference)
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
            $setCount = @($managerResults | Where-Object -Property Success).Count
            Write-Verbose "Set $setCount manager relationship(s)"
        }
    }

    # --- Phase 4: containment ----------------------------------------------------------
    if ($idByKey.Count -gt 0) {
        # Kept like the others: the result and the errors above it are written whatever happens here.
        try {
            $containmentArgs = @{
                Type = 'Users'
                ObjectId = @($idByKey.Values)
                What = 'users'
                Connection = $connection
                ShowProgress = $ShowProgress
            }
            Add-EntraSeedContainment @containmentArgs
        } catch {
            $passOn.Add($_)
        }
    }

    Write-TestProgress -Activity 'Seeding users' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) {
        foreach ($key in $idByKey.Keys) {
            $definition = $definitionByKey[$key]
            [PSCustomObject]@{
                PSTypeName = 'EntraUser'
                Key = $key
                Id = $idByKey[$key]
                DisplayName = $definition.DisplayName
                UserPrincipalName = '{0}{1}@{2}' -f $marker.Prefix, $key, $marker.UpnSuffix
                Department = $definition.Department
                AccountEnabled = [bool]::Parse($definition.AccountEnabled)
                UsageLocation = $definition.UsageLocation
                Tier = $definition.Tier
                Purpose = $definition.Purpose
            }
        }
    }

    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
