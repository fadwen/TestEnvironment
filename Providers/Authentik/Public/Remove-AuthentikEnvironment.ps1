function Remove-AuthentikEnvironment {
    <#
    .SYNOPSIS
        Removes everything the seed created, proving ownership of each object first

    .DESCRIPTION
        Tears down in this order: invitations and tokens, policy bindings, policies,
        application entitlements, outposts, applications and the providers behind them, scope
        mappings, certificates, flows and their stages, roles, users, groups deepest first, then
        notification rules and their transports. Nothing is deleted for merely carrying the
        prefix. Each type has to satisfy the evidence the seed wrote - the tag in a user's or
        group's attributes, the marker in an application's description, a provider's attachment
        to a seeded application - and Get-AuthentikSeededObject is the one place that evidence is
        judged.

        Authentik gives some accounts a hidden role of their own and leaves it behind when the
        account is deleted. It is removed after the account it belongs to, and a role that may be
        left is named in an error, because a later teardown cannot find it once the account is gone.

        The automation service account is a seeded user and is the one that must not be
        deleted while it is the credential in use, so it is kept unless -RemoveServiceAccount
        is passed, and then removed last. Its credential record goes with it only under
        -RemoveCredentialFile, and the vault secret the record names is read before the file
        is deleted, or the secret is orphaned.

        The run asks one question, which names every type it will delete, and -Force skips
        it. Once the question is answered yes or skipped, the confirm preference is cleared so
        that no object is asked about again; under -WhatIf it never is. -WhatIf wins over
        -Force: ShouldProcess still runs for each object and still returns false under -WhatIf,
        because -Force works through the preference rather than by bypassing ShouldProcess.
        That distinction is pinned by the tests because -Force defeating -WhatIf was the worst
        defect an earlier module shipped.

    .PARAMETER Keep
        Object types to leave in place: Invitations, Tokens, Bindings, Policies, Entitlements,
        Outposts, Applications, ScopeMappings, Certificates, Flows, Roles, Users, Groups,
        NotificationRules. Applications keeps their providers too, Flows their stages and
        NotificationRules their transports. Roles keeps the seeded roles. The hidden role of an
        account follows the account: it goes when the outpost or user is removed, and stays with one
        that is kept.

    .PARAMETER RemoveServiceAccount
        Also delete the automation service account. It is removed last, after everything it
        was used to remove.

    .PARAMETER RemoveCredentialFile
        With -RemoveServiceAccount, also delete the credential record and the vault secret it
        names. The secret goes first. The record is kept, and the reason reported in Errors, when
        the account it names still exists or cannot be looked up, when the secret could not be
        removed, because the record is the only pointer to it, or when the record cannot be read or
        names no account. The account in the record decides, which is another than the one deleted
        here when it was made under another -Prefix. Put the cause right, for a store with a
        password of its own by passing it with -VaultPassword, and run the teardown again with the
        same switches. Only the default credential folder is looked in once the
        account is gone: for a record kept elsewhere, remove the secret with Remove-Secret and then
        delete the file.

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
        Returns the result object.

    .INPUTS
        None.

    .OUTPUTS
        AuthentikTeardownResult with BaseUrl, Prefix, StartTime, EndTime and a Removed and Errors list
        per object type.

    .EXAMPLE
        Remove-AuthentikEnvironment -WhatIf

        DESCRIPTION: Lists everything that would be removed
        OUTPUT: One WhatIf line per object the module can prove it owns
        USE CASE: Always the first teardown call

    .EXAMPLE
        Remove-AuthentikEnvironment -Keep Groups -Force -PassThru

        DESCRIPTION: Removes everything except the groups, without prompting
        OUTPUT: The result object with counts per type
        USE CASE: Re-seeding users against groups a report was already written against

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'The summary is for the person watching; the result carries it for scripts.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Keep',
        Justification = 'Read inside the per-type sweep, which the analyzer does not follow.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('AuthentikTeardownResult')]
    param(
        [Parameter()]
        [ValidateSet('Invitations', 'Tokens', 'Bindings', 'Policies', 'Entitlements', 'Outposts', 'Applications',
            'ScopeMappings', 'Certificates', 'Flows', 'Roles', 'Users', 'Groups', 'NotificationRules')]
        [string[]]$Keep = @(),

        [Parameter()]
        [switch]$RemoveServiceAccount,

        [Parameter()]
        [switch]$RemoveCredentialFile,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $results = [PSCustomObject]@{
        PSTypeName = 'AuthentikTeardownResult'
        BaseUrl = $connection.BaseUrl
        Prefix = $connection.Prefix
        StartTime = Get-Date
        EndTime = $null
        Invitations = New-TestRemovalResult
        Tokens = New-TestRemovalResult
        Bindings = New-TestRemovalResult
        Policies = New-TestRemovalResult
        Entitlements = New-TestRemovalResult
        Outposts = New-TestRemovalResult
        Applications = New-TestRemovalResult
        Providers = New-TestRemovalResult
        ScopeMappings = New-TestRemovalResult
        Certificates = New-TestRemovalResult
        Flows = New-TestRemovalResult
        Stages = New-TestRemovalResult
        Roles = New-TestRemovalResult
        Users = New-TestRemovalResult
        Groups = New-TestRemovalResult
        NotificationRules = New-TestRemovalResult
        ServiceAccount = New-TestRemovalResult
    }

    Write-TestMessage -Message "Authentik Test Environment Teardown ($($connection.BaseUrl))" -Type Header

    # Read directly rather than through ShouldProcess alone, so -Force can skip the prompt
    # without also skipping the preview.
    $isWhatIf = $WhatIfPreference

    if (-not $Force -and -not $isWhatIf) {
        $sentence = "This permanently deletes the {0} tagged '$($marker.Tag)' in $($connection.BaseUrl)."
        $prompt = Join-TestTeardownType -Type $script:AuthentikTeardownType -Keep $Keep -Sentence $sentence
        if ($RemoveServiceAccount) {
            $prompt += ' -RemoveServiceAccount also deletes the service account this module signs in with.'
            if ($RemoveCredentialFile) {
                $prompt += ' -RemoveCredentialFile deletes its credential record and vault secret as well.'
            }
        }
        $prompt += ' Authentik has no undo.'
        $caption = 'Remove Authentik test environment'
        if (-not (Confirm-TestTeardown -Cmdlet $PSCmdlet -Question $prompt -Caption $caption)) {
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

    # A sweep is: find what we own, confirm each, delete each, record the outcome. The
    # deletion path takes the object's key so each type can name its own.
    # Confirmed one at a time here, deleted several at a time on a worker pool: the instance
    # answers one request in about a second, and the order within a type does not matter. The
    # order between types does, and every sweep still completes before the next begins. A type
    # whose order does matter - a group before the group it nests under - asks for one worker.
    # Emits what could not be deleted, for the caller to report.
    $delete = {
        param($key, $label, $one, $items, $nameOf, $pathOf, $inOrder)
        Write-TestMessage -Message "Removing $label" -Type Info
        $approved = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $items) {
            $name = & $nameOf $item
            if ($PSCmdlet.ShouldProcess($name, "Delete Authentik $one")) {
                $approved.Add([PSCustomObject]@{ Name = $name; Path = (& $pathOf $item) })
            }
        }
        if ($approved.Count -eq 0) { return }
        $workers = if ($inOrder) { 1 } else { 4 }
        $parallel = @{
            InputObject = $approved.ToArray()
            ThrottleLimit = $workers
            Parameter = @{ Connection = $connection }
        }
        foreach ($answer in @(Invoke-TestParallel @parallel -ScriptBlock {
                    param($Item, $Parameter)
                    $requestArgs = @{
                        Method = 'DELETE'
                        Path = $Item.Path
                        Connection = $Parameter.Connection
                        IgnoreStatus = 404
                    }
                    $null = Invoke-AuthentikRequest @requestArgs
                })) {
            $name = $answer.Input.Name
            if ($answer.Success) { $results.$key.Removed.Add($name) } else {
                [PSCustomObject]@{ Name = $name; Error = $answer.Error }
            }
        }
    }

    $sweep = {
        param($key, $label, $one, $items, $nameOf, $pathOf, $inOrder)
        # Every outcome is recorded before an error is written, because under Stop the first one
        # ends this block, and what was deleted would not be known.
        $failures = @(& $delete $key $label $one $items $nameOf $pathOf $inOrder)
        foreach ($failure in $failures) { $results.$key.Errors.Add("$($failure.Name): $($failure.Error)") }
        foreach ($failure in $failures) { Write-Error "Failed to delete '$($failure.Name)': $($failure.Error)" }
    }

    # Authentik gives some users a hidden role of their own, named ak-managed-role--user-<pk>,
    # to carry object permissions: every outpost's service account has one, for instance.
    # Deleting the user does not delete the role, and nothing else ever names it, so for a
    # user the seed owns it is ours by construction.
    #
    # It is removed after the user, because Authentik makes it again for a user that still exists:
    # a role deleted before its outpost was back by the time the outpost went. The user's key has
    # to be read first, since it is the only thing the role can be proved by. The one exception is
    # the service account that this session runs on: nothing can be removed after it, so its role
    # goes first.
    #
    # What may be left is named in one error, because a later teardown does not find the role of an
    # account that is gone. $unknown are the accounts that may or may not be gone, with the reason.
    $removeManagedRole = {
        param($gone, $unknown, $reason, $isBeforeAccount)
        $ofRole = @{}
        foreach ($u in $gone) { $ofRole['ak-managed-role--user-{0}' -f $u.pk] = $u.username }
        $left = [System.Collections.Generic.List[string]]::new()
        $reasons = [System.Collections.Generic.List[string]]::new()
        foreach ($u in $unknown) { $left.Add(('ak-managed-role--user-{0}' -f $u.pk)) }
        if ($left.Count -gt 0) { $reasons.Add("Could not tell whether the account still exists: $reason") }

        if ($ofRole.Count -gt 0) {
            $requestArgs = @{
                Method = 'GET'
                Path = '/rbac/roles/'
                Query = @{ search = 'ak-managed-role--user-' }
                Connection = $connection
                Paginate = $true
            }
            try {
                $roles = @(Invoke-AuthentikRequest @requestArgs |
                        Where-Object { $ofRole.ContainsKey([string]$_.name) })
            } catch {
                if ($isBeforeAccount -or $isWhatIf) { throw }
                $roles = @()
                $left.AddRange([string[]]@($ofRole.Keys))
                $reasons.Add("Could not list the hidden roles: $($_.Exception.Message)")
            }
            $nameOf = { param($r) '{0} ({1})' -f $r.name, $ofRole[[string]$r.name] }
            $pathOf = { param($r) "/rbac/roles/$($r.pk)/" }
            $label = 'the hidden per-user roles Authentik made'
            foreach ($failure in @(& $delete 'Roles' $label 'managed user role' $roles $nameOf $pathOf)) {
                $left.Add($failure.Name)
                $reasons.Add($failure.Error)
            }
        }

        if ($left.Count -eq 0) { return }
        $message = "These hidden roles may be left: $(@($left | Sort-Object) -join ', '). A later teardown does " +
        'not find the role of an account that is gone, so delete any that remains by hand. ' +
        (@($reasons | Select-Object -Unique) -join ' ')
        $results.Roles.Errors.Add($message)
        Write-Error $message
    }

    # For accounts whose deletion has been tried. One that is not known to be removed is asked for:
    # a deletion can work and still answer with an error. The first question without an answer is the
    # last, so that an instance that is down is not asked about every account in turn.
    $removeRoleOfGone = {
        param($accounts, $isRemoved)
        $gone = [System.Collections.Generic.List[object]]::new()
        $unknown = [System.Collections.Generic.List[object]]::new()
        $reason = $null
        foreach ($account in $accounts) {
            # Under -WhatIf nothing is deleted, and the preview names the roles of all of them.
            if ($isWhatIf -or (& $isRemoved $account)) { $gone.Add($account); continue }
            if ($reason) { $unknown.Add($account); continue }
            $requestArgs = @{
                Method = 'GET'
                Path = "/core/users/$($account.pk)/"
                Connection = $connection
                IgnoreStatus = 404
            }
            try {
                if ($null -eq (Invoke-AuthentikRequest @requestArgs)) { $gone.Add($account) }
            } catch {
                $reason = $_.Exception.Message
                $unknown.Add($account)
            }
        }
        & $removeManagedRole $gone $unknown $reason $false
    }

    # --- 1. Invitations and tokens, which depend on nothing ---------------------------------
    if ('Invitations' -notin $Keep) {
        try {
            $invitations = @(Get-AuthentikSeededObject -Type Invitations -Connection $connection)
            $nameOf = { param($i) $i.name }
            $pathOf = { param($i) "/stages/invitation/invitations/$($i.pk)/" }
            & $sweep 'Invitations' 'invitations' 'invitation' $invitations $nameOf $pathOf
        } catch {
            $results.Invitations.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate invitations: $($_.Exception.Message)"
        }
    }

    if ('Tokens' -notin $Keep) {
        try {
            $tokens = @(Get-AuthentikSeededObject -Type Tokens -Connection $connection)
            $nameOf = { param($t) $t.identifier }
            $pathOf = { param($t) "/core/tokens/$($t.identifier)/" }
            & $sweep 'Tokens' 'tokens' 'token' $tokens $nameOf $pathOf
        } catch {
            $results.Tokens.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate tokens: $($_.Exception.Message)"
        }
    }

    # --- 2. Bindings on every seeded target --------------------------------------------------
    # A binding on a seeded application, entitlement or rule is ours whatever it carries, and
    # removing them first means a policy or group that is kept is cleanly detached rather than
    # left pointing at a target that is about to go.
    if ('Bindings' -notin $Keep) {
        try {
            $bindingTargets = [System.Collections.Generic.List[hashtable]]::new()
            foreach ($application in @(Get-AuthentikSeededObject -Type Applications -Connection $connection)) {
                $bindingTargets.Add(@{ Uuid = [string]$application.pbm_uuid; Name = $application.slug })
            }
            foreach ($entitlement in @(Get-AuthentikSeededObject -Type Entitlements -Connection $connection)) {
                $bindingTargets.Add(@{ Uuid = [string]$entitlement.pbm_uuid; Name = $entitlement.name })
            }
            foreach ($rule in @(Get-AuthentikSeededObject -Type NotificationRules -Connection $connection)) {
                $bindingTargets.Add(@{ Uuid = [string]$rule.pk; Name = $rule.name })
            }
            foreach ($bindingTarget in $bindingTargets) {
                $requestArgs = @{
                    Method = 'GET'
                    Path = '/policies/bindings/'
                    Query = @{ target = $bindingTarget.Uuid }
                    Connection = $connection
                    Paginate = $true
                }
                $bindings = @(Invoke-AuthentikRequest @requestArgs)
                $targetName = $bindingTarget.Name
                $nameOf = { param($b) 'binding {0} on {1}' -f $b.pk, $targetName }
                $pathOf = { param($b) "/policies/bindings/$($b.pk)/" }
                & $sweep 'Bindings' "bindings on $targetName" 'policy binding' $bindings $nameOf $pathOf
            }
        } catch {
            $results.Bindings.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate bindings: $($_.Exception.Message)"
        }
    }

    # --- 3. Policies, then entitlements ------------------------------------------------------
    if ('Policies' -notin $Keep) {
        try {
            $policies = @(Get-AuthentikSeededObject -Type Policies -Connection $connection)
            $nameOf = { param($p) $p.name }
            $pathOf = { param($p) "/policies/all/$($p.pk)/" }
            & $sweep 'Policies' 'policies' 'policy' $policies $nameOf $pathOf
        } catch {
            $results.Policies.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate policies: $($_.Exception.Message)"
        }
    }

    if ('Entitlements' -notin $Keep) {
        try {
            $entitlements = @(Get-AuthentikSeededObject -Type Entitlements -Connection $connection)
            $nameOf = { param($e) '{0} on {1}' -f $e.name, $e.app_slug }
            $pathOf = { param($e) "/core/application_entitlements/$($e.pbm_uuid)/" }
            $label = 'application entitlements'
            & $sweep 'Entitlements' $label 'application entitlement' $entitlements $nameOf $pathOf
        } catch {
            $results.Entitlements.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate entitlements: $($_.Exception.Message)"
        }
    }

    # --- 4. Outposts, then applications, the providers behind them, then what they carried ---
    # An outpost holds its providers, so it goes before them; a certificate is held by a
    # provider, so it goes after.
    if ('Outposts' -notin $Keep) {
        try {
            $outposts = @(Get-AuthentikSeededObject -Type Outposts -Connection $connection)

            # Every outpost has a service account of its own, named ak-outpost-<uuid>, which
            # Authentik deletes with the outpost and whose hidden role it does not. Found by
            # the name the outpost's own uuid dictates, so it is ours by construction.
            $outpostOf = @{}
            $outpostUsers = foreach ($outpost in $outposts) {
                $username = 'ak-outpost-{0}' -f (([string]$outpost.pk) -replace '-', '')
                $requestArgs = @{
                    Method = 'GET'
                    Path = '/core/users/'
                    Query = @{ username = $username }
                    Connection = $connection
                    Paginate = $true
                }
                foreach ($user in @(Invoke-AuthentikRequest @requestArgs)) {
                    if ($user.username -ne $username) { continue }
                    $outpostOf[[string]$user.pk] = $outpost.name
                    $user
                }
            }

            $nameOf = { param($o) $o.name }
            $pathOf = { param($o) "/outposts/instances/$($o.pk)/" }
            try {
                & $sweep 'Outposts' 'outposts' 'outpost' $outposts $nameOf $pathOf
            } finally {
                $isRemoved = { param($u) $results.Outposts.Removed -contains $outpostOf[[string]$u.pk] }
                & $removeRoleOfGone $outpostUsers $isRemoved
            }
        } catch {
            $results.Outposts.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate outposts: $($_.Exception.Message)"
        }
    }

    if ('Applications' -notin $Keep) {
        try {
            $applications = @(Get-AuthentikSeededObject -Type Applications -Connection $connection)
            $nameOf = { param($a) $a.name }
            $pathOf = { param($a) "/core/applications/$($a.slug)/" }
            & $sweep 'Applications' 'applications' 'application' $applications $nameOf $pathOf
            $providers = @(Get-AuthentikSeededObject -Type Providers -Connection $connection)
            $nameOf = { param($p) $p.name }
            $pathOf = { param($p) "/providers/all/$($p.pk)/" }
            & $sweep 'Providers' 'providers' 'provider' $providers $nameOf $pathOf
        } catch {
            $results.Applications.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate applications: $($_.Exception.Message)"
        }
    }

    if ('ScopeMappings' -notin $Keep) {
        try {
            $mappings = @(Get-AuthentikSeededObject -Type ScopeMappings -Connection $connection)
            $nameOf = { param($m) $m.name }
            $pathOf = { param($m) "/propertymappings/provider/scope/$($m.pk)/" }
            & $sweep 'ScopeMappings' 'scope mappings' 'scope mapping' $mappings $nameOf $pathOf
        } catch {
            $results.ScopeMappings.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate scope mappings: $($_.Exception.Message)"
        }
    }

    if ('Certificates' -notin $Keep) {
        try {
            $keypairs = @(Get-AuthentikSeededObject -Type Certificates -Connection $connection)
            $nameOf = { param($k) $k.name }
            $pathOf = { param($k) "/crypto/certificatekeypairs/$($k.pk)/" }
            & $sweep 'Certificates' 'certificates' 'certificate keypair' $keypairs $nameOf $pathOf
        } catch {
            $results.Certificates.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate certificates: $($_.Exception.Message)"
        }
    }

    # Flows after the providers that held them, because a provider's authorization flow is a
    # cascading reference: deleting the flow first would delete the provider with it, which is
    # only ours by luck. Stages after the flows that bound them.
    if ('Flows' -notin $Keep) {
        try {
            $flows = @(Get-AuthentikSeededObject -Type Flows -Connection $connection)
            $nameOf = { param($f) $f.slug }
            $pathOf = { param($f) "/flows/instances/$($f.slug)/" }
            & $sweep 'Flows' 'flows' 'flow' $flows $nameOf $pathOf
            $stages = @(Get-AuthentikSeededObject -Type Stages -Connection $connection)
            & $sweep 'Stages' 'stages' 'stage' $stages { param($s) $s.name } { param($s) "/stages/all/$($s.pk)/" }
        } catch {
            $results.Flows.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate flows: $($_.Exception.Message)"
        }
    }

    # --- 5. Roles, before the groups that hold them ------------------------------------------
    if ('Roles' -notin $Keep) {
        try {
            $roles = @(Get-AuthentikSeededObject -Type Roles -Connection $connection)
            & $sweep 'Roles' 'roles' 'role' $roles { param($r) $r.name } { param($r) "/rbac/roles/$($r.pk)/" }
        } catch {
            $results.Roles.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate roles: $($_.Exception.Message)"
        }
    }

    # --- 6. Users ----------------------------------------------------------------------------
    if ('Users' -notin $Keep) {
        try {
            $users = @(Get-AuthentikSeededObject -Type Users -Connection $connection)
            try {
                $pathOf = { param($u) "/core/users/$($u.pk)/" }
                & $sweep 'Users' 'users' 'user' $users { param($u) $u.username } $pathOf
            } finally {
                & $removeRoleOfGone $users { param($u) $results.Users.Removed -contains $u.username }
            }
        } catch {
            $results.Users.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate users: $($_.Exception.Message)"
        }
    }

    # --- 7. Groups, deepest first ------------------------------------------------------------
    # A child names its parents, so removing the leaves first leaves nothing dangling if a
    # deletion midway fails.
    if ('Groups' -notin $Keep) {
        try {
            $groups = @(Get-AuthentikSeededObject -Type Groups -Connection $connection)

            # Depth is walked, not counted: a leaf and its parent both have one parent each.
            $byPk = @{}
            foreach ($group in $groups) { $byPk[[string]$group.pk] = $group }
            $depthOf = {
                param($group)
                $depth = 0
                $frontier = @([string[]]$group.parents)
                while ($frontier.Count -gt 0 -and $depth -lt 20) {
                    $depth++
                    $frontier = @($frontier | ForEach-Object {
                            if ($byPk.ContainsKey($_)) { [string[]]$byPk[$_].parents }
                        })
                }
                $depth
            }
            $ordered = @($groups | Sort-Object -Property @{
                    Expression = { & $depthOf $_ }
                    Descending = $true
                }, name)
            $nameOf = { param($g) $g.name }
            $pathOf = { param($g) "/core/groups/$($g.pk)/" }
            & $sweep 'Groups' 'groups' 'group' $ordered $nameOf $pathOf $true
        } catch {
            $results.Groups.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate groups: $($_.Exception.Message)"
        }
    }

    # --- 8. Notification rules, then their transports ---------------------------------------
    if ('NotificationRules' -notin $Keep) {
        try {
            $rules = @(Get-AuthentikSeededObject -Type NotificationRules -Connection $connection)
            $nameOf = { param($r) $r.name }
            $pathOf = { param($r) "/events/rules/$($r.pk)/" }
            & $sweep 'NotificationRules' 'notification rules' 'notification rule' $rules $nameOf $pathOf
            $transports = @(Get-AuthentikSeededObject -Type NotificationTransports -Connection $connection)
            $nameOf = { param($t) $t.name }
            $pathOf = { param($t) "/events/transports/$($t.pk)/" }
            $label = 'notification transports'
            & $sweep 'NotificationRules' $label 'notification transport' $transports $nameOf $pathOf
        } catch {
            $results.NotificationRules.Errors.Add($_.Exception.Message)
            Write-Error "Could not enumerate notification rules: $($_.Exception.Message)"
        }
    }

    # --- 9. The service account, last --------------------------------------------------------
    $recordFailure = $null
    if ($RemoveServiceAccount) {
        try {
            $accountName = Get-AuthentikServiceAccountName -Marker $marker
            $account = @(Get-AuthentikSeededObject -Type Users -IncludeServiceAccount -Connection $connection |
                    Where-Object { $_.username -eq $accountName })

            $isOwnCredential = $connection.AuthType -eq 'ServiceAccount'
            if ($isOwnCredential -and $account.Count -gt 0) {
                Write-Warning ('Removing the service account this session is connected as. Nothing else will ' +
                    'work afterwards until you reconnect with an API token.')
                & $removeManagedRole $account @() $null $true
            }

            try {
                $nameOf = { param($u) $u.username }
                $pathOf = { param($u) "/core/users/$($u.pk)/" }
                & $sweep 'ServiceAccount' 'the service account' 'service account' $account $nameOf $pathOf

                if ($RemoveCredentialFile) {
                    $storedPath = $connection.CredentialPath
                    $recordPath = Get-AuthentikCredentialPath -BaseUrl $connection.BaseUrl -Path $storedPath
                    if (Test-Path -LiteralPath $recordPath) {
                        $deleteAction = 'Delete the service account credential record and the vault secret ' +
                        'it points to'
                        if ($PSCmdlet.ShouldProcess($recordPath, $deleteAction)) {
                            # The record can be another account's than the one looked for above, so
                            # the key in the record decides. An account this run deleted is not asked
                            # for, because the session may have ended with it, and the account that
                            # the session runs on is there without asking.
                            $removedKeys = @($account |
                                    Where-Object { $results.ServiceAccount.Removed -contains $_.username } |
                                    ForEach-Object { [string]$_.pk })
                            $findAccount = {
                                param($found)
                                if (-not $found.username -or -not $found.userPk) {
                                    throw 'The record does not name its account.'
                                }
                                if ($removedKeys -contains [string]$found.userPk) { return }
                                if ($connection.Identity -eq $found.username) { return $found.username }
                                $requestArgs = @{
                                    Method = 'GET'
                                    Path = "/core/users/$([int]$found.userPk)/"
                                    Connection = $connection
                                    IgnoreStatus = 404
                                }
                                if ($null -ne (Invoke-AuthentikRequest @requestArgs)) { $found.username }
                            }
                            # What could not be removed keeps its record, and the error is written after
                            # the result, so that under Stop the result is not lost with it.
                            try {
                                $recordArgs = @{
                                    Path = $recordPath
                                    VaultPassword = $VaultPassword
                                    FindAccount = $findAccount
                                    Confirm = $false
                                }
                                $removal = Remove-TestCredentialRecord @recordArgs
                            } catch {
                                $recordFailure = $_
                                $removal = $_.TargetObject
                                $results.ServiceAccount.Errors.Add($_.Exception.Message)
                            }
                            foreach ($name in @($removal.Removed)) { $results.ServiceAccount.Removed.Add($name) }
                        }
                    }
                }
            } finally {
                # Last, so that a role that stays does not keep the record of an account that is gone.
                if (-not $isOwnCredential) {
                    $isRemoved = { param($u) $results.ServiceAccount.Removed -contains $u.username }
                    & $removeRoleOfGone $account $isRemoved
                }
            }
        } catch {
            $results.ServiceAccount.Errors.Add($_.Exception.Message)
            Write-Error "Could not remove the service account: $($_.Exception.Message)"
        }
    }

    $results.EndTime = Get-Date

    $tracked = @('Invitations', 'Tokens', 'Bindings', 'Policies', 'Entitlements', 'Outposts', 'Applications',
        'Providers', 'ScopeMappings', 'Certificates', 'Flows', 'Stages', 'Roles', 'Users', 'Groups',
        'NotificationRules', 'ServiceAccount')
    $removedCount = @($tracked | ForEach-Object { @($results.$_.Removed).Count } | Measure-Object -Sum).Sum
    $errorCount = @($tracked | ForEach-Object { @($results.$_.Errors).Count } | Measure-Object -Sum).Sum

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
