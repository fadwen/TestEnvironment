function New-EntraConditionalAccessPolicy {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Conditional Access policies, always in report-only state
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraConditionalAccessPolicy')]
    param(
        [Parameter()]
        [string[]]$PolicyKey,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraConditionalAccessPolicies')
    if ($PolicyKey) {
        $definitions = @($definitions | Where-Object { $PolicyKey -contains $_.Key })
        $missing = @($PolicyKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for policy key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    $cache = @{}

    # Named locations are resolved once. They are referenced by key in the CSV.
    $locationDefinitions = @(Get-EntraSeedData -Name 'EntraNamedLocations')

    # Only the locations some policy actually names need to resolve. Requiring all of them
    # would make an unreferenced location's absence block policies that do not use it.
    $referencedLocationKeys = @(
        foreach ($definition in $definitions) {
            ($definition.IncludeLocations -split ';' | Where-Object { $_ })
            ($definition.ExcludeLocations -split ';' | Where-Object { $_ })
        }
    ) | ForEach-Object { $_.Trim() } | Sort-Object -Unique

    $locationsByKey = @{}
    $buildLocationMap = {
        $locationsByKey = @{}
        # A refused listing ends the step here and below, before anything is created. Taken for an empty one,
        # it would refuse a policy for a location or an application that exists, or create a second copy of it.
        $listArgs = @{ Type = 'NamedLocations'; SkipDeleted = $true; Connection = $connection }
        try {
            $seededLocations = @(Get-EntraSeededObject @listArgs -ErrorAction Stop)
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        foreach ($locationDefinition in $seededLocations) {
            foreach ($candidate in $locationDefinitions) {
                if ($locationDefinition.displayName -eq ('{0}{1}' -f $marker.Prefix, $candidate.DisplayName)) {
                    $locationsByKey[$candidate.Key] = $locationDefinition.id
                }
            }
        }
        return $locationsByKey
    }

    $locationsByKey = & $buildLocationMap

    # Applications are addressed by appId, not by directory object id - Conditional Access names
    # the client identifier, and passing the object id yields a policy that silently matches
    # nothing at all. Built once here for the same reason the location map is.
    $applicationDefinitions = @(Get-EntraSeedData -Name 'EntraApplications')
    $applicationsByKey = @{}
    $listArgs = @{ Type = 'Applications'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
    try {
        $seededApps = @(Get-EntraSeededObject @listArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    foreach ($seededApp in $seededApps) {
        foreach ($candidate in $applicationDefinitions) {
            if ($seededApp.displayName -eq ('{0}{1}' -f $marker.Prefix, $candidate.DisplayName)) {
                $applicationsByKey[$candidate.Key] = $seededApp.appId
            }
        }
    }

    # The named locations step runs immediately before this one, and Graph does not list a
    # location the instant it is created. Without this retry a policy that names one is refused
    # on a full seed and created on a re-run, which is the most confusing kind of intermittent.
    $missingLocationKeys = @($referencedLocationKeys | Where-Object { -not $locationsByKey.ContainsKey($_) })
    if ($missingLocationKeys -and -not $WhatIfPreference) {
        Write-Verbose ("Named location(s) $($missingLocationKeys -join ', ') are not listed yet; " +
            'waiting for replication before giving up on them.')
        foreach ($delay in 5, 10, 15) {
            Start-Sleep -Seconds $delay
            $locationsByKey = & $buildLocationMap
            $missingLocationKeys = @($referencedLocationKeys | Where-Object { -not $locationsByKey.ContainsKey($_) })
            if (-not $missingLocationKeys) { break }
        }
    }

    # A failed read is kept until a policy asks for a strength. Taken for a tenant without strengths, it
    # would say of that policy that the strength does not exist, which nobody knows.
    $strengthsByName = @{}
    $strengthFailure = $null
    try {
        $requestArgs = @{
            Method = 'GET'
            Path = '/identity/conditionalAccess/authenticationStrength/policies'
            Connection = $connection
        }
        # Not through Get-EntraSeededObject, which leaves out the built-in ones.
        $liveArgs = @{
            InputObject = @((Invoke-EntraRequest @requestArgs).value | Where-Object { $null -ne $_ })
            Type = 'AuthenticationStrengths'
            Connection = $connection
        }
        foreach ($strength in @(Select-EntraLiveObject @liveArgs)) {
            $strengthsByName[$strength.displayName] = $strength.id
        }
    } catch {
        $strengthFailure = $_
    }

    # Entra places no uniqueness constraint on a policy's displayName, so without this a re-run
    # creates a second copy of every policy - and a duplicated Conditional Access policy is a
    # worse thing to leave behind than a duplicated group.
    $existingByName = @{}
    $listArgs = @{
        Type = 'ConditionalAccessPolicies'
        SkipDeleted = $true
        Connection = $connection
        ErrorAction = 'Stop'
    }
    try {
        foreach ($policy in @(Get-EntraSeededObject @listArgs)) {
            $existingByName[$policy.displayName] = $policy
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
            Activity = 'Seeding Conditional Access policies'
            Status = $displayName
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $definitions.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        if ($existingByName.ContainsKey($displayName)) {
            Write-Verbose "Conditional Access policy '$displayName' already exists; reusing it"
            if ($PassThru) {
                [PSCustomObject]@{
                    PSTypeName = 'EntraConditionalAccessPolicy'
                    Key = $definition.Key
                    Id = $existingByName[$displayName].id
                    DisplayName = $displayName
                    State = $existingByName[$displayName].state
                    IncludeGroups = @($definition.IncludeGroups -split ';' | Where-Object { $_ })
                    GrantControls = @($definition.GrantControls -split ';' | Where-Object { $_ })
                    Operator = $definition.GrantOperator
                    Purpose = $definition.Purpose
                }
            }
            continue
        }

        # A lookup that Graph refuses costs the whole policy. Created without the group or the excluded
        # user, it would mean something the row does not say, and no later run would put that right,
        # because a policy that exists is reused as it is.
        $lookupArgs = @{ Cache = $cache; Connection = $connection; ErrorAction = 'Stop' }
        # What the row names and the tenant does not hold. For the same reason it costs the policy too,
        # once all of it is known.
        $notFound = [System.Collections.Generic.List[string]]::new()
        $key = ''
        try {
            $includeGroupIds = @(foreach ($key in ($definition.IncludeGroups -split ';' | Where-Object { $_ })) {
                    $id = Resolve-EntraSeededId -Key $key.Trim() -Kind Group @lookupArgs
                    if ($id) { $id } else { $notFound.Add("group '$($key.Trim())'") }
                })

            $excludeGroupIds = @(foreach ($key in ($definition.ExcludeGroups -split ';' | Where-Object { $_ })) {
                    $id = Resolve-EntraSeededId -Key $key.Trim() -Kind Group @lookupArgs
                    if ($id) { $id } else { $notFound.Add("group '$($key.Trim())'") }
                })

            # Named users rather than a group, because that is how a break-glass exclusion is written
            # in practice and it is the shape most likely to be got wrong by a script reading policy.
            $excludeUserIds = @(foreach ($key in ($definition.ExcludeUsers -split ';' | Where-Object { $_ })) {
                    $id = Resolve-EntraSeededId -Key $key.Trim() -Kind User @lookupArgs
                    if ($id) { $id } else { $notFound.Add("user '$($key.Trim())'") }
                })
        } catch {
            $errorArgs = @{
                Message = ("Could not look up '$($key.Trim())', which policy '$($definition.Key)' names, so the " +
                    "policy was not created: $(Get-TestErrorMessage -ErrorRecord $_)")
                ErrorId = 'EntraPolicyPrincipalLookupFailed'
                Category = [System.Management.Automation.ErrorCategory]::ReadError
                TargetObject = $definition.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        if (-not $includeGroupIds -and $notFound.Count -eq 0) {
            # An unscoped Conditional Access policy applies to everyone in the tenant. Even
            # report-only, that would put a lab object into every real person's sign-in
            # evaluation, so a policy that resolves no groups is refused rather than created.
            $errorArgs = @{
                Message = ("Policy '$($definition.Key)' resolved no groups to scope to, and an unscoped " +
                    'Conditional Access policy applies tenant-wide. Refusing to create it.')
                ErrorId = 'EntraPolicyNotScoped'
                Category = [System.Management.Automation.ErrorCategory]::InvalidData
                TargetObject = $definition.Key
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        # 'All' passes through; anything else is a seed application key resolved to its appId.
        # Every policy used to target All, which left the eight seeded applications referenced by
        # nothing and made "which policies affect this app" unanswerable in the lab.
        $includeApplicationIds = @(foreach ($key in ($definition.IncludeApplications -split ';' | Where-Object { $_ })) {
                $trimmed = $key.Trim()
                if ($trimmed -eq 'All') {
                    'All'
                } elseif ($applicationsByKey.ContainsKey($trimmed)) {
                    $applicationsByKey[$trimmed]
                } else {
                    $notFound.Add("seeded application '$trimmed'")
                }
            })

        if ($includeApplicationIds.Count -eq 0 -and $notFound.Count -eq 0) {
            # Falling back to All here would turn a policy meant for one application into one
            # that touches every application in the tenant. Refused, exactly as an unscoped
            # policy is refused above.
            $errorArgs = @{
                Message = ("Policy '$($definition.Key)' resolved no applications to target. Refusing to create " +
                    'it, because defaulting to All would widen it to the whole tenant.')
                ErrorId = 'EntraPolicyNoApplication'
                Category = [System.Management.Automation.ErrorCategory]::InvalidData
                TargetObject = $definition.Key
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        $conditions = @{
            users = @{
                includeGroups = $includeGroupIds
                excludeGroups = $excludeGroupIds
                excludeUsers = $excludeUserIds
            }
            applications = @{
                includeApplications = $includeApplicationIds
            }
            clientAppTypes = @($definition.ClientAppTypes -split ';' | Where-Object { $_ })
        }

        $platforms = @($definition.IncludePlatforms -split ';' | Where-Object { $_ })
        if ($platforms) {
            $conditions.platforms = @{ includePlatforms = $platforms; excludePlatforms = @() }
        }

        $includeLocationIds = @(foreach ($key in ($definition.IncludeLocations -split ';' | Where-Object { $_ })) {
                if ($locationsByKey.ContainsKey($key.Trim())) {
                    $locationsByKey[$key.Trim()]
                } else {
                    $notFound.Add("location '$($key.Trim())'")
                }
            })
        $excludeLocationIds = @(foreach ($key in ($definition.ExcludeLocations -split ';' | Where-Object { $_ })) {
                if ($locationsByKey.ContainsKey($key.Trim())) {
                    $locationsByKey[$key.Trim()]
                } else {
                    $notFound.Add("location '$($key.Trim())'")
                }
            })

        if ($includeLocationIds -or $excludeLocationIds) {
            # 'All' rather than the include list when only exclusions are named: the inverted
            # form - everywhere except these - is the one the CSV describes, and writing the
            # exclusions without it would produce a policy that applies nowhere.
            #
            # The outer @() is load-bearing and cannot be dropped. Assigning the result of an
            # if expression unrolls a single-element array to a scalar, so this produced
            # "includeLocations":"All" rather than ["All"]. Graph rejects that with error 1007,
            # "does not match the schema of ConditionalAccessPolicy type", naming no field -
            # which reads exactly like a transient failure and is not one.
            $conditions.locations = @{
                includeLocations = @(if ($includeLocationIds) { $includeLocationIds } else { 'All' })
                excludeLocations = @($excludeLocationIds)
            }
        }

        $riskLevels = @($definition.SignInRiskLevels -split ';' | Where-Object { $_ })
        if ($riskLevels) { $conditions.signInRiskLevels = $riskLevels }

        # Sign-in risk and user risk are different conditions and are routinely confused by
        # scripts that read policy, which is reason enough for the data to carry both.
        $userRiskLevels = @($definition.UserRiskLevels -split ';' | Where-Object { $_ })
        if ($userRiskLevels) { $conditions.userRiskLevels = $userRiskLevels }

        # Report-only unless the row asks for disabled, and never anything else. The rule this
        # protects is "this module cannot create an ENFORCING policy" - report-only logs without
        # acting, disabled does not even log, and both are safe in a tenant somebody uses. A
        # disabled policy is there because real tenants have them and an inventory script must
        # not count one as active. Anything other than these two values is refused rather than
        # trusted, so a typo in the CSV cannot produce an enabled policy.
        $requestedState = if ($definition.PSObject.Properties.Name -contains 'State' -and $definition.State) {
            $definition.State.Trim()
        } else { 'enabledForReportingButNotEnforced' }

        if ($requestedState -notin @('enabledForReportingButNotEnforced', 'disabled')) {
            $errorArgs = @{
                Message = ("Policy '$($definition.Key)' asks for state '$requestedState'. Only " +
                    "'enabledForReportingButNotEnforced' and 'disabled' are permitted, because this module " +
                    'must never create an enforcing Conditional Access policy. Refusing to create it.')
                ErrorId = 'EntraPolicyStateNotAllowed'
                Category = [System.Management.Automation.ErrorCategory]::InvalidData
                TargetObject = $definition.Key
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        $body = @{
            displayName = $displayName
            state = $requestedState
            conditions = $conditions
        }

        $controls = @($definition.GrantControls -split ';' | Where-Object { $_ })
        if ($controls) {
            $builtIn = @($controls | Where-Object { $_ -ne 'authenticationStrength' })
            $grant = @{
                operator = $definition.GrantOperator
                builtInControls = $builtIn
            }

            if ($controls -contains 'authenticationStrength') {
                if ($null -ne $strengthFailure) {
                    $errorArgs = @{
                        Message = ("Could not read the tenant's authentication strengths, one of which policy " +
                            "'$($definition.Key)' needs, so the policy was not created: " +
                            (Get-TestErrorMessage -ErrorRecord $strengthFailure))
                        ErrorId = 'EntraPolicyStrengthLookupFailed'
                        Category = [System.Management.Automation.ErrorCategory]::ReadError
                        TargetObject = $definition.Key
                        InnerException = $strengthFailure.Exception
                    }
                    $passOn.Add((New-TestErrorRecord @errorArgs))
                    continue
                }

                # The seeded custom strength first, then the built-in of the same intent. The
                # custom one is preferred because it is editable, which is the whole point:
                # widening it weakens every policy referencing it with no policy changing, and
                # a baseline can only catch that if the policy points at an object this module
                # controls. The built-in is the fallback so the policy is still meaningful when
                # the strengths step was skipped.
                $seededStrength = @(Get-EntraSeedData -Name 'EntraAuthenticationStrengths') |
                    Where-Object { $_.Key -eq 'strength-phishres' }
                $strengthName = @(
                    '{0}{1}' -f $marker.Prefix, $seededStrength.DisplayName
                    'Phishing-resistant MFA'
                ) | Where-Object { $strengthsByName.ContainsKey($_) } | Select-Object -First 1

                if ($strengthName) {
                    $grant.authenticationStrength = @{ id = $strengthsByName[$strengthName] }
                    Write-Verbose "Policy '$($definition.Key)' uses authentication strength '$strengthName'"
                } else {
                    # A plain MFA grant in its place would be weaker than the row says.
                    $notFound.Add('a phishing-resistant authentication strength')
                }
            }

            $body.grantControls = $grant
        }

        $sessionSpecs = @($definition.SessionControls -split ';' | Where-Object { $_ })
        if ($sessionSpecs) {
            $session = @{}
            $unknownControls = [System.Collections.Generic.List[string]]::new()
            foreach ($spec in $sessionSpecs) {
                $parts = @($spec.Trim() -split ':')
                $number = 0
                if ($parts[0] -eq 'signInFrequency' -and $parts.Count -eq 3 -and
                    [int]::TryParse($parts[1], [ref]$number) -and $number -gt 0 -and
                    $parts[2] -in 'hours', 'days') {
                    $session.signInFrequency = @{ isEnabled = $true; type = $parts[2]; value = $number }
                } elseif ($parts[0] -eq 'persistentBrowser' -and $parts.Count -eq 2 -and
                    $parts[1] -in 'always', 'never') {
                    $session.persistentBrowser = @{ isEnabled = $true; mode = $parts[1] }
                } else {
                    $unknownControls.Add($spec)
                }
            }
            if ($unknownControls.Count -gt 0) {
                $errorArgs = @{
                    Message = ("Policy '$($definition.Key)' names session control " +
                        "'$($unknownControls -join "', '")', which this module does not know or whose value it " +
                        'cannot use. Refusing to create the policy without it.')
                    ErrorId = 'EntraPolicyControlUnknown'
                    Category = [System.Management.Automation.ErrorCategory]::InvalidData
                    TargetObject = $definition.Key
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }
            if ($session.Count -gt 0) { $body.sessionControls = $session }
        }

        if ($notFound.Count -gt 0) {
            $outcome = ('It was not created, because without that it would mean something else, and a later ' +
                'run would reuse it as it is.')
            if ($WhatIfPreference) { $outcome = 'The policy is created only when all of it exists.' }
            $missingArgs = @{
                ErrorList = $passOn
                Message = ("Policy '$($definition.Key)' names what does not exist: " +
                    "$($notFound -join ', '). $outcome")
                ErrorId = 'EntraPolicyReferenceNotFound'
                TargetObject = $definition.Key
            }
            Add-EntraMissingReference @missingArgs
            # A preview goes on, to say that the policy would be created.
            if (-not $WhatIfPreference) { continue }
        }

        # Conditional Access rejects a body it dislikes with a single generic schema error
        # that names no field, so the body is worth having in a transcript when that happens.
        Write-Verbose "Policy '$($definition.Key)' body: $($body | ConvertTo-Json -Depth 20 -Compress)"

        if (-not $PSCmdlet.ShouldProcess($displayName, 'Create report-only Conditional Access policy')) { continue }

        try {
            # Deliberately not retried. Conditional Access reports every body it dislikes as
            # error 1007 - "object is null or does not match the schema" - naming no field,
            # which is easy to mistake for a transient. It is not: the one time this fired in
            # development the body was genuinely wrong, and retrying only delayed the message
            # by half a minute. The verbose body dump above is what actually diagnoses it.
            $policy = Invoke-EntraRequest -Method POST -Path '/identity/conditionalAccess/policies' -Body $body
        } catch {
            $errorArgs = @{
                Message = "Failed to create Conditional Access policy '${displayName}': $($_.Exception.Message)"
                ErrorId = 'EntraPolicyNotCreated'
                Category = [System.Management.Automation.ErrorCategory]::WriteError
                TargetObject = $definition.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }

        if ($PassThru) {
            [PSCustomObject]@{
                PSTypeName = 'EntraConditionalAccessPolicy'
                Key = $definition.Key
                Id = $policy.id
                DisplayName = $displayName
                State = $policy.state
                IncludeGroups = @($definition.IncludeGroups -split ';' | Where-Object { $_ })
                GrantControls = $controls
                Operator = $definition.GrantOperator
                Purpose = $definition.Purpose
            }
        }

        Write-Verbose "Created report-only policy '$displayName' ($($policy.id))"
    }

    Write-TestProgress -Activity 'Seeding Conditional Access policies' -Completed -ShowProgress:$ShowProgress

    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
