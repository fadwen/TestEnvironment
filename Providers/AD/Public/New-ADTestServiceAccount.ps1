function New-ADTestServiceAccount {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates Active Directory test service accounts from CSV data
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestServiceAccountResult')]
    param(
        [Parameter()]
        [switch]$PassThru,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$GlobalVault,

        [Parameter()]
        [switch]$ExportPasswordFile,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$ExportFilePath
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestServiceAccount - CorrelationId: $correlationId"

        if ($GlobalVault) {
            Write-Warning $script:ADTestGlobalVaultWarning
        }

        # Get data paths
        $dataPath = Get-ADTestDataPath
        $serviceAccountsCSV = Join-Path -Path $dataPath -ChildPath "ADServiceAccounts.csv"

        # Verify prerequisites
        if (-not (Test-Path -LiteralPath $serviceAccountsCSV)) {
            throw "ADServiceAccounts.csv not found at: $dataPath"
        }

        # Get domain information
        $domain = Get-ADTestDomain

        # Counters
        $serviceAccountsCreated = 0
        $serviceAccountsSkipped = 0
        $principalNamesUpdated = 0
        $delegationsUpdated = 0
        $errors = [System.Collections.Generic.List[string]]::new()
        $ownersNotFound = [System.Collections.Generic.List[string]]::new()
        $passwordExports = [System.Collections.Generic.List[object]]::new()
    }

    process {
        # {prefix} and {zone} in an SPN become the session's prefix and the seed's forward
        # DNS zone, so a principal name resolves to a computer this module created.
        $spnArgs = @{ Prefix = (Get-ADTestSeedMarker).Prefix; ZoneName = (Get-ADTestSeedZone).Forward }

        # The error for each account that failed, written once the passwords are kept and the
        # result is out. Written where it happened, it ended the step there for a caller whose
        # preference is Stop: the accounts made so far stayed in the domain with their passwords
        # kept nowhere, and a later run could not make them again because it skips an account
        # that exists.
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        $results = $null
        try {
            Write-TestMessage -Message "Creating Active Directory Test Service Accounts" -Type Header
            Write-TestMessage -Message "Loading service account data from CSV..." -Type Info

            # Import service account data
            $serviceAccounts = @(Import-Csv -LiteralPath $serviceAccountsCSV)
            Write-Verbose "Loaded $($serviceAccounts.Count) service accounts from CSV"

            $totalAccounts = $serviceAccounts.Count
            $currentAccount = 0

            Write-TestMessage -Message "Processing $totalAccounts service accounts..." -Type Info

            # An account that exists is skipped below, also when its manager was deleted and made again.
            $seedPrefix = (Get-ADTestSeedMarker).Prefix
            $ownerRows = @(foreach ($serviceAccount in $serviceAccounts) {
                    [PSCustomObject]@{
                        Label = $serviceAccount.SamAccountName
                        Name = '{0}{1}' -f $seedPrefix, $serviceAccount.Name
                        Owner = $serviceAccount.Manager
                    }
                })
            $ownerArgs = @{
                Row = $ownerRows
                ObjectClass = 'user'
                Container = 'ServiceAccounts'
                Attribute = 'manager'
            }
            $ownerUpdate = Update-ADTestOwner @ownerArgs
            foreach ($failure in $ownerUpdate.Failures) {
                $errors.Add($failure.Exception.Message)
                $passOn.Add($failure)
            }

            foreach ($serviceAccount in $serviceAccounts) {
                $currentAccount++
                $percentComplete = ($currentAccount / $totalAccounts) * 100

                Write-Progress -Activity "Creating Service Accounts" -Status ("Processing " +
                    "$($serviceAccount.SamAccountName)") -PercentComplete $percentComplete

                # Only an account that this row tried to create can be one that it left half-created.
                $creationTried = $false
                try {
                    # Skip if service account already exists. Stop fails only a lookup that could not
                    # be made, which is no answer and costs the row; no match is no error.
                    $existingAccount = Get-ADUser -Filter ("SamAccountName -eq " +
                        "'$($serviceAccount.SamAccountName)'") -ErrorAction Stop
                    if ($existingAccount) {
                        Write-Verbose "Service account $($serviceAccount.SamAccountName) already exists, skipping"
                        $serviceAccountsSkipped++

                        # It can stand without its names: version 1.0.0 gave it none, and one can be
                        # taken away. An earlier run kept it when the domain refused its delegation.
                        # The names come first, because a delegation names one of them.
                        if ($serviceAccount.ServicePrincipalNames) {
                            $template = $serviceAccount.ServicePrincipalNames
                            $nameArgs = @{
                                SamAccountName = $serviceAccount.SamAccountName
                                Attribute = 'servicePrincipalName'
                                PrincipalName = @(Resolve-ADTestSeedTemplate -Template $template @spnArgs)
                            }
                            $update = Update-ADTestPrincipalName @nameArgs
                            if ($update.Updated) { $principalNamesUpdated++ }
                            if ($update.Failure) {
                                Add-TestStepFailure -ErrorList $errors -Message $update.Failure
                            }
                        }
                        if ($serviceAccount.DelegateTo) {
                            $template = $serviceAccount.DelegateTo
                            $delegationArgs = @{
                                SamAccountName = $serviceAccount.SamAccountName
                                Attribute = 'msDS-AllowedToDelegateTo'
                                PrincipalName = @(Resolve-ADTestSeedTemplate -Template $template @spnArgs)
                            }
                            $update = Update-ADTestPrincipalName @delegationArgs
                            if ($update.Updated) { $delegationsUpdated++ }
                            if ($update.Failure) {
                                Add-TestStepFailure -ErrorList $errors -Message $update.Failure
                            }
                        }
                        continue
                    }

                    # A service account is not a person, so it takes the prefix even though the
                    # seeded human users do not. On the name and display name only: it is a user
                    # object, and a user's sAMAccountName is capped at 20 characters, which
                    # 'ZZ-TEST-' plus a service account name overruns.
                    #
                    # Computed here rather than just before the account is created, because the
                    # password has to know the name it is being made for. See below.
                    $seed = Get-ADTestSeedMarker
                    $prefixedName = '{0}{1}' -f $seed.Prefix, $serviceAccount.Name

                    # Generate cryptographically secure password. The plain form exists only
                    # to build the SecureString below; the export entry holds the SecureString,
                    # and the documentation writer is what reads it back for an operator.
                    #
                    # The password may not contain any three-letter-or-longer token of the
                    # account's own display name, nor its sAMAccountName: Windows complexity
                    # refuses those and reports it as "the password does not meet the length,
                    # complexity, or history requirement of the domain", naming none of the
                    # three. Every seeded account carries the token TEST from the prefix, and
                    # several carry a three-letter word of their own - Web, SQL, API, CRM, ERP,
                    # Dev, Log - which is exactly the length most likely to appear by chance.
                    #
                    # Measured across sixty thousand generated passwords, that refused about one
                    # seed run in three hundred: seen once in a day of runs, on svc-webapp, which
                    # the same measurement puts joint-first for likelihood.
                    $tokenArgs = @{
                        DisplayName = $prefixedName
                        SamAccountName = $serviceAccount.SamAccountName
                    }
                    $forbidden = Get-ADTestNameToken @tokenArgs
                    $password = New-TestPassword -Length 16 -NotContaining $forbidden
                    $securePassword = ConvertTo-TestSecureString -PlainText $password

                    # The entry for the export. Built here and added to the list only once the
                    # account exists, further down: an account skipped for a missing OU, or one
                    # whose creation failed and was removed again, has no password to keep, and
                    # the vault, the file and the count in the warning all read that list.
                    #
                    # Kept in a variable, not discarded. This used to call the builder and
                    # throw the result away, which did two things: the password documentation
                    # had nothing to write, so it never wrote any; and the entry object went to
                    # the output stream instead, so -PassThru returned twenty-five of them
                    # followed by the results object. The caller then read .PasswordData off
                    # an array, got a null per entry, and the export refused the collection.
                    $newPasswordExportEntryArgs1 = @{
                        ServiceAccountName = $serviceAccount.SamAccountName
                        Password = $securePassword
                        Description = $serviceAccount.Description
                    }
                    $passwordExportEntry = New-ADTestPasswordExportEntry @newPasswordExportEntryArgs1

                    # Get manager if specified. One who is not seeded is no error, because -Tier Core
                    # leaves managers out on purpose. A lookup that failed is: the account is not
                    # created, so the next run makes it with its manager.
                    $manager = $null
                    $hasManager = $true
                    if (-not [string]::IsNullOrWhiteSpace($serviceAccount.Manager)) {
                        # Handle both DN format (CN=Name) and plain name format
                        $managerName = $serviceAccount.Manager
                        if ($managerName.StartsWith('CN=')) {
                            $managerName = $managerName.Substring(3)  # Remove 'CN=' prefix
                        }

                        # Scoped to the seed OU, so a real account sharing the display name is
                        # never linked to a seeded object.
                        $userArgs = @{
                            Filter = "Name -eq '$($managerName.Replace("'", "''"))'"
                            SearchBase = "OU=$($script:ADTestRootName),$($domain.DomainDN)"
                            ErrorAction = 'Stop'
                        }
                        try {
                            $manager = Get-ADUser @userArgs
                        } catch {
                            if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                        }
                        $hasManager = $null -ne $manager
                    }

                    # Determine OU path
                    $ouPath = "OU=ServiceAccounts,OU=$($script:ADTestRootName),$($domain.DomainDN)"

                    # Verify OU exists
                    try {
                        Get-ADOrganizationalUnit -Identity $ouPath -ErrorAction Stop | Out-Null
                    } catch {
                        if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                        # A preview of a domain that has no seed yet has no unit either.
                        if (-not $WhatIfPreference) {
                            $message = ("OU not found: $ouPath. Skipping service account creation for " +
                                "$($serviceAccount.SamAccountName). Please ensure OU structure is created " +
                                'first.')
                            Add-TestStepFailure -ErrorList $errors -Message $message
                            continue
                        }
                    }

                    # Generate dynamic email address
                    $dynamicEmail = if ([string]::IsNullOrWhiteSpace($serviceAccount.mail)) {
                        "$($serviceAccount.SamAccountName)@$($domain.DNSName)"
                    } else {
                        "$($serviceAccount.mail)@$($domain.DNSName)"
                    }

                    $accountParams = @{
                        Name = $prefixedName
                        SamAccountName = $serviceAccount.SamAccountName
                        UserPrincipalName = "$($serviceAccount.SamAccountName)@$($domain.DNSName)"
                        EmailAddress = $dynamicEmail
                        GivenName = $serviceAccount.GivenName
                        Surname = $serviceAccount.Surname
                        DisplayName = $prefixedName

                        # Description stays exactly what the CSV says; the seed tag goes in
                        # adminDescription, which nothing else in the directory writes.
                        Description = $serviceAccount.Description
                        OtherAttributes = @{ adminDescription = $seed.Tag }
                        Department = $serviceAccount.Department
                        Title = $serviceAccount.Title
                        Office = $serviceAccount.Office
                        StreetAddress = $serviceAccount.StreetAddress
                        City = $serviceAccount.City
                        State = $serviceAccount.State
                        PostalCode = $serviceAccount.PostalCode
                        AccountPassword = $securePassword
                        Enabled = $true
                        CannotChangePassword = $true
                        PasswordNeverExpires = $true
                        Path = $ouPath
                    }

                    # A service principal name is what makes a service account reachable over
                    # Kerberos, and it is what a Kerberoasting review looks for. Eight of the
                    # seeded accounts hold one and the rest hold none, which is the proportion
                    # a real domain has and gives a review something to discriminate on. The
                    # host part names a seeded server inside the seed's own DNS zone.
                    if ($serviceAccount.ServicePrincipalNames) {
                        $template = $serviceAccount.ServicePrincipalNames
                        $accountParams.ServicePrincipalNames = @(
                            Resolve-ADTestSeedTemplate -Template $template @spnArgs)
                    }

                    # Add manager if found (only add parameter if manager exists)
                    if ($manager) {
                        $accountParams.Manager = $manager.DistinguishedName
                        Write-Verbose "Setting manager for $($serviceAccount.SamAccountName): $($manager.Name)"
                    } else {
                        Write-Verbose "No manager specified or found for $($serviceAccount.SamAccountName)"
                    }

                    # Create service account
                    if ($PSCmdlet.ShouldProcess($serviceAccount.SamAccountName, "Create AD Service Account")) {
                        Write-Verbose "Creating service account: $($serviceAccount.SamAccountName)"
                        $creationTried = $true
                        $newAccount = New-ADUser @accountParams -PassThru

                        # Set additional properties that require the account to exist
                        Set-ADUser -Identity $newAccount.DistinguishedName -SmartcardLogonRequired $false

                        # These accounts are NOT denied interactive logon. The previous code
                        # built an array of SeDeny*LogonRight names here and then discarded
                        # it, so the comment claimed a hardening step that never ran. Those
                        # are LSA account rights, not AD attributes: they are granted per
                        # machine, so a domain-wide equivalent means a GPO ("Deny log on
                        # locally" and friends) with these accounts as members, not anything
                        # New-ADUser or Set-ADUser can express. Left as a documented gap
                        # rather than a line of code that looks like it does the job.
                        Write-Verbose ("Service account $($serviceAccount.SamAccountName) " +
                            'created; deny-logon rights are not applied - see the GPO note')

                        # Constrained delegation, set after creation because the attribute
                        # is not one New-ADUser accepts. Only constrained: unconstrained
                        # delegation is a live weakness rather than inert test data, so this
                        # module never seeds it and there is no switch to ask for it.
                        if ($serviceAccount.DelegateTo) {
                            $template = $serviceAccount.DelegateTo
                            $delegationArgs = @{
                                SamAccountName = $serviceAccount.SamAccountName
                                Attribute = 'msDS-AllowedToDelegateTo'
                                PrincipalName = @(Resolve-ADTestSeedTemplate -Template $template @spnArgs)
                                NewAccount = $newAccount.DistinguishedName
                                # Asked for with the account.
                                Confirm = $false
                            }
                            $update = Update-ADTestPrincipalName @delegationArgs
                            if ($update.Failure) {
                                Add-TestStepFailure -ErrorList $errors -Message $update.Failure
                            }
                        }

                        Write-Verbose "Service account $($serviceAccount.SamAccountName) created successfully"
                        $passwordExports.Add($passwordExportEntry)
                        $serviceAccountsCreated++
                        if (-not $hasManager) { $ownersNotFound.Add($serviceAccount.SamAccountName) }
                    } else {
                        Write-TestInformation ("Would create service account: " +
                            "$($serviceAccount.SamAccountName)") -ForegroundColor Green
                    }
                } catch {
                    # Recorded and cleaned up first, reported last: nothing below may depend on
                    # what the caller wants done with an error.
                    $failure = $_
                    $accountError = ("Service account creation error for $($serviceAccount.SamAccountName): " +
                        "$($failure.Exception.Message)")
                    $errors.Add($accountError)
                    $notCreatedMessage = ("Failed to create service account $($serviceAccount.SamAccountName): " +
                        "$($failure.Exception.Message)")
                    $notCreated = [System.InvalidOperationException]::new($notCreatedMessage, $failure.Exception)
                    $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                            $notCreated, 'ADTestServiceAccountNotCreated',
                            $failure.CategoryInfo.Category, $serviceAccount.SamAccountName))

                    # A New-ADUser that is refused on the password still creates the object.
                    # Verified against a live domain: the account exists afterwards with no
                    # password set. Left in place it poisons every later run, because the
                    # existence check at the top of this loop then skips it as already made -
                    # so the account stays passwordless and unreported for good. Anything this
                    # step half-created is therefore removed, leaving the next run a clean
                    # attempt rather than a silent skip.
                    # The tag is read here rather than taken from the loop, because a failure
                    # early enough would leave $seed unset and an ownership test of $null
                    # against a missing adminDescription would pass on an object nobody tagged.
                    #
                    # Not asked for a row that failed before New-ADUser, nor for one that the directory
                    # refused because the account exists: what the cleanup would find then is a complete
                    # account of an earlier seed, whose password is in a vault or a file.
                    #
                    # The whole cleanup is in a try of its own. A lookup that throws here, as
                    # one does when the controller has stopped answering, would otherwise leave
                    # the loop and take the passwords of every account already made with it.
                    $orphanFound = $false
                    $canBeOrphan = $creationTried -and $failure.CategoryInfo.Category -ne 'ResourceExists'
                    try {
                        $ownTag = (Get-ADTestSeedMarker).Tag
                        if ($canBeOrphan -and -not [string]::IsNullOrWhiteSpace($ownTag)) {
                            $userArgs = @{
                                Filter = ("SamAccountName -eq " +
                                    "'$($serviceAccount.SamAccountName)'")
                                Properties = 'adminDescription'
                                ErrorAction = 'Stop'
                            }
                            $orphan = Get-ADUser @userArgs
                            if ($orphan -and $orphan.adminDescription -eq $ownTag) {
                                $orphanFound = $true
                                Remove-ADUser -Identity $orphan -Confirm:$false -ErrorAction Stop
                                Write-Verbose ("Removed the half-created account " +
                                    "$($serviceAccount.SamAccountName) so the next run can retry it")
                            }
                        }
                    } catch {
                        # Two different things to go and look at. A lookup that failed has found
                        # no account, and when the controller is down there is one such line for
                        # each remaining account, none of which was made.
                        $cleanupFailure = if ($orphanFound) {
                            'Could not remove the half-created account'
                        } else {
                            'Could not check whether a half-created account was left behind for'
                        }
                        $accountError = ("$cleanupFailure $($serviceAccount.SamAccountName): " +
                            "$($_.Exception.Message)")
                        $errors.Add($accountError)
                    }
                }
            }

            Write-Progress -Activity "Creating Service Accounts" -Status "Complete" -PercentComplete 100 -Completed

            if ($ownersNotFound.Count -gt 0) {
                Write-ADTestOwnerWarning -Name $ownersNotFound.ToArray() -What 'service account'
            }

            # Keep the passwords where the caller asked: a vault, a file, or neither. Nothing is
            # written to disk unless -ExportPasswordFile was given.
            $keepParams = @{
                PasswordData = $passwordExports.ToArray()
                UseSecretStore = $UseSecretStore
                VaultName = $VaultName
                ExportPasswordFile = $ExportPasswordFile
                ResultReturned = $PassThru
                CorrelationId = $correlationId
            }
            if ($VaultPassword) {
                $keepParams.VaultPassword = $VaultPassword
            }
            if ($ExportFilePath) {
                $keepParams.ExportFilePath = $ExportFilePath
            }
            $kept = Save-ADTestServiceAccountPassword @keepParams
            $passwordFile = $kept.PasswordFile
            $secretStoreResult = $kept.SecretStoreResult

            # Create summary
            $results = @{
                PSTypeName = 'ADTestServiceAccountResult'
                CorrelationId = $correlationId
                TotalAccounts = $totalAccounts
                CreatedAccounts = $serviceAccountsCreated
                SkippedAccounts = $serviceAccountsSkipped
                OwnersUpdated = @($ownerUpdate.Updated).Count
                OwnersNotFound = $ownersNotFound.ToArray()
                PrincipalNamesUpdated = $principalNamesUpdated
                DelegationsUpdated = $delegationsUpdated
                PasswordData = $passwordExports.ToArray()
                PasswordFile = if ($passwordFile) { $passwordFile } else { $null }
                SecretStoreResult = if ($secretStoreResult) { $secretStoreResult } else { $null }
                PasswordsKept = $kept.Kept
                PasswordsStored = $kept.StoredCount
                UseSecretStore = $UseSecretStore
                VaultName = if ($UseSecretStore) { $VaultName } else { $null }
                Errors = $errors.ToArray()
            }

            # The summary, when no result was asked for. The result itself is written after
            # this try.
            if (-not $PassThru) {
                Write-TestMessage -Message "Service Account Creation Summary" -Type Success
                Write-TestInformation "  Accounts Created: $($results.CreatedAccounts)" -ForegroundColor Green
                Write-TestInformation "  Accounts Skipped: $($results.SkippedAccounts)" -ForegroundColor Yellow
                if ($results.OwnersUpdated -gt 0) {
                    Write-TestInformation "  Managers Updated: $($results.OwnersUpdated)" -ForegroundColor Green
                }
                if ($results.PrincipalNamesUpdated -gt 0) {
                    $nameLine = "  Principal Names Updated: $($results.PrincipalNamesUpdated)"
                    Write-TestInformation $nameLine -ForegroundColor Green
                }
                if ($results.DelegationsUpdated -gt 0) {
                    $delegationLine = "  Delegations Updated: $($results.DelegationsUpdated)"
                    Write-TestInformation $delegationLine -ForegroundColor Green
                }

                if ($results.PasswordData.Count -gt 0) {
                    Write-TestInformation "  Passwords Generated: $($results.PasswordData.Count)" -ForegroundColor Cyan
                    # Where they went, and nothing about a result object: this branch returns
                    # none. The warning from Save-ADTestServiceAccountPassword says what to do
                    # when they went nowhere.
                    if ($kept.Stored) {
                        Write-TestInformation "  Passwords Stored In Vault: $VaultName" -ForegroundColor Green
                    } elseif ($kept.StoredCount -gt 0) {
                        $partial = "$($kept.StoredCount) of $($results.PasswordData.Count)"
                        Write-TestInformation "  Passwords Stored In Vault: $VaultName ($partial)" -ForegroundColor Yellow
                    }
                    if ($passwordFile) {
                        Write-TestInformation "  Password File (plain text): $passwordFile" -ForegroundColor Yellow
                    }
                    if (-not $kept.Kept -and $kept.StoredCount -eq 0) {
                        Write-TestInformation '  Passwords Kept: none' -ForegroundColor Yellow
                    }
                }

                if ($results.Errors.Count -gt 0) {
                    Write-TestInformation "  Errors: $($results.Errors.Count)" -ForegroundColor Red
                    $results.Errors | ForEach-Object { Write-TestInformation "    - $_" -ForegroundColor Red }
                }
            }

        } catch {
            Write-Error "Failed to create service accounts: $($_.Exception.Message)" -ErrorAction Stop
        }

        # The result, after the try: written inside it, an error from a command further down
        # the caller's pipeline would arrive in the catch above and be reported as this step's
        # failure, and the errors below would never be written.
        if ($PassThru -and $null -ne $results) {
            [PSCustomObject]$results
        }

        # After the try, so that an error a caller turns into a terminating one is this one and
        # not a second from the catch above, and after the passwords are kept and the result is
        # written, so that neither is lost to it.
        foreach ($record in $passOn) {
            $PSCmdlet.WriteError($record)
        }
    }

    end {
        Write-Verbose "Completed New-ADTestServiceAccount - CorrelationId: $correlationId"
    }
}
