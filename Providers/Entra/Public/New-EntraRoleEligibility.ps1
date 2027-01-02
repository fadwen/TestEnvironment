function New-EntraRoleEligibility {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Makes seeded principals eligible for the seeded custom roles, never active
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraRoleEligibility')]
    param(
        [Parameter()]
        [string[]]$EligibilityKey,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraRoleEligibilities')
    if ($EligibilityKey) {
        $definitions = @($definitions | Where-Object { $EligibilityKey -contains $_.Key })
        $missing = @($EligibilityKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for eligibility key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    # Resolved once. Both collections are small, and asking per row would cost a call each. A refused
    # listing ends the step, because an empty one says of every row that its role or unit was not seeded.
    try {
        $listArgs = @{ SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
        $roleDefinitions = @(Get-EntraSeededObject @listArgs -Type DirectoryRoles)
        $units = @(Get-EntraSeededObject @listArgs -Type AdministrativeUnits)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $roleSeed = @(Get-EntraSeedData -Name 'EntraDirectoryRoles')

    # Existing eligibilities, read once so a re-run is quiet rather than a wall of conflicts.
    $existing = @()
    try {
        $requestArgs = @{
            Method = 'GET'
            Connection = $connection
            Paginate = $true
            Path = '/roleManagement/directory/roleEligibilitySchedules'
            Query = @{ '$select' = 'id,principalId,roleDefinitionId,directoryScopeId' }
        }
        # One that a teardown of this session withdrew can still be listed.
        $liveArgs = @{ InputObject = @(Invoke-EntraRequest @requestArgs); Type = 'RoleEligibilities' }
        $existing = @(Select-EntraLiveObject @liveArgs -Connection $connection)
    } catch {
        Write-Verbose "Could not read the existing eligibility schedules: $($_.Exception.Message)"
    }

    # Written once the result is out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with objects in the tenant and the rows after it not tried.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $principalCache = @{}
    $index = 0

    foreach ($definition in $definitions) {
        $index++
        $progressArgs = @{
            Activity = 'Seeding role eligibilities'
            Status = $definition.Key
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $definitions.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        # --- The role, which must be one this module created -----------------------------
        $roleRow = $roleSeed | Where-Object { $_.Key -eq $definition.RoleKey } | Select-Object -First 1
        if (-not $roleRow) {
            $errorArgs = @{
                Message = ("Eligibility '$($definition.Key)' names role key '$($definition.RoleKey)', which has " +
                    'no seed definition, so it was not created.')
                ErrorId = 'EntraEligibilityRoleNotDefined'
                Category = [System.Management.Automation.ErrorCategory]::InvalidData
                TargetObject = $definition.Key
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        # What the row names and the tenant does not hold costs the eligibility. A preview has seeded nothing,
        # so it goes on, to say that the eligibility would be created.
        $isComplete = $true
        $outcome = 'It was not created.'
        if ($WhatIfPreference) { $outcome = 'The eligibility is created only when that exists.' }

        $roleName = '{0}{1}' -f $marker.Prefix, $roleRow.DisplayName
        $role = $roleDefinitions | Where-Object { $_.displayName -eq $roleName } | Select-Object -First 1
        if (-not $role) {
            $missingArgs = @{
                ErrorList = $passOn
                Message = ("Eligibility '$($definition.Key)' names role '$roleName', which does not exist as a " +
                    "seeded custom role. $outcome Run New-EntraDirectoryRole first. This command makes " +
                    'nobody eligible for a role that the module did not create.')
                ErrorId = 'EntraEligibilityRoleNotFound'
                TargetObject = $definition.Key
            }
            Add-EntraMissingReference @missingArgs
            if (-not $WhatIfPreference) { continue }
            $isComplete = $false
        }

        # --- The principal ---------------------------------------------------------------
        $principalKind = if ($definition.PrincipalKind -eq 'Group') { 'Group' } else { 'User' }
        $idArgs = @{
            Key = $definition.PrincipalKey
            Kind = $principalKind
            Cache = $principalCache
            Connection = $connection
            ErrorAction = 'Stop'
        }
        try {
            $principalId = Resolve-EntraSeededId @idArgs
        } catch {
            $errorArgs = @{
                Message = ("Could not look up $($principalKind.ToLower()) '$($definition.PrincipalKey)', so the " +
                    "eligibility '$($definition.Key)' was not created: $(Get-TestErrorMessage -ErrorRecord $_)")
                ErrorId = 'EntraEligibilityPrincipalLookupFailed'
                Category = [System.Management.Automation.ErrorCategory]::ReadError
                TargetObject = $definition.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        if (-not $principalId) {
            $missingArgs = @{
                ErrorList = $passOn
                Message = ("Eligibility '$($definition.Key)' names $($principalKind.ToLower()) " +
                    "'$($definition.PrincipalKey)', which does not exist. $outcome")
                ErrorId = 'EntraEligibilityPrincipalNotFound'
                TargetObject = $definition.Key
            }
            Add-EntraMissingReference @missingArgs
            if (-not $WhatIfPreference) { continue }
            $isComplete = $false
        }

        # --- The scope -------------------------------------------------------------------
        $scope = '/'
        if ($definition.ScopeKind -eq 'AdministrativeUnit') {
            $unitName = '{0}{1}' -f $marker.Prefix, $definition.ScopeUnit
            $unit = $units | Where-Object { $_.displayName -eq $unitName } | Select-Object -First 1
            if ($unit) {
                $scope = "/administrativeUnits/$($unit.id)"
            } else {
                $missingArgs = @{
                    ErrorList = $passOn
                    Message = ("Eligibility '$($definition.Key)' is scoped to administrative unit '$unitName', " +
                        'which does not exist, or is not one the seed may use. ' +
                        "$outcome The whole directory would be a wider scope.")
                    ErrorId = 'EntraEligibilityUnitNotFound'
                    TargetObject = $definition.Key
                }
                Add-EntraMissingReference @missingArgs
                if (-not $WhatIfPreference) { continue }
                $isComplete = $false
                # For the text of the preview only.
                $scope = "administrative unit $unitName"
            }
        }

        $already = $null
        if ($isComplete) {
            $already = $existing | Where-Object {
                $_.principalId -eq $principalId -and $_.roleDefinitionId -eq $role.id -and
                $_.directoryScopeId -eq $scope
            } | Select-Object -First 1
        }

        $describe = '{0} eligible for {1} at {2}' -f $definition.PrincipalKey, $roleName, $scope

        if ($already) {
            Write-Verbose "Eligibility already exists: $describe"
            if ($PassThru) {
                [PSCustomObject]@{
                    PSTypeName = 'EntraRoleEligibility'
                    Key = $definition.Key
                    Id = $already.id
                    Role = $roleName
                    Principal = $definition.PrincipalKey
                    Kind = $principalKind
                    Scope = $scope
                    Purpose = $definition.Purpose
                }
            }
            continue
        }

        Write-Verbose "Eligibility '$($definition.Key)': $describe"
        if (-not $PSCmdlet.ShouldProcess($describe, 'Create eligible role schedule')) { continue }

        # TryParse writes zero into its target when it fails, so it cannot be given the variable
        # holding the default - a bad row would silently become a zero-day eligibility.
        $days = 30
        $parsed = 0
        if ($definition.DurationDays -and [int]::TryParse($definition.DurationDays, [ref]$parsed) -and $parsed -gt 0) {
            $days = $parsed
        }

        try {
            # adminAssign on roleEligibilityScheduleRequests. The active counterpart lives at
            # roleAssignmentScheduleRequests, and this module never posts to it.
            $requestArgs = @{
                Method = 'POST'
                Connection = $connection
                Path = '/roleManagement/directory/roleEligibilityScheduleRequests'
                Body = @{
                    action = 'adminAssign'
                    principalId = $principalId
                    roleDefinitionId = $role.id
                    directoryScopeId = $scope

                    # For the human reading PIM's audit view, and for nothing else. The justification
                    # lives on the *request*, not on the schedule it produces - a
                    # unifiedRoleEligibilitySchedule exposes no such property - so teardown cannot
                    # read it back and does not try. Ownership rests entirely on the role definition
                    # the schedule points at, which is the one marker that survives.
                    justification = $marker.Description
                    scheduleInfo = @{
                        startDateTime = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        expiration = @{
                            # afterDuration rather than noExpiration, on purpose. A lab that is
                            # never torn down stops offering the activation after this elapses.
                            type = 'afterDuration'
                            duration = 'P{0}D' -f $days
                        }
                    }
                }
            }
            $request = Invoke-EntraRequest @requestArgs
        } catch {
            $message = $_.Exception.Message

            # An eligibility that is already there. Reached whenever the pre-read above failed -
            # it is caught to a verbose line, so a throttled read makes every row look new - and
            # a correctly seeded tenant would then report three failures for being correct.
            # New-EntraDirectoryRole and the group membership in New-EntraGuestUser both treat
            # "already there" as the ordinary answer on a re-run, and so does this.
            if ($message -match 'RoleAssignmentExists|RoleEligibilityExists|already exists|conflicting object') {
                Write-Verbose "Eligibility already exists: $describe"
                if ($PassThru) {
                    [PSCustomObject]@{
                        PSTypeName = 'EntraRoleEligibility'
                        Key = $definition.Key
                        Id = $null
                        Role = $roleName
                        Principal = $definition.PrincipalKey
                        Kind = $principalKind
                        Scope = $scope
                        Purpose = $definition.Purpose
                    }
                }
                continue
            }

            # PIM comes with P2 and with Governance. Without either the create is refused, and the
            # message names the subscription rather than the request, which reads like a bug in the
            # caller unless it is said out loud.
            if ($message -match 'AadPremium|subscription|licen[cs]e|RoleAssignmentPolicy|not enabled') {
                Write-Warning ("Could not create the eligibility '$($definition.Key)': " +
                    "$(Get-TestErrorMessage -ErrorRecord $_). Privileged Identity " +
                    'Management requires Entra ID P2 or Entra ID Governance - without either the custom roles ' +
                    'still exist, and nothing is eligible for them. Skip this step with -Skip RoleEligibilities.')
            } else {
                $errorArgs = @{
                    Message = "Could not create the eligibility '$($definition.Key)': $message"
                    ErrorId = 'EntraEligibilityNotCreated'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
            continue
        }

        if ($PassThru) {
            [PSCustomObject]@{
                PSTypeName = 'EntraRoleEligibility'
                Key = $definition.Key

                # targetScheduleId, not the request's own id. The POST returns a
                # roleEligibilityScheduleRequest, whose id addresses the *request* - a different
                # object at a different endpoint from the schedule it produced. Returning that
                # would make Id mean one thing on a first run and another on a re-run, where the
                # already-exists path above reports the schedule id.
                Id = if ($request.targetScheduleId) { $request.targetScheduleId } else { $request.id }
                Role = $roleName
                Principal = $definition.PrincipalKey
                Kind = $principalKind
                Scope = $scope
                Purpose = $definition.Purpose
            }
        }

        Write-Verbose "Created eligibility: $describe"
    }

    Write-TestProgress -Activity 'Seeding role eligibilities' -Completed -ShowProgress:$ShowProgress

    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
