function New-ADEnvironment {
    <#
    .SYNOPSIS
        Creates an Active Directory test environment: OUs, users, devices and groups

    .DESCRIPTION
        This function orchestrates the creation of a comprehensive AD test environment by:
        1. Creating the OU structure
        2. Creating user accounts from CSV data
        3. Creating device objects from CSV data
        4. Creating service accounts from CSV data (with optional SecretStore password storage),
           and the deny-logon policy that names them
        5. Creating security groups and assigning memberships
        6. Creating fine-grained password policies, applied to the groups
        7. Creating the DNS zones and the records for the devices
        8. Creating the edge-case states, only with -IncludeEdgeCase

        The steps are held as a table in dependency order, and every step is attempted, recorded
        and reported the same way. A step that throws, or that returns errors for some of its
        objects, is recorded as failed and the run goes on, unless the domain controller stopped
        answering during it, in which case the run stops and says so once. This is the main entry
        point for setting up the entire test environment.

        This command's own error for each failed step is written once every step has run and after
        the result, so -ErrorAction Stop changes nothing about which steps run. A step that wrote
        its result and then failed keeps that result, with the passwords the service account step
        generated. Under Continue a step also writes its own error for each object as it runs, so
        a failed object is named there and again in this command's error.

        Under Stop the first error ends the command once the result has gone: a pipeline or a
        variable named with -OutVariable has it, and a variable assigned from the call does not.

    .PARAMETER Skip
        Specify which components to skip during creation. Valid values:
        - OUStructure: Skip creating the OU structure (useful if it already exists)
        - Users: Skip creating user accounts
        - Devices: Skip creating device objects
        - ServiceAccounts: Skip creating service accounts
        - Groups: Skip creating security groups
        - PasswordPolicies: Skip creating fine-grained password policies
        - Dns: Skip creating the DNS zones and records

    .PARAMETER WhatIf
        Shows what would be created without making changes

    .PARAMETER ShowProgress
        Display detailed progress information during execution

    .PARAMETER PassThru
        Return the detailed results object. By default, only summary information is displayed.

    .PARAMETER UseSecretStore
        Use PowerShell SecretManagement/SecretStore modules to store service account passwords
        in a secure vault. Will install required modules if not present. A vault that refuses
        the passwords is reported with a warning; no file is written in its place.

    .PARAMETER VaultName
        Name of the secret vault to use when UseSecretStore is specified. Defaults to "ADTestEnvironment"

    .PARAMETER VaultPassword
        The password of the SecretStore, with -UseSecretStore. It opens a store that is locked, and a
        store that was never set up gets it as its password. Without it the default passwords of this
        module and the ones before it are tried on a locked store, and a new store has no password.
        Nothing prompts: a store that neither opens ends the step with an error. A store that exists
        without a password does not get one.

    .PARAMETER GlobalVault
        Has no effect, and writes a warning. SecretStore has no vault for all users of a computer:
        the vault is always that of the current user. Kept so that an existing call still binds.

    .PARAMETER AccountPassword
        The password of every user this run creates, as a SecureString. Without it the run
        generates one, a different one each time. The service accounts always get generated
        passwords of their own.

    .PARAMETER ExportPasswordFile
        Write the generated passwords, the one of the users and those of the service accounts,
        as plain text to one file in the current location, named TestAccountPW-<timestamp>.txt
        and restricted to the current user. Anyone who can open the file can read every password
        in it. Without this switch nothing is written to disk: the service account passwords go
        to the vault under -UseSecretStore, and otherwise the passwords exist only in the result
        that -PassThru returns, under Operations.Users.Results.GeneratedPassword and
        Operations.ServiceAccounts.Results.PasswordData. The password of the users is never in
        the vault. The switch has to be on the run that creates the accounts: a later run skips
        the accounts that exist. A run that kept the passwords nowhere warns, and says what to do. Under
        -ErrorAction Stop a variable assigned from the call does not receive the result of a run in which a
        step failed, and there is no warning for that: use this switch, or name the variable with
        -OutVariable.

    .PARAMETER Tier
        Seed only the Core users (the eleven people every provider holds) or only the Bulk users
        (the three hundred generated for volume). Both by default. Every other object type is
        hand-designed and seeded whole; a group rule that names a person left out simply finds
        nobody.

    .EXAMPLE
        New-ADEnvironment

        Creates the complete test environment

    .EXAMPLE
        New-ADEnvironment -UseSecretStore

        Creates the complete test environment with service account passwords stored in SecretStore vault

    .EXAMPLE
        $vaultPass = Read-Host -Prompt 'Vault password' -AsSecureString
        New-ADEnvironment -UseSecretStore -VaultName "ProdVault" -VaultPassword $vaultPass

        Creates the environment with passwords stored in a custom named vault

    .EXAMPLE
        New-ADEnvironment -ExportPasswordFile

        Creates the environment and writes every generated password to a plain-text file

    .EXAMPLE
        $labPassword = Read-Host -Prompt 'Password for the seeded users' -AsSecureString
        New-ADEnvironment -AccountPassword $labPassword

        Creates the environment with a password of your own on every seeded user

    .EXAMPLE
        New-ADEnvironment -WhatIf

        Shows what would be created without making changes

    .EXAMPLE
        New-ADEnvironment -Skip Devices,Groups

        Creates only OUs, users, and service accounts

    .EXAMPLE
        New-ADEnvironment -Skip ServiceAccounts

        Creates OUs, users, devices, and groups but skips service accounts

    .EXAMPLE
        New-ADEnvironment -Skip OUStructure,Users,Devices,ServiceAccounts,Groups -WhatIf

        Shows what would happen if all components were skipped (essentially a no-op)

    .PARAMETER IncludeEdgeCase
        Also runs New-ADTestEdgeCase, which creates the awkward directory states the CSV data
        cannot express. Off by default and separate from -Skip, because it writes access
        control entries and plants a SID that resolves to nothing.

    .INPUTS
        None.

    .OUTPUTS
        ADEnvironmentResult. Only when -PassThru is supplied: CorrelationId, StartTime, EndTime,
        Duration, Summary with the operation counts, and Operations with each step's Attempted,
        Success and Results.

    .NOTES
        Author: Jeffrey Stuhr

        REQUIREMENTS:
        - Active Directory PowerShell module
        - Domain administrator privileges
        - CSV data files in Data folder

        SECRETSTORE FEATURES:
        - Use -UseSecretStore to store service account passwords in an encrypted vault
        - Automatically installs required SecretManagement/SecretStore modules if not present
        - Creates computer-level vault for shared access (when run as administrator)
        - Retrieve passwords later using Get-ADTestPasswordFromVault function


    .LINK
        New-ADTestOUStructure
        New-ADTestUser
        New-ADTestDevice
        New-ADTestServiceAccount
        New-ADTestSecurityGroups
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADEnvironmentResult')]
    param(
        [ValidateSet('OUStructure', 'Users', 'Devices', 'ServiceAccounts', 'Groups',
            'PasswordPolicies', 'Dns')]
        [string[]]$Skip = @(),

        [Parameter()]
        [switch]$ShowProgress,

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
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        # Opt-in, and deliberately not part of -Skip. -Skip turns off things that are on by
        # default; this turns on something that is off by default, because it writes access
        # control entries and plants a SID that resolves to nothing. That should be asked
        # for, never inherited from a default.
        [Parameter()]
        [switch]$IncludeEdgeCase,

        [Parameter()]
        [ValidateNotNull()]
        [System.Security.SecureString]$AccountPassword
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADEnvironment - CorrelationId: $correlationId"

        if ($GlobalVault) {
            Write-Warning $script:ADTestGlobalVaultWarning
        }

        # Test prerequisites
        if (-not (Test-ADTestPrerequisite -CheckDataFiles)) {
            throw "Prerequisites not met for AD test environment creation"
        }
    }

    process {
        # Assigned before the try and written after it, the result first. Written inside, the first
        # record under an error preference of Stop would land in the catch and be reported a second
        # time as a failure of the whole command, and so would an error from a command further
        # down the caller's pipeline when the result reaches it.
        $results = $null
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        try {
            Write-TestMessage -Message "Active Directory Test Environment Creation" -Type Header

            $results = @{
                PSTypeName = 'ADEnvironmentResult'
                CorrelationId = $correlationId
                StartTime = Get-Date
                Operations = @{
                    OUStructure = @{ Attempted = $false; Success = $false; Results = $null }
                    Users = @{ Attempted = $false; Success = $false; Results = $null }
                    Devices = @{ Attempted = $false; Success = $false; Results = $null }
                    ServiceAccounts = @{ Attempted = $false; Success = $false; Results = $null }
                    Groups = @{ Attempted = $false; Success = $false; Results = $null }
                    PasswordPolicies = @{ Attempted = $false; Success = $false; Results = $null }
                    Dns = @{ Attempted = $false; Success = $false; Results = $null }
                    EdgeCases = @{ Attempted = $false; Success = $false; Results = $null }
                }
                Summary = @{
                    TotalOperations = 0
                    SuccessfulOperations = 0
                    FailedOperations = 0
                }
            }

            Write-Verbose "Skip contains: $($Skip -join ', ')"

            # Raised when the domain controller stops answering part way through. Every step
            # after it would fail the same way and report the same error once per object, so
            # the run stops and says why instead: twenty-five identical failures followed by
            # a half-built directory buries the one thing that went wrong.
            #
            # A hashtable rather than a plain variable because the script block below has to
            # be able to set it, and an assignment inside one makes a local copy.
            $seedState = @{ DirectoryLost = $false }
            $abortIfDirectoryLost = {
                param($stepName)
                if ($seedState.DirectoryLost) { return $true }
                if (Test-ADTestDirectoryReachable) { return $false }
                $seedState.DirectoryLost = $true
                Write-TestMessage -Message ("The domain controller stopped answering during " +
                    "$stepName. Stopping here rather than failing every remaining step against " +
                    'a directory that is not there. Nothing already created has been removed; ' +
                    'run Remove-TestEnvironment once it is back.') -Type Error
                return $true
            }

            # What the service account step does with the passwords it generates, bound here
            # rather than read inside the step's script block, so the parameters are visibly
            # used. The step keeps them itself, in the vault or the file the caller asked for,
            # and writes nothing to disk unless -ExportPasswordFile was given.
            $serviceAccountArguments = @{
                Confirm = $false
                PassThru = $true
                UseSecretStore = [bool]$UseSecretStore
                VaultName = $VaultName
                ExportPasswordFile = [bool]$ExportPasswordFile
            }
            if ($VaultPassword) { $serviceAccountArguments['VaultPassword'] = $VaultPassword }
            $edgeCasesWanted = [bool]$IncludeEdgeCase
            $userArguments = @{
                PassThru = $true
                ExportPasswordFile = [bool]$ExportPasswordFile
                Confirm = $false
            }
            if ($Tier) { $userArguments['Tier'] = $Tier }
            if ($AccountPassword) { $userArguments['AccountPassword'] = $AccountPassword }
            if ($ExportPasswordFile) {
                # One file for the passwords of both steps, chosen before either runs: a user step
                # that fails after it wrote the file returns no result to read the path from.
                $fileName = 'TestAccountPW-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss')
                $seedPasswordFile = Join-Path -Path (Get-Location).Path -ChildPath $fileName
                $userArguments['ExportFilePath'] = $seedPasswordFile
                $serviceAccountArguments['ExportFilePath'] = $seedPasswordFile
            }

            # The companion policy carries the deny-logon rights the service accounts are
            # documented to have and that New-ADUser cannot express. It only makes sense once
            # the accounts it names exist, so it runs right after them rather than as a step of
            # its own, only when the accounts step returned - not after it threw, and not
            # under -WhatIf, where nothing it could name exists. One account that failed does
            # not cost the others their policy, which names whoever is there. A failure is a warning:
            # the accounts are still valid test data without it, and the environment should
            # not fail over a policy. The call is made with Stop whatever the caller's preference,
            # so that its error arrives here, after its result, and is reported the same way each time.
            $denyLogonPolicy = {
                $policyCall = Invoke-TestResultCall -Call {
                    New-ADTestGroupPolicy -PassThru -Confirm:$false -ErrorAction Stop
                }
                $policyResult = $policyCall.Result
                if ($null -ne $policyResult) {
                    $results.Operations.ServiceAccounts.Policy = $policyResult
                    foreach ($policyWarning in @($policyResult.Warnings)) {
                        Write-Warning $policyWarning
                    }
                }
                if ($null -ne $policyCall.Failure) {
                    $policyState = 'not created'
                    if ($null -ne $policyResult -and $policyResult.Linked) {
                        $policyState = 'linked, but not complete'
                    } elseif ($null -ne $policyResult -and $policyResult.Created) {
                        $policyState = 'created, but not linked'
                    }
                    Write-Warning "Deny-logon policy ${policyState}: $($policyCall.Failure.Exception.Message)"
                }
            }

            # Each step is the same shape: announce, ask ShouldProcess, run, record, keep going.
            # Declared as data, as the Okta and Entra orchestrators are, so the order - the part
            # of this function that matters - is written once and read on one screen instead of
            # being inferred from eight copies of the same try/catch.
            #
            #   Key        the -Skip name and the key under Operations
            #   Title      announced when the step runs; Skipped names it in the skip message
            #   Target,    the ShouldProcess pair, so a -WhatIf transcript reads as it always has
            #   Action
            #   Run        the call; what it returns is the step's Results. Each has -Confirm:$false,
            #              or a step that was approved would ask again about every object it makes
            #   Failed     what the error names when the call throws
            #   Lost       what the abort message names when the domain controller stopped
            #              answering during the step; absent for the first, which is the first
            #              thing that touches the directory, and the last, which nothing follows
            #   Then       runs with the step's result, once it has one, before its errors are
            #              judged: also when the step wrote its result and then ended on an
            #              error of its own, as it does under an error preference of Stop
            #   After      runs after the step is recorded, when the call returned, whether or not
            #              it reported errors
            #   Wanted     an opt-in step runs only when this says so, and says why otherwise
            #   Report     what -ShowProgress writes, one line per string
            $steps = @(
                @{
                    Key = 'OUStructure'; Title = 'Step 1: Creating OU Structure'; Skipped = 'OU Structure'
                    Target = 'OU Structure'; Action = 'Create AD Test OU Structure'
                    Run = { New-ADTestOUStructure -PassThru -Confirm:$false }
                    Failed = 'OU Structure creation'
                    Report = { param($r)
                        "Created $($r.Created.Count) OUs"
                        if ($r.Errors.Count -gt 0) { "$($r.Errors.Count) errors encountered" }
                    }
                }
                @{
                    Key = 'Users'; Title = 'Step 2: Creating User Accounts'; Skipped = 'User Accounts'
                    Target = 'User Accounts'; Action = 'Create AD Test Users'
                    Run = { New-ADTestUser @userArguments }
                    Then = {
                        param($userResults)
                        $fileProperty = $userResults.PSObject.Properties['PasswordFile']
                        $generatedProperty = $userResults.PSObject.Properties['GeneratedPassword']
                        $hasFile = $null -ne $fileProperty -and $fileProperty.Value
                        if ($null -ne $generatedProperty -and $generatedProperty.Value -and
                            -not $hasFile -and -not $PassThru) {
                            # The step returned the password to this function, and it goes no
                            # further.
                            Write-TestUserPasswordWarning
                        }
                    }
                    Failed = 'User creation'; Lost = 'the users'
                    Report = {
                        param($r)
                        "Processed $($r.TotalUsers) users"
                        "Created $($r.CreatedUsers) new users"
                    }
                }
                @{
                    Key = 'Devices'; Title = 'Step 3: Creating Device Objects'; Skipped = 'Device Objects'
                    Target = 'Device Objects'; Action = 'Create AD Test Devices'
                    Run = { New-ADTestDevice -PassThru -Confirm:$false }
                    Failed = 'Device creation'; Lost = 'the devices'
                    Report = {
                        param($r)
                        "Processed $($r.TotalDevices) devices"
                        "Created $($r.CreatedDevices) new devices"
                    }
                }
                @{
                    Key = 'ServiceAccounts'; Title = 'Step 4: Creating Service Accounts'
                    Skipped = 'Service Accounts'
                    Target = 'Service Accounts'; Action = 'Create AD Test Service Accounts'
                    Run = { New-ADTestServiceAccount @serviceAccountArguments }
                    Then = {
                        param($serviceAccountResults)
                        # The step is always asked for its result, so its own warning says the
                        # passwords are in that result. Without -PassThru here the result goes
                        # no further than this function, and the passwords with it.
                        $generated = 0
                        if ($serviceAccountResults.PasswordData) {
                            $generated = @($serviceAccountResults.PasswordData).Count
                        }
                        if ($generated -gt 0 -and -not $serviceAccountResults.PasswordsKept -and
                            -not $PassThru -and -not $WhatIfPreference) {
                            # Not kept means no file holds them, so what is lost is what the
                            # vault did not take: all of them, or the rest of a partial store.
                            $stored = 0
                            $storedProperty = $serviceAccountResults.PSObject.Properties['PasswordsStored']
                            if ($null -ne $storedProperty) { $stored = [int]$storedProperty.Value }
                            $where = ('With -PassThru they are in ' +
                                'Operations.ServiceAccounts.Results.PasswordData of the result.')
                            if ($stored -gt 0) {
                                Write-Warning ('This run was not given -PassThru, so its result was not ' +
                                    "returned. The vault took $stored of the $generated service account " +
                                    "passwords; the other $($generated - $stored) were in that result " +
                                    "only and cannot be recovered. $where")
                            } else {
                                Write-Warning ('This run was not given -PassThru, so the result holding the ' +
                                    "$generated service account passwords was not returned and they cannot be " +
                                    "recovered. $where")
                            }
                        }
                    }
                    Failed = 'Service account creation'; Lost = 'the service accounts'
                    After = { & $denyLogonPolicy }
                    Report = { param($r)
                        "Processed $($r.TotalAccounts) service accounts"
                        "Created $($r.CreatedAccounts) new service accounts"
                        # Only when passwords were generated: a re-run creates none and never
                        # reaches the vault. The count is the step's own, which is there when
                        # the vault step threw and returned nothing as well.
                        if ($r.UseSecretStore -and @($r.PasswordData).Count -gt 0) {
                            $stored = 0
                            $storedProperty = $r.PSObject.Properties['PasswordsStored']
                            if ($null -ne $storedProperty) { $stored = [int]$storedProperty.Value }
                            "Stored $stored of $(@($r.PasswordData).Count) passwords in vault: $($r.VaultName)"
                        }
                        # Its own statement, so the path of a plain-text file is reported when
                        # the vault was used as well.
                        if ($r.PasswordFile) {
                            "Password file created: $($r.PasswordFile)"
                        }
                    }
                }
                @{
                    Key = 'Groups'; Title = 'Step 5: Creating Security Groups'; Skipped = 'Security Groups'
                    Target = 'Security Groups'; Action = 'Create AD Test Security Groups'
                    Run = { New-ADTestSecurityGroups -PassThru -Confirm:$false }
                    Failed = 'Security group creation'; Lost = 'the security groups'
                    Report = { param($r)
                        "Processed $($r.TotalGroups) groups"
                        "Created $($r.CreatedGroups) new groups"
                        "Added $($r.MembersAdded) group members"
                    }
                }
                # After the groups, because each policy is applied to one and a policy applied
                # to nothing governs nobody.
                @{
                    Key = 'PasswordPolicies'; Title = 'Step 6: Creating Password Policies'
                    Skipped = 'Password Policies'
                    Target = 'Password Policies'; Action = 'Create AD Fine-Grained Password Policies'
                    Run = { New-ADTestPasswordPolicy -PassThru -Confirm:$false }
                    Failed = 'Password policy creation'; Lost = 'the password policies'
                    Report = {
                        param($r)
                        "Created $($r.CreatedPolicies) policies, applied to $($r.SubjectsApplied) groups"
                    }
                }
                # After the devices, because a record is written for every device that carries
                # an address. A domain without the integrated DNS role reports a warning here
                # and the seeded computers simply do not resolve, which is what they did before
                # this step existed.
                @{
                    Key = 'Dns'; Title = 'Step 7: Creating DNS Zones and Records'; Skipped = 'DNS Zones'
                    Target = 'DNS Zones'; Action = 'Create AD Test DNS Zones and Records'
                    Run = { New-ADTestDnsZone -PassThru -ShowProgress:$ShowProgress -Confirm:$false }
                    Failed = 'DNS creation'; Lost = 'the DNS zones'
                    Report = { param($r) "Created $($r.ZonesCreated) zones, $($r.DeviceRecords) device records" }
                }
                # Last, because the delegation and orphaned-SID states attach to objects the
                # earlier steps create, and the ambiguous-name group has to be able to collide
                # with a directory that already exists. Opt-in, and deliberately not part of
                # -Skip: see the parameter.
                @{
                    Key = 'EdgeCases'; Title = 'Step 8: Creating Edge Cases'; Skipped = 'Edge Cases'
                    Target = 'Edge Cases'; Action = 'Create AD Test Edge Cases'
                    Wanted = { $edgeCasesWanted }
                    NotWanted = 'Step 8: Skipping Edge Cases (pass -IncludeEdgeCase to create them)'
                    Run = { New-ADTestEdgeCase -PassThru -Confirm:$false }
                    Failed = 'Edge case creation'
                    Report = { param($r) "Created $(@($r.Created).Count) edge case states" }
                }
            )

            # The orchestrator's own error for each step that failed, written once the result has
            # gone. The step's own error, when it ended on one, is kept as the inner exception.
            $newStepError = {
                param([string]$Message, $Cause)
                $inner = $null
                if ($null -ne $Cause) { $inner = $Cause.Exception }
                $exception = [System.InvalidOperationException]::new($Message, $inner)
                [System.Management.Automation.ErrorRecord]::new(
                    $exception, 'ADEnvironmentStepFailed', 'NotSpecified', $null)
            }

            $stepNumber = 0
            foreach ($step in $steps) {
                $stepNumber++
                $operation = $results.Operations[$step.Key]

                if ($step.ContainsKey('Wanted') -and -not (& $step.Wanted)) {
                    Write-TestMessage -Message $step.NotWanted -Type Info
                    continue
                }
                if ($step.Key -in $Skip) {
                    $testMessageArgs = @{
                        Message = "Step $stepNumber`: Skipping $($step.Skipped) (as requested)"
                        Type = 'Warning'
                    }
                    Write-TestMessage @testMessageArgs
                    continue
                }
                if ($seedState.DirectoryLost) {
                    Write-TestMessage -Message ("Step $stepNumber`: Not attempting $($step.Skipped); the domain " +
                        'controller stopped answering.') -Type Warning
                    continue
                }

                Write-TestMessage -Message $step.Title -Type Info
                $operation.Attempted = $true
                $results.Summary.TotalOperations++

                $returned = $false
                $called = $false
                $stepResult = $null
                $stepFailure = $null
                $stepErrors = @()
                if ($PSCmdlet.ShouldProcess($step.Target, $step.Action)) {
                    $called = $true
                    # The result and the error of a step that ends on one: under Stop the service
                    # account step does, after it wrote the passwords it generated.
                    $stepCall = Invoke-TestResultCall -Call $step.Run
                    $stepResult = $stepCall.Result
                    $stepFailure = $stepCall.Failure
                }

                if ($called -and $null -ne $stepResult) {
                    $operation.Results = $stepResult
                    $returned = $true

                    # A step that did not throw has not necessarily worked. Each one collects what
                    # it could not do in Errors and returns, so that one bad row does not cost the
                    # others. A step that wrote its result and then ended on its own error has
                    # that error in Errors too.
                    $stepErrors = @($stepResult.Errors | Where-Object { $_ })
                    if ($null -ne $stepFailure -and $stepErrors.Count -eq 0) {
                        $stepErrors = @($stepFailure.Exception.Message)
                    }
                    $operation.Success = $stepErrors.Count -eq 0
                    if ($operation.Success) {
                        $results.Summary.SuccessfulOperations++
                    } else {
                        $results.Summary.FailedOperations++
                    }

                    if ($step.Then) { & $step.Then $stepResult }

                    if ($ShowProgress) {
                        foreach ($line in @(& $step.Report $stepResult)) { Write-Verbose $line }
                    }
                } elseif ($called) {
                    # Every step is asked for its result, so one that writes none and ends on no
                    # error has not said what it did. That is a failure too, or the two counts
                    # would not add up and the summary would call the run complete.
                    $reason = 'The step returned no result.'
                    if ($null -ne $stepFailure) { $reason = $stepFailure.Exception.Message }
                    $operation.Results = $reason
                    $results.Summary.FailedOperations++
                    $stepMessage = "$($step.Failed) failed: $reason"
                    $passOn.Add((& $newStepError $stepMessage $stepFailure))
                    if ($step.Lost) { $null = & $abortIfDirectoryLost $step.Lost }
                }

                # Collected and written after the result, as New-EntraEnvironment does: under an
                # error preference of Stop the first error ends the command, and written here it
                # would end the seed before the later steps and before the result leaves.
                if ($stepErrors.Count -gt 0) {
                    if ($step.Lost) { $null = & $abortIfDirectoryLost $step.Lost }
                    $shown = @($stepErrors | Select-Object -First 5) -join '; '
                    if ($stepErrors.Count -gt 5) { $shown += "; and $($stepErrors.Count - 5) more" }
                    $stepMessage = "$($step.Failed) reported $($stepErrors.Count) error(s): $shown"
                    $passOn.Add((& $newStepError $stepMessage $stepFailure))
                }

                if ($step.After -and $returned -and -not $seedState.DirectoryLost) { & $step.After }
            }

            # Final Summary
            $results.EndTime = Get-Date
            $results.Duration = $results.EndTime - $results.StartTime

            Write-TestMessage -Message "Environment Creation Summary" -Type Header
            $completed = "Operations Completed: $($results.Summary.SuccessfulOperations)/" +
            "$($results.Summary.TotalOperations)"
            Write-TestInformation $completed -ForegroundColor Green
            Write-TestInformation "Duration: $($results.Duration.ToString('hh\:mm\:ss'))" -ForegroundColor Green

            if ($results.Summary.FailedOperations -gt 0) {
                Write-Warning "Failed Operations: $($results.Summary.FailedOperations)"
                Write-Warning "Check the results object for detailed error information."

                # Not "complete". A closing line that reports success regardless of what
                # happened is the last thing a person reads, and it was overriding the warnings
                # immediately above it. The Okta provider had the same line and a live run
                # there announced success over four failed steps.
                Write-TestMessage -Message ("Test environment creation finished with " +
                    "$($results.Summary.FailedOperations) failed operation(s).") -Type Error
            } else {
                Write-TestMessage -Message "Test environment creation complete!" -Type Success
            }

        } catch {
            Write-Error "Failed to create test environment: $($_.Exception.Message)" -ErrorAction Stop
        }

        if ($PassThru) {
            [PSCustomObject]$results
        }

        foreach ($record in $passOn) {
            $PSCmdlet.WriteError($record)
        }
    }

    end {
        Write-Verbose "Completed New-ADEnvironment - CorrelationId: $correlationId"
    }
}
