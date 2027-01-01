function New-OktaUser {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Okta users from Data\OktaUsers.csv
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaUserResult')]
    param(
        [Parameter()]
        [ValidateRange(1, 8)]
        [int]$UserCount = 8,

        [Parameter()]
        [System.Security.SecureString]$AccountPassword,

        [Parameter()]
        [switch]$SkipLifecycleStates,

        # The same words every provider uses. Every Okta user is Core, because eight designed
        # people leave no room for volume, so -Tier Bulk creates nobody and -Tier Core is the
        # default; the parameter exists so a script written for one provider runs on all.
        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [switch]$PassThru,

        [Parameter()]
        [switch]$ExportPasswordFile
    )

    $connection = Get-OktaConnection

    $csvPath = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaUsers.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8 |
            Where-Object { -not $Tier -or $Tier -contains $_.Tier } |
            Select-Object -First $UserCount)

    $initialPassword = $AccountPassword
    $generatedPassword = $null
    if (-not $initialPassword) {
        # An Okta password policy can refuse a password that contains a part of the login or a
        # name, and one password serves every user here, so it may contain a part of nobody's.
        $forbidden = @(
            foreach ($row in $rows) {
                @($row.LoginPrefix -split '[^A-Za-z0-9]') + $row.FirstName + $row.LastName |
                    Where-Object { "$_".Length -ge 3 }
            }
        )
        $plainText = New-TestPassword -Length 16 -NotContaining $forbidden
        $generatedPassword = ConvertTo-TestSecureString -PlainText $plainText
        $initialPassword = $generatedPassword
    }
    $plainPassword = ConvertFrom-TestSecureString -SecureString $initialPassword

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaUserResult'
        TotalUsers = $rows.Count
        CreatedUsers = 0
        UpdatedUsers = 0
        Users = @()
        GeneratedPassword = $null
        PasswordFile = $null
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # Manager is a display name and managerId a login, so the whole file has to be in hand
    # before the first user is built, not just the first $UserCount rows.
    $allRows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    $displayNameByLogin = @{}
    foreach ($row in $allRows) { $displayNameByLogin[$row.LoginPrefix] = $row.DisplayName }

    # Resolved once. A user's type can only be set at creation, so a row naming a type that
    # does not exist is worth failing loudly on rather than silently creating a default user.
    try {
        $userTypeIdByKey = @{}
        if (@($rows | Where-Object { $_.PSObject.Properties['OktaUserType'] -and $_.OktaUserType })) {
            foreach ($type in (Get-OktaSeededObject -Type UserTypes -Connection $connection -ErrorAction Stop)) {
                $userTypeIdByKey[$type.name] = $type.id
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $created = [System.Collections.Generic.List[object]]::new()

    # Whether a user of this run may hold its password. True from the first creation that is sent,
    # not from the first that succeeds: one whose answer was lost, or that Okta refuses only when it
    # is sent again after an error, may have made the user.
    $passwordInUse = $false

    foreach ($row in $rows) {
        $login = '{0}@{1}' -f $row.LoginPrefix, $connection.EmailDomain

        $userProfile = [ordered]@{
            login = $login
            email = $login
            firstName = $row.FirstName
            lastName = $row.LastName
            displayName = $row.DisplayName
            nickName = $row.NickName
            title = $row.Title
            userType = $row.UserType
            department = $row.Department
            division = $row.Division
            organization = $row.Organization
            costCenter = $row.CostCenter
            employeeNumber = $row.EmployeeNumber
            mobilePhone = $row.MobilePhone
            primaryPhone = $row.PrimaryPhone
            streetAddress = $row.StreetAddress
            city = $row.City
            state = $row.State
            zipCode = $row.ZipCode
            countryCode = $row.CountryCode
            preferredLanguage = $row.PreferredLanguage
            locale = $row.Locale
            timezone = $row.Timezone

            labSeedTag = $connection.SeedTag
            labBadgeId = $row.LabBadgeId
            labClearanceLevel = $row.LabClearanceLevel
            labIsContractor = [bool]::Parse($row.LabIsContractor)
            labCostCenterOwner = $row.LabCostCenterOwner
        }

        if ($row.MiddleName) { $userProfile.middleName = $row.MiddleName }
        if ($row.HonorificPrefix) { $userProfile.honorificPrefix = $row.HonorificPrefix }

        if ($row.ManagerLoginPrefix) {
            $userProfile.managerId = '{0}@{1}' -f $row.ManagerLoginPrefix, $connection.EmailDomain
            $userProfile.manager = $displayNameByLogin[$row.ManagerLoginPrefix]
        }

        # Compared against empty string rather than tested for truth. A risk score of zero is
        # a legitimate value and falsy in PowerShell, and dropping it silently is exactly the
        # bug this attribute exists to expose.
        if ($row.LabRiskScore -ne '') { $userProfile.labRiskScore = [int]$row.LabRiskScore }
        if ($row.LabContractEndDate) { $userProfile.labContractEndDate = $row.LabContractEndDate }

        $entitlements = @($row.LabEntitlements -split ';' | Where-Object { $_ })
        if ($entitlements.Count -gt 0) { $userProfile.labEntitlements = $entitlements }

        # Attributes that live only on the Contractor type's schema. Sending them to a default
        # user is a 400, so they follow the type rather than being set unconditionally.
        if ($row.PSObject.Properties['OktaUserType'] -and $row.OktaUserType) {
            if ($row.LabAgencyName) { $userProfile.labAgencyName = $row.LabAgencyName }
            if ($row.LabPurchaseOrder) { $userProfile.labPurchaseOrder = $row.LabPurchaseOrder }
        }

        $lifecycle = if ($SkipLifecycleStates) { 'Active' } else { $row.LifecycleState }

        if (-not $PSCmdlet.ShouldProcess($login, "Create Okta user ($lifecycle)")) { continue }

        $action = 'create'
        try {
            # Only a 404 says that there is no such user. After any other failure this one is left out,
            # because a user that is there would be sent for creation instead of being updated.
            $existingArgs = @{
                Method = 'GET'
                Path = "/api/v1/users/$([uri]::EscapeDataString($login))"
                IgnoreStatus = 404
                ErrorAction = 'Stop'
            }
            $existing = Invoke-OktaRequest @existingArgs

            if ($existing) {
                $action = 'update'
                # A partial profile update. Okta merges rather than replaces here, which is
                # what makes a re-run after a half-finished seed safe.
                $requestArgs = @{
                    Method = 'POST'
                    Path = "/api/v1/users/$($existing.id)"
                    Body = @{ profile = $userProfile }
                }
                $user = Invoke-OktaRequest @requestArgs
                $result.UpdatedUsers++
                Write-Verbose "Updated $login"
            } else {
                $activate = ($lifecycle -ne 'Staged')
                $body = @{
                    profile = $userProfile
                    credentials = @{ password = @{ value = $plainPassword } }
                }

                if ($row.PSObject.Properties['OktaUserType'] -and $row.OktaUserType) {
                    $typeName = Get-OktaUserTypeName -Prefix $connection.Prefix -UserTypeKey $row.OktaUserType
                    if (-not $userTypeIdByKey.ContainsKey($typeName)) {
                        throw ("No user type '$typeName' is proved to be the seed's. If none exists, " +
                            'run New-OktaUserType first. If one does, it is somebody else''s: rename ' +
                            'or delete it by hand.')
                    }
                    $body.type = @{ id = $userTypeIdByKey[$typeName] }
                }

                $requestArgs = @{
                    Method = 'POST'
                    Path = '/api/v1/users'
                    Query = @{ activate = $activate.ToString().ToLowerInvariant() }
                    Body = $body
                }
                $passwordInUse = $true
                $user = Invoke-OktaRequest @requestArgs
                $result.CreatedUsers++
                Write-Verbose "Created $login ($lifecycle)"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action $login`: $($_.Exception.Message)"
                ErrorId = 'OktaUserNotCreated'
                TargetObject = $login
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        if ($lifecycle -eq 'Suspended' -and $user.status -ne 'SUSPENDED') {
            try {
                $null = Invoke-OktaRequest -Method POST -Path "/api/v1/users/$($user.id)/lifecycle/suspend"
                $user.status = 'SUSPENDED'
            } catch {
                $errorArgs = @{
                    Message = "User '$login' exists, but could not be suspended: $($_.Exception.Message)"
                    ErrorId = 'OktaUserNotSuspended'
                    TargetObject = $login
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }

        $created.Add([PSCustomObject]@{
                PSTypeName = 'OktaUser'
                Id = $user.id
                Login = $login
                DisplayName = $row.DisplayName
                Status = $user.status
            })
    }

    $result.Users = $created.ToArray()

    # A run that only updated users has a password that opens nothing.
    if ($generatedPassword -and $passwordInUse) {
        $result.GeneratedPassword = $generatedPassword
        $saveArgs = @{
            Password = $generatedPassword
            ExportPasswordFile = $ExportPasswordFile
            ResultReturned = $PassThru
        }
        $result.PasswordFile = Save-TestUserPassword @saveArgs
    }

    Write-Verbose ("Users: $($result.CreatedUsers) created, $($result.UpdatedUsers) updated, " +
        "$($result.Errors.Count) failed")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
