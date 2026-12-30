function New-EntraDirectoryExtension {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates custom directory extension attributes and populates them
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraDirectoryExtension')]
    param(
        [Parameter()]
        [string[]]$ExtensionKey,

        [Parameter()]
        [switch]$SkipValues,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraDirectoryExtensions')
    if ($ExtensionKey) {
        $definitions = @($definitions | Where-Object { $ExtensionKey -contains $_.Key })
        $missing = @($ExtensionKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for extension key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    # What goes wrong for one attribute or object is written at the end, after the result, so that a
    # caller whose error preference is Stop gets the same work done and the same result.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $keepError = {
        param(
            [string]$Message, [string]$ErrorId, [object]$Target, [System.Exception]$Cause,
            [string]$Category = 'WriteError'
        )
        $errorArgs = @{
            Message = $Message
            ErrorId = $ErrorId
            Category = $Category
            TargetObject = $Target
            InnerException = $Cause
        }
        $passOn.Add((New-TestErrorRecord @errorArgs))
    }

    # --- The schema application --------------------------------------------------------
    # Extensions belong to an application, and a dedicated one keeps them together: deleting
    # it removes every attribute and every value at once, which is what makes teardown of a
    # schema change a single operation rather than ten.
    $schemaAppName = '{0}Schema' -f $marker.Prefix
    $listArgs = @{ Type = 'Applications'; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
    try {
        $seededApps = @(Get-EntraSeededObject @listArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $schemaApp = $seededApps | Where-Object { $_.displayName -eq $schemaAppName } | Select-Object -First 1

    if (-not $schemaApp) {
        if (-not $PSCmdlet.ShouldProcess($schemaAppName, 'Create schema application')) { return }

        try {
            $created = Invoke-EntraRequest -Method POST -Path '/applications' -Connection $connection -Body @{
                displayName = $schemaAppName
                signInAudience = 'AzureADMyOrg'
                tags = @($marker.Tag)
                notes = "Owns the seeded directory extension attributes. $($marker.Description)"
            }
            $schemaApp = $created
            Write-Verbose "Created schema application '$schemaAppName' ($($created.id))"

            # Waited for deliberately, and this is not belt and braces. An extension property
            # POSTed against an application that has not finished materialising is *accepted*
            # and then silently discarded: a first run reported eight extensions created and
            # left exactly one behind. Reading the application back until it answers is the
            # only reliable signal that it is ready to own anything.
            $ready = $false
            foreach ($delay in 5, 5, 10, 15, 20) {
                Start-Sleep -Seconds $delay
                try {
                    $requestArgs = @{
                        Method = 'GET'
                        Path = "/applications/$($created.id)"
                        Query = @{ '$select' = 'id' }
                        Connection = $connection
                    }
                    $null = Invoke-EntraRequest @requestArgs
                    $ready = $true
                    break
                } catch {
                    Write-Verbose "Schema application not readable yet: $($_.Exception.Message)"
                }
            }
            if (-not $ready) {
                Write-Warning ("The schema application was created but is not readable yet. Its extension " +
                    "attributes may not all be created; run this command again once the directory has settled.")
            }
        } catch {
            Write-Error "Failed to create the schema application '${schemaAppName}': $($_.Exception.Message)" -ErrorAction Stop
            return
        }

        # The application is there and can own the attributes, whether or not it could be contained.
        try {
            $containmentArgs = @{
                Type = 'Applications'
                ObjectId = @($schemaApp.id)
                What = 'applications'
                Connection = $connection
            }
            Add-EntraSeedContainment @containmentArgs
        } catch {
            $passOn.Add($_)
        }
    } else {
        Write-Verbose "Reusing schema application '$schemaAppName' ($($schemaApp.id))"
    }

    # Checked on every run, not only when the application is created. An environment seeded
    # before this requirement was understood has the application and the definitions but no
    # service principal, and therefore attributes that can never be written to. Adding one
    # afterwards fixes it in place rather than requiring a rebuild.
    # A look that failed does not say that there is none, so nothing is created after it.
    $needsPrincipal = $false
    try {
        $requestArgs = @{
            Method = 'GET'
            Path = '/servicePrincipals'
            Connection = $connection
            Paginate = $true
            ConsistencyLevel = $true
            Query = @{ '$filter' = "appId eq '$($schemaApp.appId)'"; '$select' = 'id' }
        }
        $needsPrincipal = @(Invoke-EntraRequest @requestArgs).Count -eq 0
    } catch {
        $message = ("Could not look for the schema application's service principal, so none was created: " +
            "$(Get-TestErrorMessage -ErrorRecord $_). " +
            'Extension attributes cannot be written to until one exists.')
        & $keepError $message 'EntraExtensionPrincipalLookupFailed' $schemaAppName $_.Exception 'ReadError'
    }

    if ($needsPrincipal) {
        if ($PSCmdlet.ShouldProcess($schemaAppName, 'Create the service principal its extensions require')) {
            try {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/servicePrincipals'
                    Connection = $connection
                    RetryOnNotFound = $true
                    RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                    Body = @{
                        appId = $schemaApp.appId
                        tags = @($marker.Tag)
                    }
                }
                $principal = Invoke-EntraRequest @requestArgs
                Write-Verbose "Created the schema application's service principal ($($principal.id))"
                # Provisioning the attributes behind it is not instant once the principal
                # appears, so the availability poll below does the actual waiting.
                Start-Sleep -Seconds 15
            } catch {
                $message = ("Could not create the schema application's service principal: " +
                    "$(Get-TestErrorMessage -ErrorRecord $_). " +
                    'Extension attributes cannot be written to until one exists.')
                & $keepError $message 'EntraExtensionPrincipalNotCreated' $schemaAppName $_.Exception
            }
        }
    }

    # The namespaced property name is built from the appId with its dashes removed. Graph
    # returns it on create, but it is derived here too so the mapping is available for objects
    # created in an earlier run.
    $appIdCompact = ($schemaApp.appId -replace '-', '')

    # --- The attributes ----------------------------------------------------------------
    $created = [System.Collections.Generic.List[object]]::new()
    $existing = @()
    try {
        $existing = @(Get-EntraExtensionProperty -ApplicationId $schemaApp.id -Connection $connection)
    } catch {
        Write-Verbose "Could not list existing extension properties: $($_.Exception.Message)"
    }

    # Sends one creation and gives the id of the property. There is none when Graph answers that the
    # property exists: the copy of the directory that answered can hold one the listing did not show.
    # Only the owner of the application may write it with the permission of the service app, and a copy
    # of the directory can take this run's application for somebody else's, as it does for the service
    # principal. That refusal is asked for again. It can also be the truth: a reused application may
    # belong to another identity. The lag is one of the application and not of the attribute, so once an
    # attribute was refused to the last attempt the others are sent once each, until one is accepted.
    $owner = @{ IsRefused = $false }
    $createProperty = {
        param($Definition)
        $requestArgs = @{
            Method = 'POST'
            Connection = $connection
            RetryOnNotFound = $true
            Path = "/applications/$($schemaApp.id)/extensionProperties"
            Body = @{
                name = $Definition.Name
                dataType = $Definition.DataType
                targetObjects = @($Definition.TargetObject)
            }
        }
        if (-not $owner.IsRefused) { $requestArgs['RetryOnErrorMatch'] = $script:EntraOwnerRaceMatch }
        try {
            (Invoke-EntraRequest @requestArgs).id
            $owner.IsRefused = $false
        } catch {
            if ($_.Exception.Message -match $script:EntraOwnerRaceMatch) { $owner.IsRefused = $true }
            # Measured: for a name that exists Graph answers 409 with the code
            # Request_MultipleObjectsWithSameKeyValue.
            if ([int]$_.Exception.Data['EntraStatusCode'] -ne 409) { throw }
            Write-Verbose "Extension '$($Definition.Name)' already exists in the directory"
        }
    }

    $createdAny = $false
    $index = 0
    foreach ($definition in $definitions) {
        $index++
        $propertyName = 'extension_{0}_{1}' -f $appIdCompact, $definition.Name

        $progressArgs = @{
            Activity = 'Seeding directory extensions'
            Status = $definition.Name
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $definitions.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        $already = $existing | Where-Object { $_.name -eq $propertyName } | Select-Object -First 1
        if ($already) {
            Write-Verbose "Extension '$($definition.Name)' already exists"
            $created.Add([PSCustomObject]@{
                    PSTypeName = 'EntraDirectoryExtension'
                    Key = $definition.Key
                    Id = $already.id
                    Name = $definition.Name
                    PropertyName = $propertyName
                    DataType = $definition.DataType
                    TargetObject = $definition.TargetObject
                    Purpose = $definition.Purpose
                })
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($definition.Name, "Create $($definition.DataType) extension on $($definition.TargetObject)")) { continue }

        $propertyId = $null
        try {
            $propertyId = & $createProperty $definition
        } catch {
            $message = "Failed to create extension '$($definition.Name)': $($_.Exception.Message)"
            & $keepError $message 'EntraExtensionNotCreated' $definition.Name $_.Exception
            continue
        }

        $createdAny = $true
        $created.Add([PSCustomObject]@{
                PSTypeName = 'EntraDirectoryExtension'
                Key = $definition.Key
                Id = $propertyId
                Name = $definition.Name
                PropertyName = $propertyName
                DataType = $definition.DataType
                TargetObject = $definition.TargetObject
                Purpose = $definition.Purpose
            })

        Write-Verbose "Created extension '$propertyName'"
    }

    # --- Create again what the directory did not keep ----------------------------------
    # A 201 is not proof. Two creations sent within seconds of each other can be taken by two copies of
    # the directory, and when the copies are brought together one overwrites the list of the other.
    # Measured on a tenant: of ten created in a row one to five were left, and the lost ones never came
    # back, neither in a listing nor by their own id. Pauses of five seconds between them still lost
    # two to five. So the directory is given the time to settle, and what is gone is created again.
    # Every round keeps at least one more, so there are as many rounds as attributes at most.
    if ($createdAny -and -not $WhatIfPreference) {
        $lost = @()
        $live = $null
        # By property name: what was declined, the last failure of what was refused, and what is not
        # sent again. A refusal for want of a right does not change by asking again. Any other failure
        # can, because Graph took the same request a moment ago, and so can the one about the owner.
        $isDeclined = @{}
        $refusal = @{}
        $isGivenUp = @{}
        foreach ($round in 0..$created.Count) {
            try {
                $listArgs = @{ ApplicationId = $schemaApp.id; Connection = $connection; Settled = $true }
                $listed = @(Get-EntraExtensionProperty @listArgs)
            } catch {
                Write-Warning "Could not confirm which extension properties exist: $($_.Exception.Message)"
                $live = $null
                break
            }
            $live = @{}
            foreach ($property in $listed) {
                $live[$property.name] = $property
                # It exists after all, so an answer from before is no longer true of it.
                $refusal.Remove($property.name)
                $isDeclined.Remove($property.name)
            }

            $lost = @($created | Where-Object { -not $live.ContainsKey($_.PropertyName) })
            if ($lost.Count -eq 0) {
                Write-Verbose "All $($created.Count) extension(s) confirmed present"
                break
            }
            $toCreate = @($lost | Where-Object { -not $isGivenUp.ContainsKey($_.PropertyName) })
            if ($toCreate.Count -eq 0 -or $round -eq $created.Count) { break }

            Write-Verbose ("The directory did not keep $($lost.Count) extension(s); creating " +
                "$($toCreate.Count) again (round $($round + 1))")
            foreach ($missingExtension in $toCreate) {
                $propertyName = $missingExtension.PropertyName
                $definition = $definitions | Where-Object { $_.Key -eq $missingExtension.Key } | Select-Object -First 1
                $again = "Create $($definition.DataType) extension on $($definition.TargetObject) again"
                if (-not $PSCmdlet.ShouldProcess($definition.Name, $again)) {
                    $isDeclined[$propertyName] = $true
                    $isGivenUp[$propertyName] = $true
                    continue
                }
                $refusal.Remove($propertyName)
                try {
                    $missingExtension.Id = & $createProperty $definition
                } catch {
                    Write-Verbose "Recreating '$($definition.Name)' failed: $($_.Exception.Message)"
                    $refusal[$propertyName] = $_
                    $status = [int]$_.Exception.Data['EntraStatusCode']
                    $isOwnerRace = $_.Exception.Message -match $script:EntraOwnerRaceMatch
                    if ($status -in 401, 403 -and -not $isOwnerRace) { $isGivenUp[$propertyName] = $true }
                }
            }
            if (@($toCreate | Where-Object { -not $isGivenUp.ContainsKey($_.PropertyName) }).Count -eq 0) { break }
        }

        if ($null -ne $live) {
            foreach ($extension in $created) {
                $kept = $live[$extension.PropertyName]
                if ($null -ne $kept) { $extension.Id = $kept.id }
            }
        }
        if ($null -eq $live) {
            # The last listing failed, so what was created may be there and stays in. What was refused
            # or declined since the listing before is known not to be, whatever the last one would say.
            $lost = @($created | Where-Object {
                    $refusal.ContainsKey($_.PropertyName) -or $isDeclined.ContainsKey($_.PropertyName)
                })
        }
        if ($lost.Count -gt 0) {
            # Left out of the values below: one attribute that does not exist fails the whole
            # request, and so costs an object all its values.
            foreach ($item in @($lost | Where-Object { $refusal.ContainsKey($_.PropertyName) })) {
                $record = $refusal[$item.PropertyName]
                $message = ("The directory did not keep extension '$($item.Name)', and it could not be created " +
                    "again: $($record.Exception.Message)")
                & $keepError $message 'EntraExtensionNotCreated' $item.Name $record.Exception
            }
            $declinedItems = @($lost | Where-Object { $isDeclined.ContainsKey($_.PropertyName) })
            if ($declinedItems.Count -gt 0) {
                # The caller's own answer, so it is said and is not an error.
                Write-Warning ("$($declinedItems.Count) extension attribute(s) do not exist, because the " +
                    'directory did not keep them and creating them again was declined: ' +
                    "$($declinedItems.Name -join ', ').")
            }
            $notKept = @($lost | Where-Object {
                    -not $refusal.ContainsKey($_.PropertyName) -and -not $isDeclined.ContainsKey($_.PropertyName)
                })
            if ($notKept.Count -gt 0) {
                $lostNames = $notKept.Name -join ', '
                $message = ("$($notKept.Count) extension attribute(s) do not exist, although Graph answered " +
                    "their creation with success: $lostNames. Run New-EntraDirectoryExtension again; it " +
                    'creates what is missing.')
                & $keepError $message 'EntraExtensionNotKept' $lostNames $null
            }
            $absentNames = @($lost.PropertyName)
            $surviving = @($created | Where-Object { $absentNames -notcontains $_.PropertyName })
            $created.Clear()
            foreach ($item in $surviving) { $created.Add($item) }
        }
    }

    # --- Wait for the attributes to become usable --------------------------------------
    # Existing on the application and being writable on a user are two different states, and
    # the gap between them is minutes rather than seconds. Until an attribute appears in
    # getAvailableExtensionProperties, every PATCH naming it is rejected with "The following
    # extension properties are not available", which reads like the attribute is missing
    # rather than like it is still being provisioned.
    #
    # That endpoint is the authoritative answer, so it is polled rather than the application's
    # own list, which reports the attribute as present long before it can be used.
    #
    # One question covers the values write and this wait, which exists only to serve it, so
    # declining at -WhatIf or -Confirm skips both. An extension found already present reaches
    # this point without having been asked about, so the write cannot rely on that question.
    $writeValues = $false
    if (-not $SkipValues -and $created.Count -gt 0) {
        $valuesTarget = "$($created.Count) extension attribute(s) on the seeded users, groups and devices"
        $writeValues = $PSCmdlet.ShouldProcess($valuesTarget, 'Write directory extension values')
    }

    if ($writeValues) {
        # One answer that names an attribute is not enough. Seen on a tenant: the endpoint listed all of
        # them, and for more than 30 seconds the writes were still refused for one, so an answer can
        # come from a copy of the directory that is ahead of the one that takes the write. An
        # attribute counts once this many answers in a row have named it.
        $wantedAnswers = 3
        $answersInRow = @{}
        foreach ($extension in $created) { $answersInRow[$extension.PropertyName] = 0 }
        foreach ($delay in 0, 5, 5, 10, 15, 20, 30, 30, 45) {
            if ($delay -gt 0) { Start-Sleep -Seconds $delay }
            try {
                $requestArgs = @{
                    Method = 'POST'
                    Connection = $connection
                    Path = '/directoryObjects/getAvailableExtensionProperties'
                    Body = @{ isSyncedFromOnPremises = $false }
                }
                $available = Invoke-EntraRequest @requestArgs
                $availableNames = @($available.value | ForEach-Object { $_.name })
                foreach ($name in @($answersInRow.Keys)) {
                    $isNamed = $availableNames -contains $name
                    $answersInRow[$name] = if ($isNamed) { $answersInRow[$name] + 1 } else { 0 }
                }
            } catch {
                Write-Verbose "Could not read available extension properties: $($_.Exception.Message)"
            }

            $waiting = @($created | Where-Object { $answersInRow[$_.PropertyName] -lt $wantedAnswers })
            if ($waiting.Count -eq 0) {
                Write-Verbose "All $($created.Count) extension(s) are available for use"
                break
            }

            Write-Verbose "$($waiting.Count) extension(s) not yet available in $wantedAnswers answers in a row"
        }

        $unusable = @($created | Where-Object { $answersInRow[$_.PropertyName] -lt $wantedAnswers })
        if ($unusable.Count -gt 0) {
            # An error, because the seed then lacks these values on every object, and a warning left the
            # step reported as completed.
            $unusableNames = $unusable.Name -join ', '
            $message = ("$($unusable.Count) extension attribute(s) exist but are not yet available to write to: " +
                "$unusableNames. No object has a value for them. The definitions are correct and Entra is " +
                'still provisioning them. Run New-EntraDirectoryExtension again in a few minutes; it writes ' +
                'the same values to the same objects.')
            & $keepError $message 'EntraExtensionNotAvailable' $unusableNames $null

            # Excluded from this pass rather than attempted. One unavailable attribute in a
            # PATCH body fails the whole request, so leaving it in would cost the values of
            # every attribute that IS ready, on every object.
            $ready = @($created | Where-Object { $answersInRow[$_.PropertyName] -ge $wantedAnswers })
            $created.Clear()
            foreach ($item in $ready) { $created.Add($item) }
        }
    }

    # --- Values ------------------------------------------------------------------------
    if ($writeValues -and $created.Count -gt 0) {
        $requests = [System.Collections.Generic.List[object]]::new()

        foreach ($target in 'User', 'Group', 'Device') {
            $applicable = @($created | Where-Object { $_.TargetObject -eq $target })
            if ($applicable.Count -eq 0) { continue }

            $type = switch ($target) { 'User' { 'Users' } 'Group' { 'Groups' } 'Device' { 'Devices' } }
            $typeArgs = @{ Type = $type; SkipDeleted = $true; Connection = $connection; ErrorAction = 'Stop' }
            try {
                $found = @(Get-EntraSeededObject @typeArgs)
            } catch {
                # The other types still get their values, and the errors kept so far are still written.
                $message = "No seeded $($target.ToLower()) received extension values: $($_.Exception.Message)"
                & $keepError $message 'EntraExtensionValuesNotWritten' $type $_.Exception
                continue
            }

            # The number of an object is part of its values, and it is the object's row in the seed data.
            # A place in the listing would not do: the listing has another order in every process of
            # PowerShell 7, and also in a fixed order one guest who was let in later gave a new number to
            # everybody after them.
            $rowNames = if ($target -eq 'User') {
                @((Get-EntraSeedData -Name EntraUsers).Key) + @((Get-EntraSeedData -Name EntraGuestUsers).Key)
            } else {
                @((Get-EntraSeedData -Name "Entra$type").DisplayName)
            }
            $rowNumber = [System.Collections.Generic.Dictionary[string, int]]::new(
                [System.StringComparer]::OrdinalIgnoreCase)
            foreach ($rowName in $rowNames) { $rowNumber[$rowName] = $rowNumber.Count + 1 }

            $objects = @($found | Sort-Object -Property id)
            $numberById = @{}
            foreach ($object in $objects) {
                $rowName = if ($target -eq 'User') {
                    ConvertFrom-EntraSeedUpn -UserPrincipalName $object.userPrincipalName -Prefix $marker.Prefix
                } else {
                    "$($object.displayName)" -replace ('^' + [regex]::Escape($marker.Prefix)), ''
                }
                $number = 0
                if (-not $rowNumber.TryGetValue($rowName, [ref]$number)) {
                    # An object of another version's data comes after every row of this one.
                    $rowNumber["id $($object.id)"] = $rowNumber.Count + 1
                    $number = $rowNumber.Count
                }
                $numberById[$object.id] = $number
            }

            if ($target -eq 'Device') {
                # Windows only, and this is Entra's rule rather than a choice. Verified live:
                # a PATCH against a non-Windows device object is refused with "Properties
                # other than AccountEnabled and ExtensionAttribute1..15 can be modified only
                # on windows devices", so a directory extension is unwritable on the macOS,
                # iOS and Android devices this module seeds. They are filtered out here rather
                # than left to fail, because a failure per device would bury the real errors.
                $all = $objects.Count
                $objects = @($objects | Where-Object { $_.operatingSystem -eq 'Windows' })
                if ($all -ne $objects.Count) {
                    Write-Verbose ("Skipping extension values on $($all - $objects.Count) non-Windows device(s); " +
                        'Entra permits them only on Windows device objects.')
                }
            }

            if ($objects.Count -eq 0) { continue }

            # Core-only attributes go on the first few rows; the ones marked 'all' go
            # everywhere, so a query for them returns a realistic population rather than one row.
            foreach ($object in $objects) {
                $objectIndex = $numberById[$object.id]
                $body = @{}

                foreach ($extension in $applicable) {
                    $definition = $definitions | Where-Object { $_.Key -eq $extension.Key } | Select-Object -First 1
                    $isPastCore = $objectIndex -gt $script:EntraCoreExtensionUserCount
                    if ($definition.AppliesTo -eq 'core' -and $isPastCore) { continue }

                    $body[$extension.PropertyName] = switch ($definition.DataType) {
                        'Boolean' { ($objectIndex % 3) -eq 0 }
                        # Deliberately zero on some objects: zero is falsy, and a script using
                        # if ($value) drops it without noticing.
                        'Integer' { ($objectIndex % 4) * 25 }
                        'LargeInteger' { [int64]$definition.SampleValue }
                        'DateTime' { $definition.SampleValue }
                        'Binary' { [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes("$($marker.Tag):$objectIndex")) }
                        default {
                            ($definition.SampleValue -replace '\{Tag\}', $marker.Tag) -replace '\{Index\}', $objectIndex
                        }
                    }
                }

                if ($body.Count -eq 0) { continue }

                $requests.Add([PSCustomObject]@{
                        Reference = $object.id
                        Method = 'PATCH'
                        Url = "/$($type.ToLower())/$($object.id)"
                        Body = $body
                    })
            }
        }

        if ($requests.Count -gt 0) {
            Write-Verbose "Writing extension values to $($requests.Count) object(s)"

            # A just-created extension is not immediately usable. Verified live: the PATCH is
            # rejected with "The following extension properties are not available" for a few
            # seconds after the definition is created, which reads like the attribute does not
            # exist rather than like a replication delay.
            $batchArgs = @{
                Request = $requests.ToArray()
                Connection = $connection
                RetryOnNotFound = $true
                RetryOnErrorMatch = 'extension properties are not available'
                Activity = 'Writing extension values'
                ShowProgress = $ShowProgress
            }
            $results = @()
            try {
                $results = @(Invoke-EntraBatch @batchArgs)
            } catch {
                $message = "The extension values could not be written: $($_.Exception.Message)"
                & $keepError $message 'EntraExtensionValuesNotWritten' $schemaAppName $_.Exception
            }

            $failed = @($results | Where-Object { -not $_.Success })
            if ($failed.Count -gt 0) {
                $message = ("$($failed.Count) object(s) did not receive their extension values. " +
                    "First error: $($failed[0].Error)")
                & $keepError $message 'EntraExtensionValuesNotWritten' $failed[0].Reference $null
            }
        }
    }

    Write-TestProgress -Activity 'Seeding directory extensions' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) { $created.ToArray() }

    foreach ($record in $passOn) {
        $PSCmdlet.WriteError($record)
    }
}
