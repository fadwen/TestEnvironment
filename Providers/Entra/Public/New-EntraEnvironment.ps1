function New-EntraEnvironment {
    <#
    .SYNOPSIS
        Seeds the complete test environment, in the only order that works

    .DESCRIPTION
        Runs the fourteen seeding steps in dependency order. Each one also runs standalone, and
        the order here is not a preference - every step depends on the one before it:

        1. Administrative units - the containers everything else is placed in, so they have to
           exist before there is anything to place. Skipping this step is possible, and the
           objects then go into the units of an earlier run. A tenant without units needs
           Containment skipped too, because an object without its unit is an error of that step,
           and RoleEligibilities where the tenant has Entra ID P2 or Governance, or the one
           eligibility that is scoped to a unit is refused. The objects still carry the name
           prefix, but teardown then has only the weaker route to find them by.
        2. Users - everything else references them
        3. Groups - membership needs the users to exist, and nesting needs earlier groups
        4. Guest users - the external identities, which join groups rather than being listed
           by them, so they follow the groups instead of travelling with the other users
        5. Licences - assigned to a group and to users, so both must exist first
        6. Devices - registered owners are users
        7. Applications - assignments name both users and groups
        8. Directory extensions - attributes on a schema application of their own, targeting
           users, groups and devices, which all exist by now
        9. Custom directory roles - definitions only, assigned to nobody
        10. Role eligibilities - eligible schedules over those definitions, naming seeded
           principals and scoped to seeded units. Needs Entra ID P2 or Entra ID Governance
        11. Named locations - referenced by the policies below
        12. Authentication strengths - referenced by the policies below
        13. Conditional Access policies - scoped to groups, conditioned on locations. Needs
           Entra ID P1
        14. Containment - places anything a replication race left outside its unit

        The two licence-gated steps are decided once, from the licences the connect read. A
        tenant without P1 skips the policies, one without P2 or Governance skips the eligibilities,
        each with one message naming the licence, rather than nine policy refusals and three
        eligibility warnings that each say the same thing in Graph's words. A tenant whose licences could not
        be read gets every step, and -IncludeUnlicensed attempts them regardless.

        This creates roughly 500 objects. Everything that can be sent
        through Graph's $batch endpoint is, in chunks of twenty, which is the difference
        between a run of a few minutes and a run of well over an hour.

        A failing step does not stop the run. Steps are isolated because the common failure
        is a permission the app does not hold for one object type, and abandoning the whole
        environment over it would leave a half-seeded tenant that is harder to clean up than
        a complete one. A step has failed when it threw or when it wrote an error, such as one
        object Graph refused, and the closing warning names it. A step that threw keeps the
        objects and the errors it wrote before it did. Every error, the one a step threw
        included, is passed on once every step has run, so -ErrorAction Stop ends the command
        then rather than partway through the tenant. With -PassThru the result is written before
        those errors, so a command further down the pipeline receives it even when
        -ErrorAction Stop then ends this one. A variable assigned from the call is not assigned
        in that case, because the statement that assigns it is the one the error ends: it keeps
        whatever it held before, which in a retry loop is the result of the previous run. To stop
        and still have the result, name a variable with -OutVariable, which is filled before the
        error ends the command, or pipe the call to the command that reads it. -ErrorAction
        Continue gives the result and the errors both and does not stop. A warning, such as a
        tenant without a free licence or a directory that has not settled yet, does not fail a
        step.

        Re-running over an existing environment is safe but not a no-op. Administrative units,
        users, groups, devices, guest users, applications, directory extensions, custom roles,
        role eligibilities, named locations, authentication strengths and Conditional Access
        policies are looked for first, and the ones that exist are returned rather than
        created again. A user that exists is given the seed tag, the manager and the place in
        its administrative unit again. A userPrincipalName held by a user that Entra does not
        list is an error, and that user is not seeded: it was most likely created or deleted a
        moment ago, so wait a few minutes and run again. Memberships, owners, assignments and a
        group licence that already exist are recognised and skipped quietly.
        To rebuild cleanly, tear down first with -PurgeRecycleBin, because a soft-deleted group
        keeps its name reserved for thirty days and the re-seed will collide with it. Then wait half
        a minute: a login is not free at once, and for some seconds no read shows that an object was
        deleted. What Entra still lists after that, or what this session deleted, is not reused.

    .PARAMETER Skip
        Steps to leave out, by the names of the steps in the order in which they run.
        Remove-EntraEnvironment's -Keep takes the same names, apart from GuestUsers,
        DirectoryExtensions and Containment, which its teardown has no layer for.
        A step that names objects of a skipped one uses those that an earlier run made. Where there
        are none it writes an error and counts as failed, because what it made is not what the data
        describes.

    .PARAMETER IncludeUnlicensed
        Attempt the Conditional Access and role eligibility steps even when the licences the
        connect read say the tenant cannot hold them

    .PARAMETER SkuPartNumber
        Which SKU the licensing step should assign. Defaults to an automatically chosen one
        with free units.

    .PARAMETER ShowProgress
        Draws a progress bar

    .PARAMETER PassThru
        Returns a summary of each step. Status is Completed, Failed or Skipped, and Errors holds
        every error a failed step wrote or threw, with Error the first of them and ErrorId the ids of
        all of them in the same order. A step's Count
        is the number of objects it wrote: the objects it found already present as well as those
        it created, so a re-run over a seeded tenant reports the same counts as the first run.

    .INPUTS
        None.

    .OUTPUTS
        EntraEnvironmentResult when -PassThru is supplied

    .EXAMPLE
        New-EntraEnvironment -WhatIf

        DESCRIPTION: Lists every object that would be created, and creates nothing
        OUTPUT: One What if line per object
        USE CASE: Always worth running first against a tenant that is in real use

    .EXAMPLE
        New-EntraEnvironment -ShowProgress -PassThru

        DESCRIPTION: Seeds the full environment with a progress bar
        OUTPUT: The summary, including per-step counts and any failures
        USE CASE: The normal path

    .EXAMPLE
        New-EntraEnvironment -Skip ConditionalAccessPolicies, NamedLocations

        DESCRIPTION: Seeds the directory and access layers but no policy objects
        OUTPUT: None
        USE CASE: A tenant where the app holds no Conditional Access write permission

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraEnvironmentResult')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'The orchestrator creates nothing itself. Every object is created by a step function that calls ShouldProcess for it, and -WhatIf propagates to them through the common parameters, so calling ShouldProcess again here would only add a second prompt per object.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'SkuPartNumber',
        Justification = 'Used inside the Licenses step scriptblock, which the analyzer does not follow.')]
    param(
        [Parameter()]
        # In the order in which the steps run, which Repair-TestEnvironment reads from here.
        [ValidateSet('AdministrativeUnits', 'Users', 'Groups', 'GuestUsers', 'Licenses', 'Devices', 'Applications',
            'DirectoryExtensions', 'DirectoryRoles', 'RoleEligibilities', 'NamedLocations',
            'AuthenticationStrengths', 'ConditionalAccessPolicies', 'Containment')]
        [string[]]$Skip,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$SkuPartNumber,

        [Parameter()]
        [switch]$IncludeUnlicensed,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    Write-Verbose ("Seeding into tenant '$($connection.TenantName)' ($($connection.TenantId)) " +
        "under prefix '$($marker.Prefix)' on '$($marker.UpnSuffix)'")

    # Every step is called with these. -ErrorAction Continue is what lets a step be judged: a
    # step reports an object it could not write as a non-terminating error and goes on with the
    # rest, and under Continue those errors reach the stream whatever the caller passed, so the
    # caller's -ErrorAction can neither hide them from the count nor end the run partway.
    $stepArgs = @{
        PassThru = $true
        ShowProgress = $ShowProgress
        ErrorAction = 'Continue'
    }

    # Named rather than positional so that reordering them is a deliberate edit rather than a
    # diff that looks like a reformat.
    $steps = @(
        [PSCustomObject]@{ Name = 'AdministrativeUnits'; Action = { New-EntraAdministrativeUnit @stepArgs } }
        [PSCustomObject]@{ Name = 'Users'; Action = { New-EntraUser @stepArgs } }
        [PSCustomObject]@{ Name = 'Groups'; Action = { New-EntraGroup @stepArgs } }
        # After the groups, because three of the four external identities are placed in one and
        # the group has to exist to be joined. This is the only step that runs out of the order
        # its object type would suggest: guests are users, but they join groups rather than
        # being listed by them, so they cannot go with the rest of the users.
        [PSCustomObject]@{ Name = 'GuestUsers'; Action = { New-EntraGuestUser @stepArgs } }
        [PSCustomObject]@{ Name = 'Licenses'; Action = {
                if ($SkuPartNumber) {
                    Set-EntraLicense -SkuPartNumber $SkuPartNumber @stepArgs
                } else {
                    Set-EntraLicense @stepArgs
                }
            }
        }
        [PSCustomObject]@{ Name = 'Devices'; Action = { New-EntraDevice @stepArgs } }
        [PSCustomObject]@{ Name = 'Applications'; Action = { New-EntraApplication @stepArgs } }
        # After the applications, because the extension attributes are owned by an application
        # this step creates, and it places that application in the same unit as the others.
        [PSCustomObject]@{ Name = 'DirectoryExtensions'; Action = { New-EntraDirectoryExtension @stepArgs } }
        [PSCustomObject]@{ Name = 'DirectoryRoles'; Action = { New-EntraDirectoryRole @stepArgs } }
        # After the roles it makes principals eligible for, and after the groups and units it
        # names as principal and scope. Eligible only, never active - see the function's help.
        # This is the one step that needs Entra ID P2 or Entra ID Governance. A tenant known to have
        # neither skips it below. One whose licences could not be read runs it, and it warns.
        [PSCustomObject]@{ Name = 'RoleEligibilities'; Action = { New-EntraRoleEligibility @stepArgs } }
        [PSCustomObject]@{ Name = 'NamedLocations'; Action = { New-EntraNamedLocation @stepArgs } }
        # Before the policies, which reference a strength by name and fall back to a built-in
        # if the custom one does not exist yet.
        [PSCustomObject]@{
            Name = 'AuthenticationStrengths'
            Action = { New-EntraAuthenticationStrength @stepArgs }
        }
        [PSCustomObject]@{
            Name = 'ConditionalAccessPolicies'
            Action = { New-EntraConditionalAccessPolicy @stepArgs }
        }
        # Last, and not optional in practice. Placement happens seconds after each object is
        # created, so it loses races with replication and a batch that exhausts its retries
        # leaves objects that exist, work, and are simply not in their container. Nothing looks
        # broken until teardown falls back to matching on names. This pass reconciles the
        # difference once the directory has settled.
        [PSCustomObject]@{ Name = 'Containment'; Action = { Update-EntraContainment @stepArgs } }
    )

    # What the tenant cannot hold, decided once from the licences the connect read. A tenant
    # whose licences could not be read gets every step, so this can only remove noise, never a
    # step the tenant would have run.
    $unlicensed = [ordered]@{}
    $capability = $connection.Capabilities
    if (-not $IncludeUnlicensed -and $capability -and $capability.Known) {
        if (-not $capability.EntraP1) { $unlicensed['ConditionalAccessPolicies'] = 'Conditional Access needs Entra ID P1' }
        if (-not $capability.EntraP2) { $unlicensed['RoleEligibilities'] = 'Privileged Identity Management needs Entra ID P2 or Entra ID Governance' }
        foreach ($name in @($unlicensed.Keys)) { if ($Skip -contains $name) { $unlicensed.Remove($name) } }
    }
    if ($unlicensed.Count -gt 0) {
        $named = @($unlicensed.GetEnumerator() | ForEach-Object { '{0} ({1})' -f $_.Key, $_.Value }) -join ' and '
        Write-Warning ("Skipping $named`: the tenant '$($connection.TenantName)' is not licensed for that. The rest of the " +
            'environment is seeded regardless; -IncludeUnlicensed attempts the skipped step anyway.')
    }

    $outcomes = [System.Collections.Generic.List[object]]::new()
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $stepIndex = 0

    foreach ($step in $steps) {
        $stepIndex++

        $reason = $null
        if ($Skip -contains $step.Name) {
            $reason = 'Skipped by -Skip'
        } elseif ($unlicensed.Contains($step.Name)) {
            $reason = $unlicensed[$step.Name]
        }
        if ($reason) {
            Write-Verbose "Skipping step $($step.Name): $reason"
            $outcomes.Add([PSCustomObject]@{
                    PSTypeName = 'EntraEnvironmentStep'
                    Step = $step.Name
                    Status = 'Skipped'
                    Count = 0
                    Items = @()
                    Error = $null
                    Errors = @()
                    ErrorId = @()
                    Reason = $reason
                })
            continue
        }

        $progressArgs = @{
            Activity = 'Seeding Entra test environment'
            Status = $step.Name
            PercentComplete = ([int](100 * ($stepIndex - 1) / $steps.Count))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        # Not throwing says nothing about whether a step worked, so its errors are read from
        # the stream. Both lists are filled as the records arrive, so a step that throws keeps
        # what it wrote and created before it did.
        $stepErrors = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        $items = [System.Collections.Generic.List[object]]::new()
        try {
            & $step.Action 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) {
                    $stepErrors.Add($_)
                } else {
                    $items.Add($_)
                }
            }
        } catch {
            # Isolated on purpose. See the description: abandoning the run leaves a
            # half-seeded tenant, which is harder to clean up than a complete one.
            Write-Warning "Step '$($step.Name)' failed: $($_.Exception.Message)"
            $stepErrors.Add($_)
        }

        # Passed on once every step has run, so -ErrorAction Stop ends the command then.
        $passOn.AddRange($stepErrors)
        $messages = @($stepErrors | ForEach-Object { $_.Exception.Message })
        $status = 'Completed'
        $firstError = $null
        if ($messages.Count -gt 0) {
            $status = 'Failed'
            $firstError = $messages[0]
        }
        $outcomes.Add([PSCustomObject]@{
                PSTypeName = 'EntraEnvironmentStep'
                Step = $step.Name
                Status = $status
                Count = $items.Count
                Items = $items.ToArray()
                Error = $firstError
                Errors = $messages
                # Without the name of the command that wrote it, which follows after a comma.
                ErrorId = @($stepErrors | ForEach-Object { ([string]$_.FullyQualifiedErrorId -split ',')[0] })
                Reason = $null
            })
        Write-Verbose "Step $($step.Name) produced $($items.Count) object(s) and $($messages.Count) error(s)"
    }

    Write-TestProgress -Activity 'Seeding Entra test environment' -Completed -ShowProgress:$ShowProgress

    $failed = @($outcomes | Where-Object { $_.Status -eq 'Failed' })
    if ($failed) {
        $named = @($failed | ForEach-Object { '{0} ({1} error(s))' -f $_.Step, @($_.Errors).Count }) -join ', '
        Write-Warning ("$($failed.Count) step(s) failed: $named. The rest of the environment was still " +
            'seeded. -PassThru returns each step''s errors.')
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'EntraEnvironmentResult'
        TenantId = $connection.TenantId
        TenantName = $connection.TenantName
        Prefix = $marker.Prefix
        UpnSuffix = $marker.UpnSuffix
        Steps = $outcomes.ToArray()
        TotalCount = ($outcomes | Measure-Object -Property Count -Sum).Sum
    }

    if (-not $WhatIfPreference) {
        Write-Verbose ("Seeding complete: $($result.TotalCount) object(s) across " +
            "$(@($outcomes | Where-Object -Property Status -EQ -Value 'Completed').Count) step(s)")
    }

    # The result goes out before the errors. Under -ErrorAction Stop the first error ends the
    # command, and a result written after it would never leave: the caller who asked to stop
    # would be the one told least about which step failed and what was created.
    if ($PassThru) { $result }

    foreach ($record in $passOn) {
        $PSCmdlet.WriteError($record)
    }
}
