function New-EntraApplication {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded app registrations, service principals and assignments
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraApplication')]
    param(
        [Parameter()]
        [string[]]$ApplicationKey,

        [Parameter()]
        [switch]$SkipAssignment,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraApplications')
    if ($ApplicationKey) {
        $definitions = @($definitions | Where-Object { $ApplicationKey -contains $_.Key })
        $missing = @($ApplicationKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for application key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    # The all-zero GUID is Entra's "default access" app role: assigned to the application,
    # but to no role it defines. It is what the portal writes for an app with no app roles.
    $defaultAccessRoleId = '00000000-0000-0000-0000-000000000000'

    # Entra places no uniqueness constraint on an application's displayName, so without this a
    # re-run creates a second registration - and a second service principal - for each one. A refused
    # listing would do the same if it were taken for an empty one, so it ends the step.
    $existingByName = @{}
    $listArgs = @{ Type = 'Applications'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
    try {
        foreach ($application in @(Get-EntraSeededObject @listArgs)) {
            $existingByName[$application.displayName] = $application
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # Written once the result is out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with objects in the tenant and no result that names them.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $created = [System.Collections.Generic.List[object]]::new()
    $cache = @{}
    $index = 0

    foreach ($definition in $definitions) {
        $index++
        $displayName = '{0}{1}' -f $marker.Prefix, $definition.DisplayName

        $progressArgs = @{
            Activity = 'Seeding applications'
            Status = $displayName
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $definitions.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        # An application that exists goes through the same service principal and the same assignments as a
        # new one, so a run completes what an earlier one could not write.
        $application = $null
        $servicePrincipalId = $null
        $assigned = [System.Collections.Generic.List[string]]::new()
        $needsPrincipal = [bool]::Parse($definition.CreateServicePrincipal)
        if ($existingByName.ContainsKey($displayName)) {
            Write-Verbose "Application '$displayName' already exists; reusing it"
            $application = $existingByName[$displayName]
            $tags = @($application.tags)
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Path = '/servicePrincipals'
                    Connection = $connection
                    Paginate = $true
                    ConsistencyLevel = $true
                    Query = @{ '$filter' = "appId eq '$($application.appId)'"; '$select' = 'id' }
                }
                $existingPrincipal = @(Invoke-EntraRequest @requestArgs) | Select-Object -First 1
                if ($null -ne $existingPrincipal) { $servicePrincipalId = $existingPrincipal.id }
                $needsPrincipal = $needsPrincipal -and -not $servicePrincipalId -and
                $PSCmdlet.ShouldProcess($displayName, 'Create service principal')
            } catch {
                # Not known to be missing, so none is created.
                $needsPrincipal = $false
                $errorArgs = @{
                    Message = ("Could not look up the service principal of '$displayName', which exists, so " +
                        'the result does not name it and nothing was assigned to it: ' +
                        (Get-TestErrorMessage -ErrorRecord $_))
                    ErrorId = 'EntraApplicationPrincipalLookupFailed'
                    Category = [System.Management.Automation.ErrorCategory]::ReadError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        } else {
            if (-not $PSCmdlet.ShouldProcess($displayName, 'Create application')) { continue }

            # tags is the ownership marker for applications, and unlike the user seed tag it is
            # both writable at create time and returned on read. The extra tags from the CSV are
            # appended, so HideApp works without displacing the marker.
            $tags = @($marker.Tag) + @($definition.Tags -split ';' | Where-Object { $_ })

            $body = @{
                displayName = $displayName
                signInAudience = $definition.SignInAudience
                tags = $tags
                notes = $marker.Description
            }

            # Reply URLs are the nearest thing Entra has to Okta's trusted origins, and the two
            # collections are not interchangeable: a URL under `web` is a redirect target for a
            # confidential client, while one under `spa` additionally makes Entra emit the CORS
            # headers a browser needs for the token request. Putting a single-page app's URL in
            # `web` produces an app that redirects correctly and then fails at the token call.
            $webUris = @($definition.WebRedirectUris -split ';' | Where-Object { $_ } |
                    ForEach-Object { $_.Trim() })
            $spaUris = @($definition.SpaRedirectUris -split ';' | Where-Object { $_ } |
                    ForEach-Object { $_.Trim() })

            if ($webUris) { $body.web = @{ redirectUris = $webUris; homePageUrl = $webUris[0] } }
            if ($spaUris) { $body.spa = @{ redirectUris = $spaUris } }

            try {
                $application = Invoke-EntraRequest -Method POST -Path '/applications' -Body $body
            } catch {
                $errorArgs = @{
                    Message = "Failed to create application '${displayName}': $($_.Exception.Message)"
                    ErrorId = 'EntraApplicationNotCreated'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }
            Write-Verbose "Created application '$displayName' ($($application.id))"
        }

        if ($needsPrincipal) {
            try {
                # This is the call that loses the race with replication most reliably of any
                # in the module, and it does so as a 400 rather than a 404 - Graph says the
                # appId "does not reference a valid application object" about an application
                # it created moments earlier. Status code alone cannot distinguish that from
                # a genuinely bad request, so the retry matches the message. The same race also
                # arrives as a 403 saying the backing application must be in the local tenant, or
                # that the caller is not the owner of the application it has just created.
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/servicePrincipals'
                    RetryOnNotFound = $true
                    RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                    Body = @{
                        appId = $application.appId
                        tags = $tags
                    }
                }
                $servicePrincipal = Invoke-EntraRequest @requestArgs
                $servicePrincipalId = $servicePrincipal.id
                Write-Verbose "Created service principal for '$displayName' ($servicePrincipalId)"
            } catch {
                $errorArgs = @{
                    Message = ("The service principal of application '$displayName' could not be created: " +
                        "$(Get-TestErrorMessage -ErrorRecord $_). " +
                        'Nothing can be assigned to it until one exists.')
                    ErrorId = 'EntraApplicationPrincipalNotCreated'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        }

        if (-not $SkipAssignment -and $servicePrincipalId -and $definition.AppRoleAssignments) {
            foreach ($key in ($definition.AppRoleAssignments -split ';' | Where-Object { $_ })) {
                $key = $key.Trim()

                # The CSV does not say whether an assignee is a user or a group, because the
                # keys are already unique across both files. Groups are tried first: the
                # group seed file is the smaller lookup and a group key never collides with
                # a user key.
                $principalId = $null
                try {
                    $lookupArgs = @{ Key = $key; Cache = $cache; Connection = $connection; ErrorAction = 'Stop' }
                    $principalId = Resolve-EntraSeededId @lookupArgs -Kind Group
                    if (-not $principalId) {
                        $principalId = Resolve-EntraSeededId @lookupArgs -Kind User
                    }
                } catch {
                    # The application exists, so it stays in the result, and the next assignee is tried.
                    $errorArgs = @{
                        Message = ("Could not look up '$key', so it was not assigned to '$displayName': " +
                            (Get-TestErrorMessage -ErrorRecord $_))
                        ErrorId = 'EntraAssigneeLookupFailed'
                        Category = [System.Management.Automation.ErrorCategory]::ReadError
                        TargetObject = $key
                        InnerException = $_.Exception
                    }
                    $passOn.Add((New-TestErrorRecord @errorArgs))
                    continue
                }
                if (-not $principalId) {
                    $missingArgs = @{
                        ErrorList = $passOn
                        Message = ("Application '$($definition.Key)' assigns '$key', which matches no seeded " +
                            'user or group, so it was not assigned.')
                        ErrorId = 'EntraAssigneeNotFound'
                        TargetObject = $key
                    }
                    Add-EntraMissingReference @missingArgs
                    continue
                }

                if (-not $PSCmdlet.ShouldProcess($displayName, "Assign $key")) { continue }

                try {
                    Invoke-EntraRequest -Method POST -Path "/servicePrincipals/$servicePrincipalId/appRoleAssignedTo" -RetryOnNotFound -Body @{
                        principalId = $principalId
                        resourceId = $servicePrincipalId
                        appRoleId = $defaultAccessRoleId
                    } | Out-Null
                    $assigned.Add($key)
                    Write-Verbose "Assigned '$key' to '$displayName'"
                } catch {
                    if ($_.Exception.Message -match 'already exist|Permission being assigned already exists') {
                        $assigned.Add($key)
                        Write-Verbose "'$key' is already assigned to '$displayName'"
                    } else {
                        $errorArgs = @{
                            Message = "Could not assign '$key' to '$displayName': $($_.Exception.Message)"
                            ErrorId = 'EntraApplicationNotAssigned'
                            Category = [System.Management.Automation.ErrorCategory]::WriteError
                            TargetObject = $key
                            InnerException = $_.Exception
                        }
                        $passOn.Add((New-TestErrorRecord @errorArgs))
                    }
                }
            }
        }

        $created.Add([PSCustomObject]@{
                PSTypeName = 'EntraApplication'
                Key = $definition.Key
                Id = $application.id
                AppId = $application.appId
                ServicePrincipalId = $servicePrincipalId
                DisplayName = $displayName
                Tags = $tags
                Assignments = $assigned.ToArray()
                Purpose = $definition.Purpose
            })
    }

    # Applications go in an administrative unit like everything else. Their service principals
    # cannot - Graph accepts only users, groups, devices and applications as unit members - so
    # those stay identified by the name prefix and their seed tag.
    if ($created.Count -gt 0) {
        try {
            $containmentArgs = @{
                Type = 'Applications'
                ObjectId = @($created.Id)
                What = 'applications'
                Connection = $connection
                ShowProgress = $ShowProgress
            }
            Add-EntraSeedContainment @containmentArgs
        } catch {
            $passOn.Add($_)
        }
    }

    Write-TestProgress -Activity 'Seeding applications' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) { $created.ToArray() }
    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
