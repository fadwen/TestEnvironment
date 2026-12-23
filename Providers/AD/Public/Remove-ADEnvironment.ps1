function Remove-ADEnvironment {
    <#
    .SYNOPSIS
        Safely removes all AD test data created by the ADTestEnvironment module

    .DESCRIPTION
        Performs a complete cleanup of test data including users, devices, security groups,
        and optionally OUs. Includes safety checks and progress reporting.

        A container that does not exist holds nothing to remove, so a teardown of a domain that
        holds no seeded objects reports no error. A search that fails for any other reason is listed
        in Errors, because the step cannot know what it left behind. A DNS server that does not
        answer is listed only when the directory holds a seeded zone, or could not be asked, so a
        controller that does not run DNS is no error.

    .PARAMETER Keep
        Object types to leave in place: Users, Devices, ServiceAccounts, Groups,
        PasswordPolicies, GroupPolicies, Dns. Users also keeps the seeded contacts, the
        directory entries for people that are not accounts. Every other provider in this
        module has this parameter and Active Directory did not, so
        `Remove-TestEnvironment -Keep Users` worked against four directories and not the fifth.
        ServiceAccounts also leaves the vault and the passwords stored in it alone, because nothing
        can generate the password of an account that exists again. It is refused together with
        -ResetSecretStore, which would delete those passwords.

    .PARAMETER RemoveOUs
        Also removes the test OU structure (WARNING: This is destructive). An OU that this
        module cannot prove it created, or that still holds an object it cannot prove it created
        or an object of a type -Keep names, is left standing with a warning, and so is every OU
        above it. An OU is not removed on a search of its contents that failed; that is an error.

    .PARAMETER VaultName
        Name of the SecretStore vault to remove. Defaults to "ADTestEnvironment". The vault stays
        registered, with an error, when a secret this module stored in it could not be removed.
        Another run finishes once the cause is put right. A secret that can no longer be decrypted
        is never removed that way: Unregister-SecretVault drops the registration alone, and
        -ResetSecretStore empties the store.

    .PARAMETER VaultPassword
        Opens a SecretStore that is locked with a password of its own, so that the stored service
        account passwords can be removed. Without it this module's default password is tried, and
        those of the modules before it.

    .PARAMETER Force
        Skips the one confirmation question. Without it the command asks once whether to go
        ahead, and a session that cannot answer, such as a scheduled task or a CI runner, is
        taken as a refusal, so an unattended teardown needs -Force. -WhatIf still wins: with
        both, nothing is deleted.

    .PARAMETER ResetSecretStore
        Also deletes every secret in the user's SecretStore and leaves the store with no
        authentication, so it opens without a password. A locked store is reset as well, also when
        its password is not one that this module knows.
        WARNING: every SecretStore vault of the user shares that store, so this also deletes the
        secrets of other modules and tools. Refused together with -Keep ServiceAccounts.

    .PARAMETER GlobalVault
        Has no effect, and writes a warning. SecretStore has no vault for all users of a computer:
        the vault is always that of the current user. Kept so that an existing call still binds.

    .PARAMETER PassThru
        Returns detailed results object (default: summary only)

    .PARAMETER WhatIf
        Shows what would be removed without making changes

    .EXAMPLE
        Remove-ADEnvironment -WhatIf

        Shows what would be removed without making changes

    .EXAMPLE
        Remove-ADEnvironment -Keep Users, Groups -Force

        Removes the devices, service accounts, policies and DNS, leaving the people and the
        groups in place for a report that was already written against them

    .EXAMPLE
        Remove-ADEnvironment -RemoveOUs -Force

        Removes all test data including OUs and SecretStore vault without confirmation

    .EXAMPLE
        Remove-ADEnvironment -VaultName "CustomVault"

        Removes test data and a custom named vault

    .EXAMPLE
        Remove-ADEnvironment -VaultPassword $vaultPassword

        Removes test data and the vault, opening a SecretStore that has a password of its own

    .EXAMPLE
        Remove-ADEnvironment -ResetSecretStore -Force

        Removes test data and the vault, then deletes every secret in the SecretStore and leaves
        it with no authentication, without prompts

    .INPUTS
        None.

    .OUTPUTS
        ADTeardownResult. Only when -PassThru is supplied: the removal counts, TotalRemoved,
        Errors, OUsRequested, and Cancelled, which is true when the run was refused at the
        confirmation and nothing was removed.

    .NOTES
        Author: Jeffrey Stuhr

        WARNING: This function is destructive. Always test with -WhatIf first.

        SECRETSTORE CLEANUP:
        - Automatically removes SecretStore vaults created during environment setup
        - The secrets this module stored are permanently deleted; those of other tools are kept
        - -ResetSecretStore permanently deletes every secret in the store, whoever stored it
        - A locked store has to be opened first; one with a password of its own needs -VaultPassword
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('ADTeardownResult')]
    param(
        [Parameter()]
        [ValidateSet('Users', 'Devices', 'ServiceAccounts', 'Groups', 'PasswordPolicies',
            'GroupPolicies', 'Dns')]
        [string[]]$Keep = @(),

        [switch]$RemoveOUs,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = "ADTestEnvironment",

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [switch]$Force,
        [switch]$PassThru,

        [Parameter()]
        [switch]$ResetSecretStore,

        [Parameter()]
        [switch]$GlobalVault
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting Remove-ADEnvironment - CorrelationId: $correlationId"

        if ($GlobalVault) {
            Write-Warning $script:ADTestGlobalVaultWarning
        }

        # Module scope outlives the call, so a run that was cancelled would otherwise leave
        # this set and silently cancel the next one.
        $script:RemoveCancelled = $false

        # Refused before anything is read or deleted. One asks to keep the accounts and the other
        # to delete their passwords, and no later run could undo a wrong guess.
        if ($ResetSecretStore -and 'ServiceAccounts' -in $Keep) {
            $exception = [System.ArgumentException]::new(
                '-ResetSecretStore deletes every secret in the SecretStore, the passwords of the service ' +
                'accounts that -Keep ServiceAccounts keeps among them. Nothing was removed. Leave one of ' +
                'the two out.')
            $category = [System.Management.Automation.ErrorCategory]::InvalidArgument
            $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                    $exception, 'ADTestKeepAndResetSecretStore', $category, $Keep))
        }

        # Get domain information
        $domain = Get-ADTestDomain
        $seedRoot = "OU=$($script:ADTestRootName),$($domain.DomainDN)"

        # Safety check - confirm this is a test environment.
        #
        # Skipped under -WhatIf: a preview changes nothing, so asking someone to confirm before
        # being shown what would happen is backwards, and it made -WhatIf unusable from
        # anything non-interactive.
        #
        # The question goes through Confirm-TestTeardown, as on the teardowns that ask once: a session
        # that cannot answer, a scheduled task or a CI runner, is a refusal, so an unattended
        # teardown has to say -Force.
        if (-not $Force -and -not $WhatIfPreference) {
            $question = "This permanently deletes all test data seeded in $($domain.DNSName)."
            if ($RemoveOUs) {
                $question += ' -RemoveOUs also deletes the whole test OU structure.'
            }
            if ($ResetSecretStore) {
                $question += (' -ResetSecretStore also deletes every secret in your SecretStore, ' +
                    'including those of other modules and tools.')
            }

            $caption = 'Remove Active Directory test environment'
            if (-not (Confirm-TestTeardown -Cmdlet $PSCmdlet -Question $question -Caption $caption)) {
                Write-TestMessage -Message 'Teardown cancelled.' -Type Warning

                # A return inside begin{} ends the begin block and nothing else: process{}
                # still ran and deleted the whole environment, so this gate never stopped
                # anything. It printed "Operation cancelled by user", removed all 1,120 seeded
                # objects, reported no errors, and handed back Cancelled = $true.
                #
                # The decision is recorded instead, and process{} honours it.
                $script:RemoveCancelled = $true
            }
        }

        # One confirmation covers the whole run.
        #
        # This is what the guards below used to express as "$Force -or $manuallyConfirmed -or
        # ShouldProcess(...)", and that short-circuit was a serious bug: with -Force the first
        # operand was true, ShouldProcess was never consulted, and -WhatIf was ignored -
        # "Remove-ADEnvironment -RemoveOUs -Force -WhatIf" really deleted the directory.
        #
        # Suppressing ConfirmPreference instead keeps the intent (ask once, not once per
        # object) while leaving ShouldProcess as the single gate, so -WhatIf always wins and
        # emits the standard "What if:" line for every object.
        $ConfirmPreference = 'None'

        # Counters
        $script:UsersRemoved = 0
        $script:ContactsRemoved = 0
        $script:DevicesRemoved = 0
        $script:GroupsRemoved = 0
        $script:OUsRemoved = 0
        $script:PoliciesRemoved = 0
        $script:GroupPoliciesRemoved = 0
        $script:DnsZonesRemoved = 0
        $script:VaultsRemoved = 0
        $script:SecretsRemoved = 0
        $script:Errors = [System.Collections.Generic.List[string]]::new()
    }

    process {
        # The one place the confirmation gate is enforced. Returning from begin{} did not
        # reach here, which is exactly how a cancelled run still emptied the directory.
        if ($script:RemoveCancelled) {
            # Emitted only under -PassThru, exactly like the completed path. The old code
            # returned its hashtable either way, so a cancelled run put an object on the
            # pipeline that a caller of the same command with the same switches would never
            # otherwise see.
            if ($PassThru) {
                return [PSCustomObject]@{
                    PSTypeName = 'ADTeardownResult'
                    CorrelationId = $correlationId
                    Cancelled = $true
                    UsersRemoved = 0
                    ContactsRemoved = 0
                    DevicesRemoved = 0
                    GroupsRemoved = 0
                    OUsRemoved = 0
                    PoliciesRemoved = 0
                    GroupPoliciesRemoved = 0
                    DnsZonesRemoved = 0
                    VaultsRemoved = 0
                    SecretsRemoved = 0
                    OUsRequested = $RemoveOUs
                    Errors = @()
                    TotalRemoved = 0
                }
            }
            return
        }

        # What every search below does with an error. A container that is not there holds nothing to
        # remove, and that is not an error: a domain that was torn down already gives a clean
        # result. Any other failure means the step does not know what it left behind, so the
        # result has to say so.
        $reportFailedSearch = {
            param(
                [System.Management.Automation.ErrorRecord]$Failure,
                [string]$Subject,
                [string]$Label
            )

            if (Test-ADTestNotFoundError -ErrorRecord $Failure) {
                Write-Verbose "No $Subject found: the container is not there"
            } else {
                Write-Warning "Error searching for ${Subject}: $($Failure.Exception.Message)"
                $script:Errors.Add("$Label search error: $($Failure.Exception.Message)")
            }
        }

        # Says whether a step's module could be loaded. The import is tried on its own, because a
        # file that is not found means "not installed" here and nowhere else: the same exception
        # from a removal is a removal that failed.
        $importStepModule = {
            param([string]$ModuleName, [string]$Label)

            try {
                Import-Module -Name $ModuleName -ErrorAction Stop -Verbose:$false
                $true
            } catch [System.IO.FileNotFoundException] {
                Write-Verbose "The $ModuleName module is not available - skipping its step"
                $false
            } catch {
                Write-Warning "Failed to load the $ModuleName module: $($_.Exception.Message)"
                $script:Errors.Add("$Label removal error: $($_.Exception.Message)")
                $false
            }
        }

        try {
            Write-TestMessage -Message "Removing Active Directory Test Environment" -Type Header

            # Anything of ours that is no longer where we put it. The sweeps below all search the
            # seeded container, so an object moved out of it becomes unmanaged - created by this
            # module, invisible to its teardown, and left behind for somebody to find by hand.
            # That is not hypothetical: a faulty run once left 296 seeded accounts in the default
            # Users container, and clearing them took a query written by hand.
            #
            # The tag makes this safe to do domain-wide. Only objects carrying it are named, and
            # they are only ever reported here - removal still happens in the typed sweeps below,
            # which know how to deal with each class.
            #
            # The password settings objects carry the tag and are not under the seed OU, because the
            # directory keeps them in a container of its own. They were not moved, and their own
            # step below removes them or keeps them.
            $strayFilter = "(adminDescription=$((Get-ADTestSeedMarker).Tag))"
            $policyContainer = ",CN=Password Settings Container,CN=System,$($domain.DomainDN)"
            # A failure here is reported and the sweeps still run: they do not depend on this.
            $strays = @()
            try {
                $strays = @(
                    Get-ADObject -LDAPFilter $strayFilter -SearchBase $domain.DomainDN -ErrorAction Stop |
                        Where-Object {
                            $_.DistinguishedName -notlike "*$seedRoot" -and
                            -not $_.DistinguishedName.EndsWith($policyContainer,
                                [System.StringComparison]::OrdinalIgnoreCase)
                        }
                )
            } catch {
                & $reportFailedSearch $_ 'seeded objects outside the seed OU' 'Moved object'
            }

            if ($strays.Count -gt 0) {
                Write-Warning ("$($strays.Count) seeded object(s) carry the seed tag but sit outside " +
                    "OU=$($script:ADTestRootName). They were created by this module and moved since. " +
                    'Listed below; remove them by hand or move them back and re-run.')
                foreach ($stray in $strays) {
                    Write-Warning "  $($stray.ObjectClass): $($stray.DistinguishedName)"
                }
            }

            # Step 1: Remove Test Users
            if ('Users' -notin $Keep) {
                Write-TestMessage -Message "Removing test users..." -Type Info
                try {
                    # Remove all users from TestData OU structure (excluding built-in accounts)
                    $ownedQuery = @{
                        Filter = '*'
                        SearchBase = $seedRoot
                        Properties = 'adminDescription'
                        ErrorAction = 'Stop'
                    }
                    # A service account is a user object under OU=ServiceAccounts inside the seed
                    # root. Step 3 removes those and honours -Keep ServiceAccounts, so this sweep
                    # leaves them out: it would otherwise delete a kept account, and delete every
                    # other one twice and count it twice.
                    $serviceAccountSuffix = ",OU=ServiceAccounts,$seedRoot"
                    $testUsers = @(Get-ADUser @ownedQuery |
                            Select-ADTestOwnedObject -Kind user |
                            Where-Object {
                                -not $_.DistinguishedName.EndsWith($serviceAccountSuffix,
                                    [System.StringComparison]::OrdinalIgnoreCase)
                            })

                    foreach ($user in $testUsers) {
                        if ($PSCmdlet.ShouldProcess($user.Name, "Remove AD User")) {
                            try {
                                Remove-ADUser -Identity $user.DistinguishedName -Confirm:$false -ErrorAction Stop
                                Write-Verbose "Removed user: $($user.Name)"
                                $script:UsersRemoved++
                            } catch {
                                Write-Warning "Failed to remove user $($user.Name): $($_.Exception.Message)"
                                $script:Errors.Add("User removal error: $($user.Name)")
                            }
                        }
                    }
                } catch {
                    & $reportFailedSearch $_ 'test users' 'User'
                }
            }

            # Step 2: Remove Test Devices
            if ('Devices' -notin $Keep) {
                Write-TestMessage -Message "Removing test devices..." -Type Info
                try {
                    # Remove all devices from TestData OU structure
                    $ownedQuery = @{
                        Filter = '*'
                        SearchBase = $seedRoot
                        Properties = 'adminDescription'
                        ErrorAction = 'Stop'
                    }
                    $testDevices = @(Get-ADComputer @ownedQuery |
                            Select-ADTestOwnedObject -Kind computer)

                    foreach ($device in $testDevices) {
                        if ($PSCmdlet.ShouldProcess($device.Name, "Remove AD Computer")) {
                            try {
                                Remove-ADComputer -Identity $device.DistinguishedName -Confirm:$false -ErrorAction Stop
                                Write-Verbose "Removed device: $($device.Name)"
                                $script:DevicesRemoved++
                            } catch {
                                Write-Warning "Failed to remove device $($device.Name): $($_.Exception.Message)"
                                $script:Errors.Add("Device removal error: $($device.Name)")
                            }
                        }
                    }
                } catch {
                    & $reportFailedSearch $_ 'test devices' 'Device'
                }
            }

            # Step 3: Remove Test Service Accounts
            if ('ServiceAccounts' -notin $Keep) {
                Write-TestMessage -Message "Removing test service accounts..." -Type Info
                try {
                    # Remove all service accounts from ServiceAccounts OU
                    $svcQuery = @{
                        Filter = '*'
                        SearchBase = "OU=ServiceAccounts,$seedRoot"
                        ErrorAction = 'Stop'
                        Properties = 'adminDescription'
                    }
                    $testServiceAccounts = @(Get-ADUser @svcQuery |
                            Select-ADTestOwnedObject -Kind 'service account')

                    foreach ($serviceAccount in $testServiceAccounts) {
                        if ($PSCmdlet.ShouldProcess($serviceAccount.Name, "Remove AD Service Account")) {
                            try {
                                $removeAccountArgs = @{
                                    Identity = $serviceAccount.DistinguishedName
                                    Confirm = $false
                                    ErrorAction = 'Stop'
                                }
                                Remove-ADUser @removeAccountArgs
                                Write-Verbose "Removed service account: $($serviceAccount.Name)"
                                $script:UsersRemoved++
                            } catch {
                                Write-Warning ("Failed to remove service account $($serviceAccount.Name): " +
                                    "$($_.Exception.Message)")
                                $script:Errors.Add("Service account removal error: $($serviceAccount.Name)")
                            }
                        }
                    }
                } catch {
                    & $reportFailedSearch $_ 'test service accounts' 'Service account'
                }
            }

            # Step 4: Remove Test Security Groups
            if ('Groups' -notin $Keep) {
                Write-TestMessage -Message "Removing test security groups..." -Type Info
                try {
                    # Searched across the whole of OU=TestData, not just OU=Groups.
                    #
                    # The users sweep above already works this way; groups did not, so any group
                    # living outside OU=Groups survived a teardown that was not given -RemoveOUs.
                    # The edge case groups are the concrete case - they sit under OU=EdgeCases -
                    # but it applies to anything placed elsewhere in the tree later.
                    $ownedQuery = @{
                        Filter = '*'
                        SearchBase = $seedRoot
                        Properties = 'adminDescription'
                        ErrorAction = 'Stop'
                    }
                    $testGroups = @(Get-ADGroup @ownedQuery |
                            Select-ADTestOwnedObject -Kind group)

                    foreach ($group in $testGroups) {
                        if ($PSCmdlet.ShouldProcess($group.Name, "Remove AD Group")) {
                            try {
                                Remove-ADGroup -Identity $group.DistinguishedName -Confirm:$false -ErrorAction Stop
                                Write-Verbose "Removed group: $($group.Name)"
                                $script:GroupsRemoved++
                            } catch {
                                Write-Warning "Failed to remove group $($group.Name): $($_.Exception.Message)"
                                $script:Errors.Add("Group removal error: $($group.Name)")
                            }
                        }
                    }
                } catch {
                    & $reportFailedSearch $_ 'test groups' 'Group'
                }
            }

            # Step 4a: Remove seeded contacts
            #
            # A contact is neither a user nor a computer, so no sweep above finds it, and the
            # edge case contact used to go only when -RemoveOUs deleted its OU recursively. A
            # teardown without -RemoveOUs left it behind, a member of a group that was gone.
            # Kept with the users, because a contact is a person's entry in the directory.
            if ('Users' -notin $Keep) {
                Write-TestMessage -Message "Removing test contacts..." -Type Info
                try {
                    $contactQuery = @{
                        LDAPFilter = '(objectClass=contact)'
                        SearchBase = $seedRoot
                        Properties = 'adminDescription'
                        ErrorAction = 'Stop'
                    }
                    $testContacts = @(Get-ADObject @contactQuery |
                            Select-ADTestOwnedObject -Kind contact)

                    foreach ($contact in $testContacts) {
                        if ($PSCmdlet.ShouldProcess($contact.Name, "Remove AD Contact")) {
                            try {
                                Remove-ADObject -Identity $contact.DistinguishedName -Confirm:$false -ErrorAction Stop
                                Write-Verbose "Removed contact: $($contact.Name)"
                                $script:ContactsRemoved++
                            } catch {
                                Write-Warning "Failed to remove contact $($contact.Name): $($_.Exception.Message)"
                                $script:Errors.Add("Contact removal error: $($contact.Name)")
                            }
                        }
                    }
                } catch {
                    & $reportFailedSearch $_ 'test contacts' 'Contact'
                }
            }

            # Step 4b: Remove edge case password settings objects
            #
            # A password settings object lives in CN=Password Settings Container,CN=System,
            # not under OU=TestData, so it is the one thing outside the tree that a recursive
            # OU delete cannot reach.
            #
            # Claimed by the tag, not by the name. This used to match 'EdgeCase*' and delete
            # whatever came back, which is exactly the rule the rest of this provider refuses:
            # a policy an administrator happened to name 'EdgeCase Quarterly Review' would
            # have been deleted by a test teardown. Every policy this module creates carries
            # ZZ-TEST-seed in adminDescription, so that is what is asked for; one that does
            # not is reported and left standing, the same as any other untagged object.
            if ('PasswordPolicies' -notin $Keep) {
                Write-TestMessage -Message "Removing password settings objects..." -Type Info
                try {
                    $seedTag = (Get-ADTestSeedMarker).Tag
                    $policyArgs = @{
                        Filter = '*'
                        Properties = 'adminDescription'
                        ErrorAction = 'Stop'
                    }
                    $policies = @(Get-ADFineGrainedPasswordPolicy @policyArgs)
                    $testPolicies = @($policies | Where-Object { $_.adminDescription -eq $seedTag })
                    $untagged = @($policies |
                            Where-Object { $_.Name -like 'EdgeCase*' -and $_.adminDescription -ne $seedTag })
                    foreach ($stray in $untagged) {
                        Write-Warning ("The password settings object '$($stray.Name)' looks like one of " +
                            "this module's but does not carry $seedTag in adminDescription, so it cannot " +
                            'be proved to be ours. Leaving it alone.')
                    }

                    foreach ($policy in $testPolicies) {
                        if ($PSCmdlet.ShouldProcess($policy.Name, "Remove AD Fine-Grained Password Policy")) {
                            try {
                                $adFineGrainedPasswordPolicyArgs = @{
                                    Identity = $policy.DistinguishedName
                                    Confirm = $false
                                    ErrorAction = 'Stop'
                                }
                                Remove-ADFineGrainedPasswordPolicy @adFineGrainedPasswordPolicyArgs
                                Write-Verbose "Removed password settings object: $($policy.Name)"
                                $script:PoliciesRemoved++
                            } catch {
                                Write-Warning ("Failed to remove password policy $($policy.Name): " +
                                    "$($_.Exception.Message)")
                                $script:Errors.Add("Password policy removal error: $($policy.Name)")
                            }
                        }
                    }
                } catch {
                    & $reportFailedSearch $_ 'password settings objects' 'Password policy'
                }
            }

            # The companion deny-logon policy lives in CN=Policies,CN=System, so like the
            # password settings objects above it is outside OU=TestData and a recursive OU
            # delete cannot reach it. Removed before the OUs so the link is unwound while
            # its target still exists, rather than leaving an orphaned policy behind.
            #
            # Matched on the marker in the comment as well as the name: deleting a GPO is
            # not recoverable, and a real policy that happened to share the name must not
            # be removed by a test teardown.
            if ('GroupPolicies' -notin $Keep -and (& $importStepModule 'GroupPolicy' 'Group Policy')) {
                Write-TestMessage -Message "Removing test Group Policy objects..." -Type Info
                try {
                    $policy = Get-ADTestPolicySetting -DomainDN $domain.DomainDN
                    $testGpo = $null
                    try {
                        $testGpo = Get-GPO -Name $policy.Name -ErrorAction Stop
                    } catch {
                        & $reportFailedSearch $_ 'test Group Policy object' 'Group Policy'
                    }

                    if (-not $testGpo) {
                        Write-Verbose 'No test Group Policy to remove'
                    } elseif (-not (Test-ADTestSeededPolicy -Policy $testGpo -Setting $policy)) {
                        $skipMsg = "A GPO named '$($policy.Name)' exists but does not carry " +
                        'this module marker, so it was left alone'
                        Write-Warning $skipMsg
                        $script:Errors.Add($skipMsg)
                    } elseif ($PSCmdlet.ShouldProcess($policy.Name, 'Remove Group Policy object')) {
                        # Unlink first where the target still exists. Remove-GPO drops the links
                        # too, but doing it explicitly keeps the intent readable and survives a
                        # partially removed OU tree. A target that is gone raises an error that
                        # -ErrorAction does not silence, and it must not keep the policy alive.
                        # Nor does a link that could not be read, which is only worth a warning:
                        # Remove-GPO still runs, and reports its own failure.
                        $inheritance = $null
                        try {
                            $inheritance = Get-GPInheritance -Target $policy.LinkTarget -ErrorAction Stop
                        } catch {
                            if (Test-ADTestNotFoundError -ErrorRecord $_) {
                                Write-Verbose "Nothing to unlink: $($policy.LinkTarget) is not there"
                            } else {
                                Write-Warning ("Could not read the Group Policy links on " +
                                    "$($policy.LinkTarget): $($_.Exception.Message)")
                            }
                        }
                        if ($inheritance -and @($inheritance.GpoLinks |
                                    Where-Object { $_.DisplayName -eq $policy.Name }).Count -gt 0) {
                            $gpLinkArgs = @{
                                Guid = $testGpo.Id
                                Target = $policy.LinkTarget
                                ErrorAction = 'SilentlyContinue'
                                ErrorVariable = 'gpLinkFailure'
                            }
                            Remove-GPLink @gpLinkArgs |
                                Out-Null
                            # Remove-GPO below drops the link with the policy, so a link that
                            # could not be removed here is not an error; the line only has to
                            # say what happened.
                            if (@($gpLinkFailure).Count -gt 0) {
                                Write-Verbose ("Could not unlink from $($policy.LinkTarget): " +
                                    "$(@($gpLinkFailure)[0].Exception.Message)")
                            } else {
                                Write-Verbose "Unlinked from $($policy.LinkTarget)"
                            }
                        }

                        Remove-GPO -Guid $testGpo.Id -ErrorAction Stop
                        $script:GroupPoliciesRemoved++
                        Write-Verbose "Removed Group Policy: $($policy.Name)"
                    }
                } catch {
                    Write-Warning "Failed to remove test Group Policy: $($_.Exception.Message)"
                    $script:Errors.Add("Group Policy removal error: $($_.Exception.Message)")
                }

            }

            # The seed's own DNS zones, removed whole: a zone takes every record in it, so
            # nothing is deleted one name at a time. Only a zone carrying the seed tag in
            # adminDescription is ours; the domain's own zone never matches, and a zone that
            # shares the seed's name without the tag is reported and left standing.
            if ('Dns' -notin $Keep -and (& $importStepModule 'DnsServer' 'DNS zone')) {
                Write-TestMessage -Message "Removing seeded DNS zones..." -Type Info
                try {
                    $seedTag = (Get-ADTestSeedMarker).Tag
                    $zone = Get-ADTestSeedZone -Domain $domain
                    $dnsTarget = @{}
                    if ($script:ADConnection -and $script:ADConnection.PSObject.Properties['Server'] -and
                        $script:ADConnection.Server) {
                        $dnsTarget['ComputerName'] = $script:ADConnection.Server
                    }

                    foreach ($zoneName in @($zone.Forward, $zone.Reverse)) {
                        $adTestDnsZoneObjectArgs = @{
                            ZoneName = $zoneName
                            DomainDN = $domain.DomainDN
                            ForestDN = $domain.ForestDN
                        }
                        $dnsZone = $null
                        $serverFailure = $null
                        try {
                            $dnsZone = Get-DnsServerZone -Name $zoneName @dnsTarget -ErrorAction Stop
                        } catch {
                            if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { $serverFailure = $_ }
                        }
                        if (-not $dnsZone -and -not $serverFailure) {
                            continue
                        }

                        # Asked in both cases: the tag on the directory object is what proves a zone
                        # the server lists, and when the server did not answer, which a controller
                        # that does not run DNS never does, it says whether a zone was left behind.
                        try {
                            $zoneObject = Get-ADTestDnsZoneObject @adTestDnsZoneObjectArgs
                        } catch {
                            Write-Warning ("The DNS zone '$zoneName' was not removed if it is there, because " +
                                "its directory object could not be looked up: $($_.Exception.Message)")
                            $script:Errors.Add("DNS zone search error: $zoneName")
                            continue
                        }

                        if ($serverFailure) {
                            if ($zoneObject -and $zoneObject.adminDescription -eq $seedTag) {
                                Write-Warning ("The DNS zone '$zoneName' was not removed, because the DNS " +
                                    "server did not answer: $($serverFailure.Exception.Message)")
                                $script:Errors.Add("DNS zone search error: $zoneName")
                            } else {
                                Write-Verbose "The DNS server did not answer, and no seeded $zoneName exists"
                            }
                            continue
                        }

                        if (-not $zoneObject -or $zoneObject.adminDescription -ne $seedTag) {
                            Write-Warning ("The DNS zone '$zoneName' exists but does not carry $seedTag in " +
                                'adminDescription, so this module cannot prove it created it. Leaving it alone.')
                            continue
                        }

                        if ($PSCmdlet.ShouldProcess($zoneName, 'Remove DNS zone')) {
                            try {
                                Remove-DnsServerZone -Name $zoneName -Force @dnsTarget -ErrorAction Stop
                                Write-Verbose "Removed DNS zone: $zoneName"
                                $script:DnsZonesRemoved++

                                # Creating a child zone leaves a delegation in the parent, and
                                # removing the child does not take it with it. Left behind it
                                # is an NS record in the domain's own zone pointing at a zone
                                # that no longer exists, which is exactly the kind of litter
                                # this module promises not to leave.
                                $domainSuffix = ".$($domain.DNSName)"
                                if ($zoneName.EndsWith($domainSuffix, [StringComparison]::OrdinalIgnoreCase)) {
                                    $label = $zoneName.Substring(0, $zoneName.Length - $domain.DNSName.Length - 1)
                                    try {
                                        $findArgs = @{
                                            ZoneName = $domain.DNSName
                                            Name = $label
                                            RRType = 'NS'
                                            ErrorAction = 'Stop'
                                        }
                                        $delegation = $null
                                        try {
                                            $delegation = Get-DnsServerResourceRecord @findArgs @dnsTarget
                                        } catch {
                                            if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
                                            Write-Verbose "No delegation for $label in $($domain.DNSName)"
                                        }
                                        if ($delegation) {
                                            $removeArgs = @{
                                                ZoneName = $domain.DNSName
                                                Name = $label
                                                RRType = 'NS'
                                                Force = $true
                                                ErrorAction = 'Stop'
                                            }
                                            Remove-DnsServerResourceRecord @removeArgs @dnsTarget
                                            Write-Verbose ("Removed the delegation for $label from " +
                                                "$($domain.DNSName)")
                                        }
                                    } catch {
                                        Write-Warning ("The zone $zoneName was removed but its delegation in " +
                                            "$($domain.DNSName) was not: $($_.Exception.Message)")
                                        $script:Errors.Add("DNS delegation removal error: $label")
                                    }
                                }
                            } catch {
                                Write-Warning "Failed to remove DNS zone ${zoneName}: $($_.Exception.Message)"
                                $script:Errors.Add("DNS zone removal error: $zoneName")
                            }
                        }
                    }
                } catch {
                    Write-Warning "Failed to remove the seeded DNS zones: $($_.Exception.Message)"
                    $script:Errors.Add("DNS zone removal error: $($_.Exception.Message)")
                }
            }

            # Step 5: Remove OUs (if requested)
            if ($RemoveOUs) {
                Write-TestMessage -Message "Removing test OU structure..." -Type Info

                if ($RemoveOUs) {
                    try {
                        # Remove OUs in reverse hierarchical order
                        $ouRemovalOrder = @(
                            "OU=Administrative,OU=Groups,$seedRoot",
                            "OU=Resource,OU=Groups,$seedRoot",
                            "OU=Device,OU=Groups,$seedRoot",
                            "OU=Location,OU=Groups,$seedRoot",
                            "OU=Role,OU=Groups,$seedRoot",
                            "OU=Department,OU=Groups,$seedRoot",
                            "OU=Groups,$seedRoot",
                            "OU=Workstations,OU=Devices,$seedRoot",
                            "OU=Servers,OU=Devices,$seedRoot",
                            "OU=Printers,OU=Devices,$seedRoot",
                            "OU=Mobile,OU=Devices,$seedRoot",
                            "OU=Devices,$seedRoot",
                            "OU=ServiceAccounts,$seedRoot"
                        )

                        # Add edge case OUs (dynamically discovered, deepest first).
                        #
                        # These hold the states New-ADTestEdgeCase creates. Two of them - a
                        # delegated access control entry and a planted orphaned SID - live in
                        # security descriptors rather than being objects, so they are only
                        # really gone once the OUs holding them are gone. Discovered rather
                        # than hardcoded so an edge case added later is still cleaned up, and
                        # sorted by depth so children are removed before their parents.
                        try {
                            $edgeCaseRoot = "OU=$($script:ADTestEdgeCaseOUName),$seedRoot"

                            # -SearchBase includes the base itself, so this returns the
                            # EdgeCases root along with its children and no separate entry
                            # for it is needed.
                            $edgeQuery = @{
                                Filter = '*'
                                SearchBase = $edgeCaseRoot
                                ErrorAction = 'Stop'
                            }
                            $edgeOUs = @(Get-ADOrganizationalUnit @edgeQuery |
                                    Sort-Object { ($_.DistinguishedName -split ',').Count } -Descending)

                            # Prepended in one go. Prepending inside a foreach reverses the
                            # sort - each item lands in front of the previous one - which put
                            # the root first and left every child entry to be logged as
                            # "already removed" after the recursive delete had taken it.
                            if ($edgeOUs.Count -gt 0) {
                                $ouRemovalOrder = @($edgeOUs.DistinguishedName) + $ouRemovalOrder
                            }
                        } catch {
                            & $reportFailedSearch $_ 'edge case OUs' 'Edge case OU'
                        }

                        # Add department/user OUs (dynamically discovered)
                        try {
                            $userOUQuery = @{
                                Filter = '*'
                                SearchBase = "OU=Users,$seedRoot"
                                ErrorAction = 'Stop'
                            }
                            $userOUs = Get-ADOrganizationalUnit @userOUQuery
                            foreach ($userOU in $userOUs) {
                                if ($userOU.DistinguishedName -ne "OU=Users,$seedRoot") {
                                    $ouRemovalOrder = @($userOU.DistinguishedName) + $ouRemovalOrder
                                }
                            }
                        } catch {
                            & $reportFailedSearch $_ 'user department OUs' 'User OU'
                        }

                        # Add the main structure OUs
                        $ouRemovalOrder += @(
                            "OU=Users,$seedRoot",
                            $seedRoot
                        )

                        # -Keep has to hold here as well: -Recursive deletes a kept object with
                        # its container just as it deletes a foreign one, and a kept object
                        # carries the tag, so the ownership check below lets it through. A kept
                        # object is one of the kinds the steps above leave alone for that -Keep
                        # value: Users keeps people and contacts, ServiceAccounts the user
                        # objects under OU=ServiceAccounts, Devices computers, Groups groups.
                        $seedTag = (Get-ADTestSeedMarker).Tag
                        $serviceAccountOU = ",OU=ServiceAccounts,$seedRoot"
                        $isKept = {
                            param($item)
                            $classProperty = $item.PSObject.Properties['ObjectClass']
                            $class = if ($null -ne $classProperty) { [string]$classProperty.Value } else { '' }
                            $isServiceAccount = $class -eq 'user' -and $item.DistinguishedName.EndsWith(
                                $serviceAccountOU, [System.StringComparison]::OrdinalIgnoreCase)
                            ($isServiceAccount -and 'ServiceAccounts' -in $Keep) -or
                            ($class -eq 'user' -and -not $isServiceAccount -and 'Users' -in $Keep) -or
                            ($class -eq 'contact' -and 'Users' -in $Keep) -or
                            ($class -eq 'computer' -and 'Devices' -in $Keep) -or
                            ($class -eq 'group' -and 'Groups' -in $Keep)
                        }

                        foreach ($ouPath in $ouRemovalOrder) {
                            try {
                                # Looked up before ShouldProcess. The list holds every container the seed
                                # can create, and a domain seeded without devices, or one already torn
                                # down, lacks some: asking first put containers that are not there to the
                                # operator under -Confirm and listed them under -WhatIf.
                                # A unit that is not there throws, and the catch below tells that
                                # from a lookup that failed.
                                $unitArgs = @{
                                    Identity = $ouPath
                                    Properties = 'adminDescription'
                                    ErrorAction = 'Stop'
                                }
                                $unit = Get-ADOrganizationalUnit @unitArgs
                                if (-not $unit) {
                                    Write-Verbose "OU not found (already removed): $ouPath"
                                    continue
                                }

                                # The unit needs the proof as much as what is in it: the searches
                                # above find every unit under OU=Users and the edge cases, and one
                                # somebody else made there can be empty.
                                if (-not ($unit | Select-ADTestOwnedObject -Kind 'organisational unit')) {
                                    continue
                                }

                                # -Recursive deletes whatever is still inside, which would
                                # undo the ownership check the sweeps above just applied: a
                                # group this module refused to delete would die anyway when
                                # its container went. Verified against a live domain, where
                                # exactly that happened - teardown warned that it was
                                # sparing an object and then removed it seconds later.
                                #
                                # So an organisational unit still holding anything untagged
                                # is left standing, along with its contents. That makes
                                # -RemoveOUs best-effort rather than absolute, which is the
                                # correct trade: an incomplete teardown is recoverable and a
                                # deleted production group is not.
                                #
                                # A search that fails must not read as a unit with nothing foreign
                                # in it, so it stops here and the unit stays.
                                $adObjectArgs = @{
                                    Filter = '*'
                                    SearchBase = $ouPath
                                    Properties = 'adminDescription'
                                    ErrorAction = 'Stop'
                                }
                                $contents = @(
                                    Get-ADObject @adObjectArgs |
                                        Where-Object { $_.DistinguishedName -ne $ouPath }
                                )
                                $foreign = @($contents | Where-Object { $_.adminDescription -ne $seedTag })
                                $keptHere = @($contents | Where-Object {
                                        $_.adminDescription -eq $seedTag -and (& $isKept $_)
                                    })

                                if ($foreign.Count -gt 0) {
                                    Write-Warning ("Not removing $ouPath : it still holds " +
                                        "$($foreign.Count) object(s) " +
                                        'this module cannot prove it created. Remove them or move them ' +
                                        'out, then re-run.')
                                    foreach ($item in $foreign) {
                                        Write-Warning "  $($item.ObjectClass): $($item.DistinguishedName)"
                                    }
                                    continue
                                }

                                if ($keptHere.Count -gt 0) {
                                    Write-Warning ("Not removing $ouPath : it still holds " +
                                        "$($keptHere.Count) object(s) of a type -Keep names.")
                                    continue
                                }

                                if ($PSCmdlet.ShouldProcess($ouPath, 'Remove AD Organizational Unit')) {
                                    # Enable deletion by removing protection. -WhatIf:$false
                                    # is NOT used here on purpose: this whole branch is
                                    # already behind ShouldProcess, so under -WhatIf it
                                    # never runs and the protection flag is left alone.
                                    $setADOrganizationalUnitArgs1 = @{
                                        Identity = $ouPath
                                        ProtectedFromAccidentalDeletion = $false
                                        ErrorAction = 'SilentlyContinue'
                                    }
                                    Set-ADOrganizationalUnit @setADOrganizationalUnitArgs1
                                    $removeUnitArgs = @{
                                        Identity = $ouPath
                                        Recursive = $true
                                        Confirm = $false
                                        ErrorAction = 'Stop'
                                    }
                                    Remove-ADOrganizationalUnit @removeUnitArgs
                                    Write-Verbose "Removed OU: $ouPath"
                                    $script:OUsRemoved++
                                }
                            } catch {
                                # Only warn for actual failures, not missing OUs
                                if (Test-ADTestNotFoundError -ErrorRecord $_) {
                                    Write-Verbose "OU not found (already removed): $ouPath"
                                } else {
                                    Write-Warning "Failed to remove OU $ouPath : $($_.Exception.Message)"
                                    $script:Errors.Add("OU removal error: $ouPath")
                                }
                            }
                        }
                    } catch {
                        # Every lookup above handles a missing unit itself, so this is a failure.
                        Write-Warning "Error during OU removal: $($_.Exception.Message)"
                        $script:Errors.Add("OU removal process error: $($_.Exception.Message)")
                    }
                }
            }

            # Remove SecretStore vault if it exists. A kept service account keeps its password, and
            # with it the vault: a later seed skips an account that exists and stores nothing for it.
            if ('ServiceAccounts' -in $Keep) {
                Write-TestInformation ("  SecretStore vault '$VaultName' is left alone with the passwords of the kept " +
                    'service accounts') -ForegroundColor Yellow
            } else {
                try {
                    Write-TestMessage -Message "Checking for SecretStore vault removal..." -Type Info

                    # Asked about only when there is something to do: a vault to remove, or the store
                    # to reset under -ResetSecretStore, which Remove-ADTestSecretVault does whether or
                    # not the vault is still there. The question is not gated by anything discovery
                    # found, so on a machine with no vault it was the one ShouldProcess a run reached
                    # whatever the domain held. The lookup is the one Remove-ADTestSecretVault makes.
                    #
                    # A lookup that failed is not a vault that is absent. Like the directory searches
                    # above, it means this step does not know what it left behind, so it is reported
                    # and the step does nothing more: neither the removal nor the reset is attempted
                    # on a store that could not be read.
                    $existingVault = $null
                    $vaultLookupFailed = $false
                    try {
                        $existingVault = Get-TestSecretVault -VaultName $VaultName
                    } catch {
                        $vaultLookupFailed = $true
                        Write-Warning "Error looking for SecretStore vault '$VaultName': $($_.Exception.Message)"
                        $script:Errors.Add("SecretStore vault search error: $($_.Exception.Message)")
                    }

                    # Same fix as the AD guards above. This one mattered doubly: with -Force the
                    # short-circuit meant Remove-ADTestSecretVault was invoked for real under
                    # -WhatIf, destroying stored secrets during what was meant to be a preview.
                    $vaultAction = @(
                        if ($null -ne $existingVault) {
                            'Remove the vault and the secrets this module stored in it'
                        } elseif (-not $vaultLookupFailed) {
                            Write-TestInformation "  SecretStore vault '$VaultName' was not found" -ForegroundColor Yellow
                        }
                        if ($ResetSecretStore) {
                            'Delete every secret in the SecretStore and reset it to no authentication'
                        }
                    ) -join '; '
                    $hasVaultWork = -not $vaultLookupFailed -and ($null -ne $existingVault -or $ResetSecretStore)
                    $vaultTarget = "SecretStore Vault: $VaultName"
                    if ($hasVaultWork -and $PSCmdlet.ShouldProcess($vaultTarget, $vaultAction)) {
                        $removeADTestSecretVaultArgs2 = @{
                            VaultName = $VaultName
                            VaultPassword = $VaultPassword
                            Force = $Force
                            ResetSecretStore = $ResetSecretStore
                        }
                        $vaultResult = Remove-ADTestSecretVault @removeADTestSecretVaultArgs2

                        # Counted on its own: a vault stays registered when some of its secrets are left.
                        $script:SecretsRemoved += $vaultResult.SecretsRemoved
                        if ($vaultResult.VaultRemoved) {
                            $script:VaultsRemoved++
                            Write-TestInformation "  Removed SecretStore vault: $VaultName" -ForegroundColor Green
                            Write-TestInformation ("  Removed $($vaultResult.SecretsRemoved) stored " +
                                'secrets') -ForegroundColor Green
                        }
                        # Reported on its own: under -ResetSecretStore the store is reset whether or
                        # not there was a vault to remove. A vault that was not found has been
                        # reported above, before the question.
                        if ($vaultResult.SecretStoreReset) {
                            Write-TestInformation ('  Deleted every secret in the SecretStore and reset it to no ' +
                                'authentication') -ForegroundColor Green
                        }

                        if ($vaultResult.Errors.Count -gt 0) {
                            $vaultResult.Errors | ForEach-Object {
                                Write-Warning "Vault removal error: $_"
                                $script:Errors.Add("Vault removal: $_")
                            }
                        }
                    }
                } catch {
                    Write-Warning "Error during vault removal: $($_.Exception.Message)"
                    $script:Errors.Add("Vault removal process error: $($_.Exception.Message)")
                }
            }

            # Create summary
            $results = @{
                PSTypeName = 'ADTeardownResult'
                CorrelationId = $correlationId
                # Present on both paths, so a caller can branch on one key without having to
                # know which shape it was handed.
                Cancelled = $false
                UsersRemoved = $script:UsersRemoved
                ContactsRemoved = $script:ContactsRemoved
                DevicesRemoved = $script:DevicesRemoved
                GroupsRemoved = $script:GroupsRemoved
                OUsRemoved = $script:OUsRemoved
                PoliciesRemoved = $script:PoliciesRemoved
                GroupPoliciesRemoved = $script:GroupPoliciesRemoved
                DnsZonesRemoved = $script:DnsZonesRemoved
                VaultsRemoved = $script:VaultsRemoved
                SecretsRemoved = $script:SecretsRemoved
                OUsRequested = $RemoveOUs
                Errors = $script:Errors.ToArray()
                # Every removed object that the summary lists above it. The password settings
                # objects, DNS zones and Group Policy object were once left out, so a full
                # teardown printed a total six lower than its own lines added up to.
                TotalRemoved = ($script:UsersRemoved + $script:ContactsRemoved + $script:DevicesRemoved +
                    $script:GroupsRemoved + $script:OUsRemoved +
                    $script:PoliciesRemoved + $script:DnsZonesRemoved +
                    $script:GroupPoliciesRemoved + $script:VaultsRemoved)
            }

            # Display summary
            Write-TestMessage -Message "Test Environment Removal Summary" -Type Success
            Write-TestInformation "  Users Removed: $($results.UsersRemoved)" -ForegroundColor Green
            if ($results.ContactsRemoved -gt 0) {
                Write-TestInformation "  Contacts Removed: $($results.ContactsRemoved)" -ForegroundColor Green
            }
            Write-TestInformation "  Devices Removed: $($results.DevicesRemoved)" -ForegroundColor Green
            Write-TestInformation "  Groups Removed: $($results.GroupsRemoved)" -ForegroundColor Green
            if ($RemoveOUs) {
                Write-TestInformation "  OUs Removed: $($results.OUsRemoved)" -ForegroundColor Green
            }
            if ($results.PoliciesRemoved -gt 0) {
                Write-TestInformation ("  Password Settings Objects Removed: " +
                    "$($results.PoliciesRemoved)") -ForegroundColor Green
            }
            if ($results.DnsZonesRemoved -gt 0) {
                Write-TestInformation "  DNS Zones Removed: $($results.DnsZonesRemoved)" -ForegroundColor Green
            }
            if ($results.GroupPoliciesRemoved -gt 0) {
                Write-TestInformation ("  Group Policy Objects Removed: " +
                    "$($results.GroupPoliciesRemoved)") -ForegroundColor Green
            }
            if ($results.VaultsRemoved -gt 0) {
                Write-TestInformation "  SecretStore Vaults Removed: $($results.VaultsRemoved)" -ForegroundColor Green
            }
            if ($results.SecretsRemoved -gt 0) {
                Write-TestInformation "  Secrets Removed: $($results.SecretsRemoved)" -ForegroundColor Green
            }
            Write-TestInformation "  Total Objects Removed: $($results.TotalRemoved)" -ForegroundColor Cyan

            if ($results.Errors.Count -gt 0) {
                Write-TestInformation "  Errors: $($results.Errors.Count)" -ForegroundColor Red
                $results.Errors | ForEach-Object { Write-TestInformation "    - $_" -ForegroundColor Red }
            } else {
                Write-TestInformation "  No errors encountered!" -ForegroundColor Green
            }

            # Return detailed results for programmatic access only
            if ($PassThru) {
                return [PSCustomObject]$results
            }
            # Store results in verbose output for troubleshooting
            Write-Verbose "Detailed results: $($results | ConvertTo-Json -Depth 3)"

        } catch {
            Write-Error "Failed to remove test environment: $($_.Exception.Message)" -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed Remove-ADEnvironment - CorrelationId: $correlationId"
    }
}
