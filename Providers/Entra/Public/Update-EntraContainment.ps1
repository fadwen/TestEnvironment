function Update-EntraContainment {
    <#
    .SYNOPSIS
        Places any seeded object that is not in its administrative unit

    .DESCRIPTION
        Reconciles what the containers hold against what the tenant actually contains, and
        fixes the difference.

        This exists because placement is the one part of seeding that can fail without
        anything else being wrong. The references are added seconds after the objects are
        created, so they lose races with replication, and a batch that exhausts its retries
        leaves objects that exist, work, and are simply not in their container. Nothing looks
        broken until teardown falls back to matching on names.

        Running it is cheap and idempotent: objects already in their unit are recognised and
        skipped, so it is safe to run repeatedly and safe to run against an environment that
        is already correct.

        It reconciles in one direction only. An object in a unit that this module cannot
        otherwise account for is reported and left alone, never removed - the unit is a
        container this module created, but membership of it is not proof that this module
        should be managing what somebody else put in it.

        A type whose objects or whose unit cannot be read, whose unit does not exist, or whose placement
        ends in an error, is named in an error and has no row in the summary, and the other types are
        still placed. Under -WhatIf a unit that does not exist is a warning. A type without seeded
        objects needs no unit. Every error is written once that work and the summary are done, also
        under -ErrorAction Stop. A refused listing of the administrative units ends the command
        before anything is placed.

    .PARAMETER ObjectType
        Which classes to reconcile. Defaults to all four that can belong to a unit.

    .PARAMETER ShowProgress
        Draws a progress bar

    .PARAMETER PassThru
        Returns a summary for each type that has seeded objects and could be read and placed. Under
        -ErrorAction Stop, a pipeline or -OutVariable has it before the first error ends the command,
        while a variable assigned from the call is not assigned

    .INPUTS
        None.

    .OUTPUTS
        EntraContainmentResult[] when -PassThru is supplied

    .EXAMPLE
        Update-EntraContainment

        DESCRIPTION: Places anything that was created but not contained
        OUTPUT: None
        USE CASE: The last step of New-EntraEnvironment, and after any partial seed

    .EXAMPLE
        Update-EntraContainment -PassThru | Format-Table

        DESCRIPTION: Reports how many of each type were already contained and how many were added
        OUTPUT: One row for each type that has seeded objects and could be read and placed
        USE CASE: Confirming teardown will be able to use the strong ownership route

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraContainmentResult')]
    param(
        [Parameter()]
        [ValidateSet('Users', 'Groups', 'Devices', 'Applications')]
        [string[]]$ObjectType = @('Users', 'Groups', 'Devices', 'Applications'),

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    # The Graph type name behind each class, needed for the typed member query.
    $graphType = @{
        Users = 'user'
        Groups = 'group'
        Devices = 'device'
        Applications = 'application'
    }

    try {
        $unitArgs = @{ Type = 'AdministrativeUnits'; SkipDeleted = $true; Connection = $connection }
        $units = @(Get-EntraSeededObject @unitArgs -ErrorAction Stop)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # Written once the result is out, so that a caller whose error preference is Stop has every type
    # reconciled and gets the summary.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $keepError = {
        param([string]$Message, [string]$ErrorId, [object]$Target, [System.Exception]$Cause, [string]$Category)
        $errorArgs = @{
            Message = $Message
            ErrorId = $ErrorId
            Category = $Category
            TargetObject = $Target
            InnerException = $Cause
        }
        $passOn.Add((New-TestErrorRecord @errorArgs))
    }
    $results = [System.Collections.Generic.List[object]]::new()
    $unplacedTypes = [System.Collections.Generic.List[string]]::new()
    $index = 0

    foreach ($type in $ObjectType) {
        $index++
        $progressArgs = @{
            Activity = 'Reconciling containment'
            Status = $type
            PercentComplete = ([int](100 * $index / $ObjectType.Count))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        $unitName = '{0}{1}' -f $marker.Prefix, $type
        # Everything the module can account for, by either route.
        try {
            $seeded = @(Get-EntraSeededObject -Type $type -SkipDeleted -Connection $connection -ErrorAction Stop)
        } catch {
            $message = "Could not read the seeded ${type}, so none was placed: $($_.Exception.Message)"
            & $keepError $message 'EntraContainmentReadFailed' $type $_.Exception 'ReadError'
            continue
        }
        if ($seeded.Count -eq 0) { continue }

        $unit = $units | Where-Object { $_.displayName -eq $unitName } | Select-Object -First 1
        if (-not $unit) {
            # Each step only warns that it could not place its objects, because this one comes after them.
            $missingArgs = @{
                ErrorList = $passOn
                Message = ("No seeded administrative unit called '$unitName' exists, so the $($seeded.Count) " +
                    "seeded $type are not contained. Run New-EntraAdministrativeUnit first.")
                ErrorId = 'EntraContainmentUnitNotFound'
                TargetObject = $unitName
            }
            Add-EntraMissingReference @missingArgs
            continue
        }

        $contained = @{}
        try {
            $requestArgs = @{
                Method = 'GET'
                Connection = $connection
                Paginate = $true
                Path = "/directory/administrativeUnits/$($unit.id)/members/microsoft.graph.$($graphType[$type])"
                Query = @{ '$select' = 'id' }
            }
            foreach ($member in (Invoke-EntraRequest @requestArgs)) {
                $contained[$member.id] = $true
            }
        } catch {
            $message = "Could not read the members of '$unitName': $($_.Exception.Message)"
            & $keepError $message 'EntraContainmentReadFailed' $unitName $_.Exception 'ReadError'
            continue
        }

        $missing = @($seeded | Where-Object { -not $contained.ContainsKey($_.id) })

        $added = 0
        if ($missing.Count -gt 0) {
            if ($PSCmdlet.ShouldProcess($unitName, "Place $($missing.Count) $type")) {
                $memberArgs = @{
                    UnitId = $unit.id
                    UnitName = $unitName
                    ObjectId = @($missing.id)
                    # Asked just above; Add-EntraUnitMember would otherwise ask the same again.
                    Confirm = $false
                    Connection = $connection
                    Activity = "Placing $type in $unitName"
                    ShowProgress = $ShowProgress
                }
                try {
                    $added = Add-EntraUnitMember @memberArgs
                } catch {
                    $message = "Could not place $type in '$unitName': $($_.Exception.Message)"
                    & $keepError $message 'EntraContainmentPlacementFailed' $unitName $_.Exception 'WriteError'
                    continue
                }

                # Judged only here, where the placement was attempted. Under -WhatIf or a
                # declined -Confirm nothing was tried, so nothing failed.
                if ($added -lt $missing.Count) { $unplacedTypes.Add($type) }
            }
        }

        Write-Verbose "$type : $($seeded.Count) seeded, $($contained.Count) already contained, $($missing.Count) missing, $added placed"

        $results.Add([PSCustomObject]@{
                PSTypeName = 'EntraContainmentResult'
                ObjectType = $type
                AdministrativeUnit = $unitName
                Seeded = $seeded.Count
                AlreadyContained = $contained.Count
                Missing = $missing.Count
                Placed = $added
            })
    }

    Write-TestProgress -Activity 'Reconciling containment' -Completed -ShowProgress:$ShowProgress

    if ($unplacedTypes.Count -gt 0) {
        $message = ('Some objects could not be placed in their administrative unit. They remain identifiable ' +
            'by the name prefix, so teardown will still find them, but by the weaker route. Run this again once ' +
            'the directory has settled.')
        & $keepError $message 'EntraContainmentIncomplete' $unplacedTypes.ToArray() $null 'WriteError'
    }

    if ($PassThru) { $results.ToArray() }

    foreach ($record in $passOn) { $PSCmdlet.WriteError($record) }
}
