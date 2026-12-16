function Remove-OktaEnvironment {
    <#
    .SYNOPSIS
        Removes everything this module created, in the order Okta will accept

    .DESCRIPTION
        Teardown is the half of a test environment that gets written badly, and on a tenant
        with ten user slots it is the half you run most often. Two things make it safe here.

        First, ownership is proven rather than assumed. Users must carry the labSeedTag
        attribute or sit under the seed email domain; groups must have both the name prefix
        and the seed marker in their description, and so must a policy and both halves of a
        linked object definition. The second user type is proved by the marker in its
        description too. Okta gives the rest no description the seed relies on, so each is proved
        by what it holds: an event hook by its address, a trusted origin by its origin, a network
        zone by its gateways and usage, and a group rule by assigning to seeded groups alone. An
        object with a seeded name and not the proof is reported with a warning and left in place,
        also under -Force. Nothing is deleted because its name looked familiar.

        Second, the order is forced by Okta's own dependencies and runs in reverse of
        creation:

        1. Event hooks, trusted origins, policies and network zones. First, because Okta
           refuses to delete a zone that a policy rule still points at.
        2. Group rules, deactivated then deleted. A rule holding a group open will block the
           group's deletion.
        3. Users, deactivated then deleted. Okta needs both; a single DELETE on an active
           user only deactivates it.
        4. Groups.
        5. App integrations, deactivated then deleted. Kept separate from the service app,
           because -Keep ServiceApp is about retaining the credential you authenticate with
           and should not also strand eight lab apps you asked to be rid of.
        6. The service app, deactivated then deleted, and its private key with it.
        7. Linked object definitions. After the users, since removing a definition removes
           every link made with it. A definition with a name from the seed data that is not
           proved to be the seed's is reported with a warning and left in place.
        8. Custom profile attributes, nulled out of every schema. Removing an attribute that
           users still carry destroys their data, and it is what Get-OktaSeededUser
           identifies users by.
        9. User types. Genuinely last: a type cannot be deleted while a user is on it, and
           Okta returns a transient conflict for a while after its schema is touched, so this
           tolerates a retry.

        -WhatIf beats -Force. If both are passed nothing is deleted, because the only reason
        to pass -WhatIf is to find out what would happen.

    .PARAMETER Keep
        Components to leave alone. Valid values: UserTypes, Schema, Users, Groups, GroupRules,
        Apps, LinkedObjects, NetworkZones, Policies, TrustedOrigins, EventHooks, ServiceApp.

    .PARAMETER RemoveCredentialFile
        Also delete the local private key file. Off by default: the file is worthless once the
        app is gone, but deleting a key the user may have copied a path to is not something to
        do without being asked. A key kept in a SecretStore vault is removed with it, the secret
        first. The file is kept, and the reason reported in Errors, when the app it names still
        exists or cannot be looked up, when the secret could not be removed, because the file is the
        only pointer to it, or when the file cannot be read or names no app. The app in the file
        decides, which is not one the teardown finds when it was made with a -Label of its own. Put
        the cause right, for a store with a password of its own by passing it with -VaultPassword,
        and run the teardown again with this switch.

    .PARAMETER VaultPassword
        The password of the SecretStore, with -RemoveCredentialFile and a secret that was stored in
        a store with a password of its own. Without it the default passwords of this module and the
        ones before it are tried.

    .PARAMETER Force
        Skips the one confirmation question. Without it the command asks once whether to go
        ahead, and a session that cannot answer, such as a scheduled task or a CI runner, is
        taken as a refusal, so an unattended teardown needs -Force. -WhatIf still wins: with
        both, nothing is deleted.

    .PARAMETER PassThru
        Return the detailed results object

    .INPUTS
        None.

    .OUTPUTS
        OktaTeardownResult with per-component Removed and Errors collections

    .EXAMPLE
        Remove-OktaEnvironment -WhatIf

        Lists every object that would be deleted. Worth running first, every time.

    .EXAMPLE
        Remove-OktaEnvironment -Force

        Tears the environment down without prompting

    .EXAMPLE
        Remove-OktaEnvironment -Keep ServiceApp, Schema -Force

        Clears the users, groups and rules but keeps the app you authenticate with, ready for
        an immediate re-seed

    .NOTES
        Author: Jeffrey Stuhr

        User deletion is irreversible. Okta has no recycle bin.

        If you are connected as the service app and do not use -Keep ServiceApp, the app
        deletes the credential it is authenticating with. That works, because the access token
        already issued stays valid for the rest of the run, but the next connection attempt
        will fail until a new app is created with an SSWS token.

    .LINK
        New-OktaEnvironment
        Connect-OktaEnvironment
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'Colour-coded console progress is intentional; results are returned as objects.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('OktaTeardownResult')]
    param(
        [Parameter()]
        [ValidateSet('UserTypes', 'Schema', 'Users', 'Groups', 'GroupRules', 'Apps',
            'LinkedObjects', 'NetworkZones', 'Policies', 'TrustedOrigins', 'EventHooks',
            'ServiceApp')]
        [string[]]$Keep = @(),

        [Parameter()]
        [switch]$RemoveCredentialFile,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $results = [PSCustomObject]@{
        PSTypeName = 'OktaTeardownResult'
        OrgUrl = $connection.OrgUrl
        Prefix = $connection.Prefix
        StartTime = Get-Date
        EndTime = $null
        GroupRules = New-TestRemovalResult
        Users = New-TestRemovalResult
        Groups = New-TestRemovalResult
        Apps = New-TestRemovalResult
        LinkedObjects = New-TestRemovalResult
        NetworkZones = New-TestRemovalResult
        Policies = New-TestRemovalResult
        TrustedOrigins = New-TestRemovalResult
        EventHooks = New-TestRemovalResult
        UserTypes = New-TestRemovalResult
        ServiceApp = New-TestRemovalResult
        Schema = New-TestRemovalResult
    }

    Write-TestMessage -Message "Okta Test Environment Teardown ($($connection.OrgUrl))" -Type Header

    # WhatIfPreference is set by -WhatIf and by $WhatIfPreference in the caller's scope.
    # Reading it directly, rather than only relying on ShouldProcess, is what lets -Force skip
    # the prompt without also skipping the preview.
    $isWhatIf = $WhatIfPreference

    if (-not $Force -and -not $isWhatIf) {
        $sentence = ("This permanently deletes the {0} that this module created under the " +
            "prefix '$($connection.Prefix)' in $($connection.OrgUrl).")
        $prompt = Join-TestTeardownType -Type $script:OktaTeardownType -Keep $Keep -Sentence $sentence
        $prompt += ' Okta has no undo.'
        $caption = 'Remove Okta test environment'
        $confirmed = Confirm-TestTeardown -Cmdlet $PSCmdlet -Question $prompt -Caption $caption
        if (-not $confirmed) {
            Write-TestMessage -Message 'Teardown cancelled.' -Type Warning
            if ($PassThru) { return Complete-TestResult -Result $results }
            return
        }
    }

    # Asked once, or told not to ask by -Force: under ConfirmImpact = High the ShouldProcess
    # call for each object below would otherwise ask again. Setting the preference rather than
    # short-circuiting ShouldProcess is what keeps -WhatIf working: ShouldProcess is still
    # called, and still returns false under it.
    if (-not $isWhatIf) {
        $ConfirmPreference = 'None'
    }

    # --- 0. Outbound integrations, policies and zones -----------------------------------
    # First, because they reference the groups and zones that later steps delete, and Okta
    # refuses to delete a zone a policy rule still points at. Each deactivates before deleting
    # where the API requires it.
    # Singular is carried explicitly rather than derived by trimming an "s", which turned
    # "policies" into "Delete Okta policie" in the confirmation prompt.
    $simpleSweeps = @(
        @{ Key = 'EventHooks'; Label = 'event hooks'; One = 'event hook'
            Path = '/api/v1/eventHooks'; Deactivate = $true
        }
        @{ Key = 'TrustedOrigins'; Label = 'trusted origins'; One = 'trusted origin'
            Path = '/api/v1/trustedOrigins'; Deactivate = $true
        }
        @{ Key = 'Policies'; Label = 'policies'; One = 'policy'
            Path = '/api/v1/policies'; Deactivate = $false
        }
        @{ Key = 'NetworkZones'; Label = 'network zones'; One = 'network zone'
            Path = '/api/v1/zones'; Deactivate = $true
        }
    )

    foreach ($sweep in $simpleSweeps) {
        if ($sweep.Key -in $Keep) { continue }

        Write-TestMessage -Message "Removing $($sweep.Label)" -Type Info
        try {
            $owned = @(Get-OktaSeededObject -Type $sweep.Key -Connection $connection -WarnUnproven)

            foreach ($item in $owned) {
                $what = 'Delete Okta {0}' -f $sweep.One
                if (-not $PSCmdlet.ShouldProcess($item.name, $what)) { continue }

                try {
                    if ($sweep.Deactivate) {
                        try {
                            $requestArgs = @{
                                Method = 'POST'
                                Path = "$($sweep.Path)/$($item.id)/lifecycle/deactivate"
                            }
                            $null = Invoke-OktaRequest @requestArgs
                        } catch {
                            Write-Verbose "$($item.name) was already inactive."
                        }
                    }
                    $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path "$($sweep.Path)/$($item.id)"
                    $results.($sweep.Key).Removed.Add($item.name)
                } catch {
                    $results.($sweep.Key).Errors.Add("$($item.name): $($_.Exception.Message)")
                    Write-Error "Failed to delete '$($item.name)': $($_.Exception.Message)"
                }
            }
        } catch {
            $results.($sweep.Key).Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate $($sweep.Label): $($_.Exception.Message)"
        }
    }

    # --- 1. Group rules -----------------------------------------------------------------
    if ('GroupRules' -notin $Keep) {
        Write-TestMessage -Message 'Step 1: Removing group rules' -Type Info
        try {
            # Before the groups go, because a rule is proved by the seeded groups it assigns to.
            $rules = @(Get-OktaSeededObject -Type GroupRules -Connection $connection -WarnUnproven)

            foreach ($rule in $rules) {
                if (-not $PSCmdlet.ShouldProcess($rule.name, 'Delete group rule')) { continue }
                try {
                    try {
                        $requestArgs = @{
                            Method = 'POST'
                            Path = "/api/v1/groups/rules/$($rule.id)/lifecycle/deactivate"
                        }
                        $null = Invoke-OktaRequest @requestArgs
                    } catch {
                        Write-Verbose "Rule $($rule.name) was already inactive."
                    }
                    $rulePath = "/api/v1/groups/rules/$($rule.id)"
                    $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path $rulePath
                    $results.GroupRules.Removed.Add($rule.name)
                } catch {
                    $results.GroupRules.Errors.Add("$($rule.name): $($_.Exception.Message)")
                    Write-Error "Failed to delete rule '$($rule.name)': $($_.Exception.Message)"
                }
            }
        } catch {
            $results.GroupRules.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate group rules: $($_.Exception.Message)"
        }
    }

    # --- 2. Users -----------------------------------------------------------------------
    if ('Users' -notin $Keep) {
        Write-TestMessage -Message 'Step 2: Removing users' -Type Info
        try {
            $users = @(Get-OktaSeededUser -Prefix $connection.Prefix -EmailDomain $connection.EmailDomain)

            foreach ($user in $users) {
                $login = $user.profile.login
                if (-not $PSCmdlet.ShouldProcess($login, 'Deactivate and delete Okta user')) { continue }

                try {
                    # Okta deletes in two steps and a DELETE against an active user only
                    # performs the first of them. Deactivating explicitly means the DELETE
                    # below is always the second step, whatever state the user was in.
                    if ($user.status -ne 'DEPROVISIONED') {
                        $requestArgs = @{
                            Method = 'POST'
                            Path = "/api/v1/users/$($user.id)/lifecycle/deactivate"
                            IgnoreStatus = 404
                        }
                        try {
                            $null = Invoke-OktaRequest @requestArgs
                        } catch {
                            # A deactivation that worked and lost its reply is sent again and refused,
                            # so the user is read. One that is still active keeps its error, because
                            # the DELETE would only deactivate it and it would be counted as removed.
                            $refusal = $_
                            $requestArgs = @{
                                Method = 'GET'
                                Path = "/api/v1/users/$($user.id)"
                                IgnoreStatus = 404
                            }
                            try { $current = Invoke-OktaRequest @requestArgs } catch { throw $refusal }
                            if ($null -ne $current -and $current.status -ne 'DEPROVISIONED') { throw $refusal }
                        }
                    }
                    $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path "/api/v1/users/$($user.id)"
                    $results.Users.Removed.Add($login)
                } catch {
                    $results.Users.Errors.Add("$login`: $($_.Exception.Message)")
                    Write-Error "Failed to delete user '$login': $($_.Exception.Message)"
                }
            }
        } catch {
            $results.Users.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate seeded users: $($_.Exception.Message)"
        }
    }

    # --- 3. Groups ----------------------------------------------------------------------
    if ('Groups' -notin $Keep) {
        Write-TestMessage -Message 'Step 3: Removing groups' -Type Info
        try {
            $groups = @(Get-OktaSeededGroup -Prefix $connection.Prefix -SeedMarker $connection.SeedMarker)

            foreach ($group in $groups) {
                $name = $group.profile.name
                if (-not $PSCmdlet.ShouldProcess($name, 'Delete Okta group')) { continue }

                try {
                    $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path "/api/v1/groups/$($group.id)"
                    $results.Groups.Removed.Add($name)
                } catch {
                    $results.Groups.Errors.Add("$name`: $($_.Exception.Message)")
                    Write-Error "Failed to delete group '$name': $($_.Exception.Message)"
                }
            }
        } catch {
            $results.Groups.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate seeded groups: $($_.Exception.Message)"
        }
    }

    # --- 4a. Lab apps -------------------------------------------------------------------
    # Separate from the service app on purpose. -Keep ServiceApp is for keeping the credential
    # you authenticate with; it should not also strand eight lab apps you asked to be rid of.
    if ('Apps' -notin $Keep) {
        Write-TestMessage -Message 'Step 4: Removing app integrations' -Type Info
        try {
            $labApps = @(Get-OktaSeededApp -Prefix $connection.Prefix -EmailDomain $connection.EmailDomain)

            foreach ($app in $labApps) {
                if (-not $PSCmdlet.ShouldProcess($app.label, 'Deactivate and delete Okta app')) { continue }

                try {
                    try {
                        $requestArgs = @{
                            Method = 'POST'
                            Path = "/api/v1/apps/$($app.id)/lifecycle/deactivate"
                        }
                        $null = Invoke-OktaRequest @requestArgs
                    } catch {
                        Write-Verbose "App $($app.label) was already inactive."
                    }
                    $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path "/api/v1/apps/$($app.id)"
                    $results.Apps.Removed.Add($app.label)
                } catch {
                    $results.Apps.Errors.Add("$($app.label): $($_.Exception.Message)")
                    Write-Error "Failed to delete app '$($app.label)': $($_.Exception.Message)"
                }
            }
        } catch {
            $results.Apps.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate app integrations: $($_.Exception.Message)"
        }
    }

    # --- 4b. Service app ----------------------------------------------------------------
    $recordFailure = $null
    if ('ServiceApp' -notin $Keep) {
        Write-TestMessage -Message 'Step 5: Removing the service app' -Type Info
        try {
            $appArgs = @{
                Prefix = $connection.Prefix
                EmailDomain = $connection.EmailDomain
                IncludeServiceApp = $true
            }
            $serviceApps = @(Get-OktaSeededApp @appArgs |
                    Where-Object {
                        -not $_.label.StartsWith("$($connection.Prefix)-", [StringComparison]::OrdinalIgnoreCase)
                    })

            # Two apps can have one label, so the apps that went are noted by their id.
            $removedAppIds = [System.Collections.Generic.List[string]]::new()
            foreach ($app in $serviceApps) {
                if (-not $PSCmdlet.ShouldProcess($app.label, 'Deactivate and delete Okta app')) { continue }

                try {
                    try {
                        $requestArgs = @{
                            Method = 'POST'
                            Path = "/api/v1/apps/$($app.id)/lifecycle/deactivate"
                        }
                        $null = Invoke-OktaRequest @requestArgs
                    } catch {
                        Write-Verbose "App $($app.label) was already inactive."
                    }
                    $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path "/api/v1/apps/$($app.id)"
                    $removedAppIds.Add($app.id)
                    $results.ServiceApp.Removed.Add($app.label)
                } catch {
                    $results.ServiceApp.Errors.Add("$($app.label): $($_.Exception.Message)")
                    Write-Error "Failed to delete app '$($app.label)': $($_.Exception.Message)"
                }
            }

            if ($RemoveCredentialFile) {
                $credentialPath = Get-OktaCredentialPath -OrgUrl $connection.OrgUrl

                if (Test-Path -LiteralPath $credentialPath) {
                    $deleteAction = 'Delete the service app credential file and the vault secret it points to'
                    if ($PSCmdlet.ShouldProcess($credentialPath, $deleteAction)) {
                        # The file can be another app's than the ones found above, such as one made with
                        # a -Label of its own, so the id in the file decides. An app this run deleted is
                        # not asked for, because the session may have ended with it.
                        $findAccount = {
                            param($found)
                            if (-not $found.appId) { throw 'The file does not name its app.' }
                            if ($removedAppIds -contains $found.appId) { return }
                            $appPath = '/api/v1/apps/{0}' -f [uri]::EscapeDataString($found.appId)
                            $left = Invoke-OktaRequest -Method GET -Path $appPath -IgnoreStatus 404
                            if ($null -eq $left) { return }
                            if ($left.label) { $left.label } else { $found.appId }
                        }
                        # What could not be removed keeps its file, and the error is written after
                        # the result, so that under Stop neither the result nor the steps below
                        # are lost with it.
                        try {
                            $recordArgs = @{
                                Path = $credentialPath
                                VaultPassword = $VaultPassword
                                FindAccount = $findAccount
                                Confirm = $false
                            }
                            $removal = Remove-TestCredentialRecord @recordArgs
                        } catch {
                            $recordFailure = $_
                            $removal = $_.TargetObject
                            $results.ServiceApp.Errors.Add($_.Exception.Message)
                        }
                        foreach ($name in @($removal.Removed)) { $results.ServiceApp.Removed.Add($name) }
                    }
                }
            }
        } catch {
            $results.ServiceApp.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate apps: $($_.Exception.Message)"
        }
    }

    # --- 4c. Linked objects -------------------------------------------------------------
    # After the users and before the schema. Removing a definition removes every link made with
    # it, so by this point the links have already gone with the users that carried them.
    if ('LinkedObjects' -notin $Keep) {
        Write-TestMessage -Message 'Removing linked object definitions' -Type Info
        try {
            $linkFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaLinkedObjects.csv'
            $linkRows = @(Import-Csv -LiteralPath $linkFile -Encoding UTF8)
            $defined = @(Invoke-OktaRequest -Method GET -Path '/api/v1/meta/schemas/user/linkedObjects')
            $proofArgs = @{ Prefix = $connection.Prefix; SeedMarker = $connection.SeedMarker }
            $owned = @($defined | Where-Object { Test-OktaSeededLinkedObject -Definition $_ @proofArgs })

            # A definition that carries a name from the seed data but not the proof is somebody
            # else's, or one an earlier version seeded under the bare name. Deleting it would take
            # every link made with it, on every user, so it is named and left in place.
            $seedNames = foreach ($linkRow in $linkRows) {
                $linkRow.PrimaryName
                Get-OktaLinkedObjectName -Prefix $connection.Prefix -Name $linkRow.PrimaryName
            }
            foreach ($definition in $defined) {
                $primaryName = [string]$definition.primary.name
                if ($seedNames -ccontains $primaryName -and $owned -notcontains $definition) {
                    Write-Warning ("Linked object '$primaryName' is not proved to be the seed's, " +
                        'so it was left in place. Delete it by hand if it is.')
                }
            }

            foreach ($definition in $owned) {
                $primaryName = [string]$definition.primary.name
                if (-not $PSCmdlet.ShouldProcess($primaryName, 'Delete linked object definition')) {
                    continue
                }

                try {
                    $requestArgs = @{
                        Method = 'DELETE'
                        Path = "/api/v1/meta/schemas/user/linkedObjects/$primaryName"
                        IgnoreStatus = 404
                    }
                    $null = Invoke-OktaRequest @requestArgs
                    $results.LinkedObjects.Removed.Add($primaryName)
                } catch {
                    $results.LinkedObjects.Errors.Add("${primaryName}: $($_.Exception.Message)")
                    Write-Error "Failed to delete linked object '$primaryName': $($_.Exception.Message)"
                }
            }
        } catch {
            $results.LinkedObjects.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate linked objects: $($_.Exception.Message)"
        }
    }

    # --- 5. Schema ----------------------------------------------------------------------
    # Last on purpose. Removing labSeedTag before the users are gone would leave the next
    # teardown attempt with nothing but the email domain to identify them by.
    if ('Schema' -notin $Keep) {
        Write-TestMessage -Message 'Step 6: Removing custom profile attributes' -Type Info
        try {
            $schemaResult = New-OktaProfileAttribute -Remove -PassThru -Confirm:$false
            $results.Schema.Removed.AddRange([string[]]@($schemaResult.Removed))
            $results.Schema.Errors.AddRange([string[]]@($schemaResult.Errors))
        } catch {
            $results.Schema.Errors.Add($_.Exception.Message)
            Write-Error "Could not remove custom profile attributes: $($_.Exception.Message)"
        }
    }

    # --- 6. User types ------------------------------------------------------------------
    # Genuinely last. A type cannot be deleted while a user is on it, and Okta also returns a
    # transient 409 for a short while after its schema is touched - so this both runs after the
    # users are gone and tolerates one retry.
    if ('UserTypes' -notin $Keep) {
        Write-TestMessage -Message 'Removing the second user type' -Type Info
        try {
            $ownedTypes = @(Get-OktaSeededObject -Type UserTypes -Connection $connection -WarnUnproven)

            foreach ($ownedType in $ownedTypes) {
                $typeName = $ownedType.name
                if (-not $PSCmdlet.ShouldProcess($typeName, 'Delete Okta user type')) { continue }

                $deleted = $false
                foreach ($attempt in 1..2) {
                    try {
                        $requestArgs = @{
                            Method = 'DELETE'
                            Path = "/api/v1/meta/types/user/$($ownedType.id)"
                            IgnoreStatus = 404
                        }
                        $null = Invoke-OktaRequest @requestArgs
                        $deleted = $true
                        break
                    } catch {
                        if ($attempt -eq 2) { throw }
                        Write-Verbose "User type delete returned a conflict; retrying once."
                        Start-Sleep -Seconds 3
                    }
                }

                if ($deleted) { $results.UserTypes.Removed.Add($typeName) }
            }
        } catch {
            $results.UserTypes.Errors.Add($_.Exception.Message)
            Write-Error "Could not remove the user type: $($_.Exception.Message)"
        }
    }

    $results.EndTime = Get-Date

    $tracked = @('GroupRules', 'Users', 'Groups', 'Apps', 'ServiceApp', 'Schema',
        'EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones', 'LinkedObjects', 'UserTypes')
    $removedCount = @($tracked | ForEach-Object { @($results.$_.Removed).Count } |
            Measure-Object -Sum).Sum
    $errorCount = @($tracked | ForEach-Object { @($results.$_.Errors).Count } |
            Measure-Object -Sum).Sum

    Write-TestMessage -Message 'Teardown Summary' -Type Header
    Write-Host "Objects removed: $removedCount" -ForegroundColor Green
    if ($errorCount -gt 0) {
        Write-Warning "Failures: $errorCount. Inspect the results object with -PassThru."
    }

    if ($PassThru) { Complete-TestResult -Result $results }

    if ($null -ne $recordFailure) {
        $PSCmdlet.WriteError($recordFailure)
    }
}
