function New-EntraGuestUser {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the external identities defined in Data\EntraGuestUsers.csv
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraGuestUser')]
    param(
        [Parameter()]
        [string[]]$GuestKey,

        [Parameter()]
        [switch]$SkipGroups,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    $definitions = @(Get-EntraSeedData -Name 'EntraGuestUsers')
    if ($GuestKey) {
        $definitions = @($definitions | Where-Object { $GuestKey -contains $_.Key })
        $missing = @($GuestKey | Where-Object { $definitions.Key -notcontains $_ })
        if ($missing) {
            Write-Error "No seed definition for guest key(s): $($missing -join ', ')" -ErrorAction Stop
            return
        }
    }

    Write-Verbose "Creating $($definitions.Count) external identity/identities"

    # Written once the result is out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with objects in the tenant and no result that names them.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $created = [System.Collections.Generic.List[object]]::new()
    $idByKey = @{}
    $index = 0

    foreach ($definition in $definitions) {
        $index++
        $progressArgs = @{
            Activity = 'Seeding external identities'
            Status = $definition.DisplayName
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $definitions.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        $email = $definition.InvitedEmail -replace '\{Prefix\}', $marker.Prefix
        $isInvited = $definition.CreationMethod -eq 'Invitation'

        # The identifier a human would recognise, used for ShouldProcess and for every message
        # below. For an invited guest the UPN does not exist until Entra mints it.
        $target = if ($isInvited) { $email } else { '{0}{1}@{2}' -f $marker.Prefix, $definition.Key, $marker.UpnSuffix }

        # --- Already there? ------------------------------------------------------------
        $existingId = $null
        try {
            if ($isInvited) {
                $literal = $email.Replace("'", "''")
                $requestArgs = @{
                    Method = 'GET'
                    Path = '/users'
                    Connection = $connection
                    Paginate = $true
                    ConsistencyLevel = $true
                    Query = @{ '$filter' = "mail eq '$literal'"; '$select' = 'id,userPrincipalName' }
                }
                $found = @(Invoke-EntraRequest @requestArgs)
            } else {
                $requestArgs = @{
                    Method = 'GET'
                    Connection = $connection
                    Path = "/users/$([uri]::EscapeDataString($target))"
                    Query = @{ '$select' = 'id' }
                }
                $found = @(Invoke-EntraRequest @requestArgs)
            }
            # One that was deleted a moment ago can still be found.
            $live = @(Select-EntraLiveObject -InputObject $found -Type Users -Connection $connection)
            if ($live.Count -ge 1) { $existingId = $live[0].id }
        } catch {
            # A 404 on the direct address is the ordinary "not there yet" answer, not a fault. After any
            # other error nobody knows whether the identity exists, and a create could make a second one.
            if (-not (Test-EntraNotFoundError -ErrorRecord $_)) {
                $errorArgs = @{
                    Message = ("Could not look up '$target', so it was neither reused nor created: " +
                        (Get-TestErrorMessage -ErrorRecord $_))
                    ErrorId = 'EntraGuestLookupFailed'
                    Category = [System.Management.Automation.ErrorCategory]::ReadError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }
            Write-Verbose "No existing identity for '$target'"
        }

        if ($existingId) {
            Write-Verbose "External identity '$target' already exists ($existingId)"
            $idByKey[$definition.Key] = $existingId
            $created.Add([PSCustomObject]@{
                    PSTypeName = 'EntraGuestUser'
                    Key = $definition.Key
                    Id = $existingId
                    DisplayName = $definition.DisplayName
                    Method = $definition.CreationMethod
                    UserType = $definition.UserType
                    InvitedMail = if ($isInvited) { $email } else { $null }
                    Purpose = $definition.Purpose
                })
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($target, "Create external identity ($($definition.CreationMethod))")) { continue }

        # --- Create --------------------------------------------------------------------
        $newId = $null

        if ($isInvited) {
            try {
                # invitedUserType is set on the invitation rather than PATCHed afterwards. The
                # end state is identical to inviting a guest and converting it, and doing it in
                # one call means there is no window where the row is half-applied.
                $invitation = Invoke-EntraRequest -Method POST -Path '/invitations' -Connection $connection -Body @{
                    invitedUserEmailAddress = $email
                    invitedUserDisplayName = $definition.DisplayName
                    invitedUserType = $definition.UserType
                    inviteRedirectUrl = 'https://example.com/entralab/redeem'

                    # Not a parameter, deliberately. See the description: there is no way to
                    # make this module send mail.
                    sendInvitationMessage = $false
                }
                $newId = $invitation.invitedUser.id
            } catch {
                $message = $_.Exception.Message

                # Verified live against a tenant whose allowInvitesFrom is adminsAndGuestInviters.
                # Graph answers 403 "Guest invitations not allowed for your company", which names
                # neither the cause nor the fix, and two plausible readings of it are both wrong:
                #
                #   - It is not User.ReadWrite.All missing. That was granted and consented, and
                #     appeared in the token's roles claim, and the invitation was still refused.
                #   - It is not the Guest Inviter directory role missing either. Assigning it and
                #     re-acquiring the token so the role appeared in wids changed nothing.
                #
                # What is left is User.Invite.All, the permission built for this, which the seed
                # app requests as optional. So the message points there rather than at the tenant
                # setting - the setting is the gate, but the permission is what opens it.
                if ($message -match 'Guest invitations not allowed') {
                    $message = ('this tenant restricts who may invite guests ' +
                        '(see allowInvitesFrom on /policies/authorizationPolicy) and this application is not ' +
                        'permitted. Grant it User.Invite.All - verified insufficient are User.ReadWrite.All ' +
                        'alone and the Guest Inviter directory role - or skip the step with -Skip GuestUsers.')
                }
                $errorArgs = @{
                    Message = "Could not invite '$email': $message"
                    ErrorId = 'EntraGuestNotCreated'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }
        } else {
            try {
                $user = Invoke-EntraRequest -Method POST -Path '/users' -Connection $connection -Body @{
                    accountEnabled = $true
                    displayName = $definition.DisplayName
                    mailNickname = ('{0}{1}' -f $marker.Prefix, $definition.Key) -replace '[^A-Za-z0-9]', ''
                    userPrincipalName = $target

                    # The whole point of this row: userType is just a property on an otherwise
                    # ordinary cloud account. Nothing about the UPN or the mail says external.
                    userType = $definition.UserType
                    passwordProfile = @{
                        forceChangePasswordNextSignIn = $false
                        password = New-TestPassword
                    }
                }
                $newId = $user.id
            } catch {
                $errorArgs = @{
                    Message = "Could not create '$target': $($_.Exception.Message)"
                    ErrorId = 'EntraGuestNotCreated'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $definition.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
                continue
            }
        }

        if (-not $newId) { continue }
        $idByKey[$definition.Key] = $newId

        # --- Attributes and the seed tag -----------------------------------------------
        # Separate from the create for the same reason ordinary users are: Graph rejects
        # onPremisesExtensionAttributes on POST /users, and the invitation endpoint accepts no
        # directory attributes at all beyond the display name.
        $patch = @{
            onPremisesExtensionAttributes = @{ extensionAttribute15 = $marker.Tag }
            companyName = $marker.Tag
        }
        if ($definition.GivenName) { $patch.givenName = $definition.GivenName }
        if ($definition.Surname) { $patch.surname = $definition.Surname }
        if ($definition.Department) { $patch.department = $definition.Department }
        if ($definition.JobTitle) { $patch.jobTitle = $definition.JobTitle }

        # Left unset on two rows on purpose. A guest with no usageLocation is the default state
        # of every invitation, and it is the state in which every licence assignment fails.
        if ($definition.UsageLocation) { $patch.usageLocation = $definition.UsageLocation }

        try {
            Invoke-EntraRequest -Method PATCH -Path "/users/$newId" -Body $patch -RetryOnNotFound -Connection $connection | Out-Null
        } catch {
            $errorArgs = @{
                Message = ("Created '$target' but could not write its attributes: " +
                    "$(Get-TestErrorMessage -ErrorRecord $_). " +
                    'It remains identifiable by its prefixed UPN and its administrative unit.')
                ErrorId = 'EntraGuestAttributesNotWritten'
                Category = [System.Management.Automation.ErrorCategory]::WriteError
                TargetObject = $definition.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
        }

        $created.Add([PSCustomObject]@{
                PSTypeName = 'EntraGuestUser'
                Key = $definition.Key
                Id = $newId
                DisplayName = $definition.DisplayName
                Method = $definition.CreationMethod
                UserType = $definition.UserType
                InvitedMail = if ($isInvited) { $email } else { $null }
                Purpose = $definition.Purpose
            })

        Write-Verbose "Created external identity '$($definition.DisplayName)' ($newId)"
    }

    # --- Group membership --------------------------------------------------------------
    if (-not $SkipGroups -and $idByKey.Count -gt 0) {
        $groupCache = @{}
        $memberRequests = [System.Collections.Generic.List[object]]::new()

        foreach ($definition in $definitions) {
            if (-not $definition.Groups -or -not $idByKey.ContainsKey($definition.Key)) { continue }

            foreach ($groupKey in @($definition.Groups -split ';' | Where-Object { $_ })) {
                $groupId = $null
                try {
                    $lookupArgs = @{ Cache = $groupCache; Connection = $connection; ErrorAction = 'Stop' }
                    $groupId = Resolve-EntraSeededId -Key $groupKey.Trim() -Kind Group @lookupArgs
                } catch {
                    $errorArgs = @{
                        Message = ("Could not look up group '$groupKey', so '$($definition.Key)' was not added " +
                            "to it: $(Get-TestErrorMessage -ErrorRecord $_)")
                        ErrorId = 'EntraGuestGroupLookupFailed'
                        Category = [System.Management.Automation.ErrorCategory]::ReadError
                        TargetObject = $groupKey
                        InnerException = $_.Exception
                    }
                    $passOn.Add((New-TestErrorRecord @errorArgs))
                    continue
                }
                if (-not $groupId) {
                    $missingArgs = @{
                        ErrorList = $passOn
                        Message = ("Guest '$($definition.Key)' names group '$groupKey', which does not exist, " +
                            'so it was not added to it.')
                        ErrorId = 'EntraGuestGroupNotFound'
                        TargetObject = $groupKey
                    }
                    Add-EntraMissingReference @missingArgs
                    continue
                }

                $memberRequests.Add([PSCustomObject]@{
                        Reference = "$($definition.Key)->$groupKey"
                        Method = 'POST'
                        Url = "/groups/$groupId/members/`$ref"
                        Body = @{ '@odata.id' = "$($connection.GraphBaseUri)/v1.0/directoryObjects/$($idByKey[$definition.Key])" }
                    })
            }
        }

        # Asked here as well as at creation, because an identity reused from an earlier run was
        # never asked about, and its memberships are written all the same.
        $memberAction = "Add $($memberRequests.Count) external identity membership(s)"
        if ($memberRequests.Count -gt 0 -and $PSCmdlet.ShouldProcess('seeded groups', $memberAction)) {
            $batchArgs = @{
                Request = $memberRequests.ToArray()
                Connection = $connection
                # A guest or a group made moments before is a 404 to a copy it has not reached.
                RetryOnNotFound = $true
                Activity = 'Adding external identities to groups'
                ShowProgress = $ShowProgress
            }
            $memberResults = @(Invoke-EntraBatch @batchArgs)

            # The same three wordings Add-EntraUnitMember and New-EntraGroup match on. Graph
            # phrases a duplicate differently depending on the collection, and all three mean
            # the membership is already there - which is the ordinary answer on a re-run.
            $duplicate = 'already exist|added object references already exist|A conflicting object'

            foreach ($result in ($memberResults | Where-Object { -not $_.Success })) {
                if ($result.Error -match $duplicate) {
                    Write-Verbose "Membership $($result.Reference) already existed"
                    continue
                }
                $errorArgs = @{
                    Message = "Could not add $($result.Reference): $($result.Error)"
                    ErrorId = 'EntraGuestMembershipNotAdded'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $result.Reference
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        }
    }

    # --- Containment -------------------------------------------------------------------
    if ($idByKey.Count -gt 0) {
        try {
            $containmentArgs = @{
                Type = 'Users'
                ObjectId = @($idByKey.Values)
                What = 'external identities'
                Connection = $connection
                ShowProgress = $ShowProgress
            }
            Add-EntraSeedContainment @containmentArgs
        } catch {
            $passOn.Add($_)
        }
    }

    Write-TestProgress -Activity 'Seeding external identities' -Completed -ShowProgress:$ShowProgress

    if ($PassThru) { $created.ToArray() }
    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
