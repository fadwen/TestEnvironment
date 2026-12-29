function Remove-OneLoginEnvironment {
    <#
    .SYNOPSIS
        Removes what this module created in a OneLogin account, after proving it

    .DESCRIPTION
        Reached through Remove-TestEnvironment once a OneLogin connection is active.

        Nothing is deleted for matching a name. Every object is selected by
        Get-OneLoginSeededObject: a person by the seed tag in its custom field and the prefix on its
        username; an app, an API authorization server and a self-registration profile by the tag in
        their text and the prefix on their name; a role or group by the prefix and by holding seeded
        people and nothing else; a policy by the seeded groups that use it; a mapping by the seed-tag
        condition and roles that are themselves proved; an app rule by its seeded app and seeded
        roles; the Smart Hook by the marker in its code and the seeded role it is gated on; a custom
        field by being declared here with the attribute prefix. A candidate that fails its proof is
        listed as left alone, with the reason, and never touched.

        Everything is proved before anything is deleted, because the proofs depend on each other.
        Then the deletions run in this order:

        1.  SelfRegistration and Hooks
        2.  Mappings          - so nothing re-adds a role while the rest goes
        3.  AppRules          - only when the apps they sit on are being kept; otherwise they go
                                with their apps
        4.  ApiAuthorizations - their scopes, claims and client links go with them
        5.  Roles             - their memberships and app grants go with them
        6.  Policies          - before the groups that use them, which are their only proof. One that
                                OneLogin will not delete while it is used is tried again at the end
        7.  Groups            - their members are left in no group
        8.  Apps              - with each app, the client secret New-OneLoginApp -SaveAppSecret
                                saved for it, record and vault secret both
        9.  Users             - their MFA factors go with them
        10. Attributes        - last, because a user without the seed tag field can no longer be
                                proved ours, and a teardown that stopped halfway has to be able to
                                finish

        Once the apps are gone, any saved app secret whose app is no longer in the account - one
        deleted by hand, or by a teardown that stopped before this existed - is deleted too, so saved
        secrets do not build up on the machine. Only this account's records are read, and a record
        whose content disagrees with its file name is never touched. With -Keep Apps no saved
        secret is touched at all.

        -Keep keeps what its proof needs as well: keeping a type keeps every type that type is proved
        by, read from the provider's proof dependency table, so nothing is left behind that the next
        teardown could not claim. What that adds is said.

        A listing that OneLogin refused is not one that found nothing. The type is left, and so is each
        type that would have been proved by it. All of them count as kept, so what their proof needs
        stays too and the next teardown can claim them. The rest is removed. Errors and a warning name
        what was not listed.

        An object that OneLogin refused to delete is treated the same way: its type counts as kept from
        then on, with what proves it, so what is deleted later in the order stays and the next teardown can
        finish. The one exception is a policy that could not be deleted before its groups nor after them.
        Nothing proves it any more, and the error says to delete it by hand.

        The confirmation is asked once, for the whole run, in the body of the function, and not in
        a begin{} block: a return inside begin{} ends that block and nothing else, so a refusal
        there would not stop the deletion. A session that cannot answer the prompt is refused too,
        so an automated teardown has to pass -Force.

        -WhatIf always wins over -Force. -Force lowers the confirmation preference and nothing
        else; every deletion still goes through ShouldProcess, so "-Force -WhatIf" deletes nothing
        and prints a line for every object it would have removed.

    .PARAMETER Keep
        Object types to leave in place, together with what their proof needs.

    .PARAMETER VaultPassword
        The password of the SecretStore, when app secrets were saved to one with a password of its
        own. Without it the default passwords of this module and the ones before it are tried. A
        saved secret that could not be removed keeps its record and is reported in Errors.

    .PARAMETER Force
        Remove without asking for confirmation. Required for any unattended teardown.

    .PARAMETER PassThru
        Return the results object.

    .INPUTS
        None.

    .OUTPUTS
        OneLoginTeardownResult describing what was removed and what was left alone, when -PassThru is used.
        LeftAlone holds a OneLoginUnprovenObject, with Type, Id, Name and Reason, for each object that
        carries the prefix and could not be proved seeded.

    .EXAMPLE
        Remove-TestEnvironment -WhatIf

        DESCRIPTION: Lists everything teardown would remove, removing nothing
        OUTPUT: A What if: line per object, and the objects it would leave alone
        USE CASE: Checking ownership before deleting anything in an account you care about

    .EXAMPLE
        Remove-TestEnvironment -Force -Keep Attributes -PassThru

        DESCRIPTION: Removes everything except the custom fields, unattended
        OUTPUT: The results object
        USE CASE: Tearing down between runs while keeping the fields, so the next seed is faster

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

    .LINK
        New-OneLoginEnvironment
        Get-OneLoginEnvironmentReport
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('OneLoginTeardownResult')]
    param(
        [Parameter()]
        [ValidateSet('SelfRegistration', 'Hooks', 'Mappings', 'AppRules', 'ApiAuthorizations', 'Roles', 'Groups', 'Policies', 'Apps', 'Users', 'Attributes')]
        [string[]]$Keep = @(),

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$PassThru
    )

    $correlationId = [Guid]::NewGuid()
    Write-Verbose "Starting Remove-OneLoginEnvironment - CorrelationId: $correlationId"

    $connection = Get-OneLoginConnection

    $order = @('SelfRegistration', 'Hooks', 'Mappings', 'AppRules', 'ApiAuthorizations', 'Roles', 'Policies',
        'Groups', 'Apps', 'Users', 'Attributes')
    $removed = [ordered]@{}
    foreach ($type in $order) { $removed[$type] = 0 }
    $errors = [System.Collections.Generic.List[string]]::new()
    $leftAlone = [System.Collections.Generic.List[object]]::new()
    $appSecretsRemoved = 0

    $buildResult = {
        param([bool]$Cancelled)
        [PSCustomObject]@{
            PSTypeName = 'OneLoginTeardownResult'
            CorrelationId = $correlationId
            Subdomain = $connection.Subdomain
            Cancelled = $Cancelled
            Removed = [PSCustomObject]$removed
            TotalRemoved = ($removed.Values | Measure-Object -Sum).Sum
            AppSecretsRemoved = $appSecretsRemoved
            LeftAlone = $leftAlone.ToArray()
            Errors = $errors.ToArray()
        }
    }

    # One confirmation for the run, asked here in the body where a refusal actually stops the
    # function. Skipped under -WhatIf, because a preview changes nothing and demanding an answer
    # before showing what would happen made -WhatIf unusable from anything non-interactive.
    if (-not $WhatIfPreference) {
        $question = "Remove every object this module created in OneLogin account '$($connection.Subdomain)'?"
        $confirmed = $Force
        if (-not $confirmed) {
            $confirmed = Confirm-TestTeardown -Cmdlet $PSCmdlet -Question $question -Caption 'Remove OneLogin test environment'
        }
        if (-not $confirmed) {
            Write-TestInformation 'Teardown cancelled. Nothing was removed. Pass -Force to remove without being asked.'
            if ($PassThru) { return (& $buildResult $true) }
            return
        }
        # Asked once; every deletion below still passes through ShouldProcess, so -WhatIf is never
        # defeated by this.
        $ConfirmPreference = 'None'
    }

    Write-TestMessage -Message ('OneLogin Test Environment Teardown ({0}.onelogin.com)' -f $connection.Subdomain) -Type Header

    # Keeping a type keeps everything its proof reads, transitively. Returns what that adds.
    $kept = [System.Collections.Generic.HashSet[string]]::new()
    $keepWithProof = {
        param([string[]]$Name)
        $pending = [System.Collections.Generic.Queue[string]]::new()
        foreach ($type in $Name) { $pending.Enqueue($type) }
        while ($pending.Count -gt 0) {
            $type = $pending.Dequeue()
            if (-not $kept.Add($type)) { continue }
            if ($Name -notcontains $type) { $type }
            foreach ($dependency in @($script:OneLoginProofDependency[$type])) {
                if ($dependency) { $pending.Enqueue($dependency) }
            }
        }
    }
    $implied = @(& $keepWithProof $Keep | Sort-Object)
    if ($implied.Count -gt 0) {
        $message = ('Also kept, because what -Keep keeps is proved by them and without them no later ' +
            "teardown could claim it: $($implied -join ', ').")
        Add-TestStepFailure -ErrorList $errors -Message $message
    }

    $noun = @{
        SelfRegistration = 'self-registration profile'; Hooks = 'Smart Hook'; Mappings = 'mapping'; AppRules = 'app rule'
        ApiAuthorizations = 'API authorization server'; Roles = 'role'; Groups = 'group'; Policies = 'user policy'; Apps = 'app'
        Users = 'user'; Attributes = 'custom user field'
    }

    # Everything proved first, while every proof still stands, and each type after the ones it is proved
    # by. The parameter each of those hands its ids over with is named here.
    $ownedParameter = @{
        Users = 'OwnedUserId'; Apps = 'OwnedAppId'; Roles = 'OwnedRoleId'; Groups = 'OwnedGroupId'
    }
    $found = @{}
    $owned = @{ Connection = $connection }
    $notListed = [System.Collections.Generic.List[string]]::new()
    foreach ($type in 'Attributes', 'Users', 'Apps', 'Roles', 'Groups', 'Policies', 'Hooks', 'Mappings',
        'AppRules', 'ApiAuthorizations', 'SelfRegistration') {
        $found[$type] = @()
        # Against an empty list in place of one that was refused, everything the seed made would be
        # somebody else's. The proof of a user reads the field itself, so a refused list of the fields is
        # not among these.
        $missingProof = @($script:OneLoginProofDependency[$type] |
                Where-Object { $ownedParameter.ContainsKey($_) -and $notListed -contains $_ })
        if ($missingProof.Count -gt 0) {
            $notListed.Add($type)
            $message = ("Could not tell which $($noun[$type]) objects are seeded, so none was removed: they are " +
                "proved by what was not listed ($($missingProof -join ', ')).")
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }
        try {
            $found[$type] = @(Get-OneLoginSeededObject -Type $type @owned -ErrorAction Stop)
        } catch {
            $notListed.Add($type)
            $message = ("Could not list the seeded $($noun[$type]) objects, so none was removed: " +
                $_.Exception.Message)
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }
        if ($ownedParameter.ContainsKey($type)) {
            $owned[$ownedParameter[$type]] = @($found[$type] | ForEach-Object { [string]$_.id })
        }
    }
    $implied = @(& $keepWithProof $notListed.ToArray() | Sort-Object)
    if ($implied.Count -gt 0) {
        $message = ('Also left, because what was not listed is proved by them and without them no later ' +
            "teardown could claim it: $($implied -join ', ').")
        Add-TestStepFailure -ErrorList $errors -Message $message
    }

    foreach ($type in 'SelfRegistration', 'Hooks', 'Mappings', 'AppRules', 'ApiAuthorizations', 'Roles',
        'Groups', 'Policies', 'Apps') {
        if ($notListed -contains $type) { continue }
        try {
            $unproven = @(Get-OneLoginSeededObject -Type $type -Unproven @owned -ErrorAction Stop)
        } catch {
            $message = ("Could not list the $($noun[$type]) objects that carry the prefix and are not seeded: " +
                $_.Exception.Message)
            Add-TestStepFailure -ErrorList $errors -Message $message
            continue
        }
        foreach ($refused in $unproven) { $leftAlone.Add($refused) }
    }

    $pathOf = {
        param([string]$Type, $Object)
        switch ($Type) {
            'SelfRegistration' { "self_registration_profiles/$($Object.id)" }
            'Hooks' { "hooks/$($Object.id)" }
            'Mappings' { "mappings/$($Object.id)" }
            'AppRules' { "apps/$($Object.AppId)/rules/$($Object.id)" }
            'ApiAuthorizations' { "api_authorizations/$($Object.id)" }
            'Roles' { "roles/$($Object.id)" }
            'Groups' { "groups/$($Object.id)" }
            'Policies' { "policies/$($Object.id)" }
            'Apps' { "apps/$($Object.id)" }
            'Users' { "users/$($Object.id)" }
            'Attributes' { "users/custom_attributes/$($Object.id)" }
        }
    }
    $labelOf = {
        param([string]$Type, $Object)
        if ($Type -eq 'Users') { return [string]$Object.username }
        if ($Type -eq 'Attributes') { return [string]$Object.shortname }
        return [string]$Object.name
    }

    # Saved app secrets, by the app they open. Read only when the apps are going, so none of them is
    # touched under -Keep Apps.
    $secretByAppId = @{}
    if (-not $kept.Contains('Apps')) {
        foreach ($record in @(Get-OneLoginAppSecretRecord -Subdomain $connection.Subdomain)) { $secretByAppId[$record.AppId] = $record }
    }
    # Stop, so a record that cannot be removed lands in the catch and the teardown's errors.
    $secretArgs = @{ VaultPassword = $VaultPassword; ErrorAction = 'Stop' }
    $removeSecret = {
        param($Record)
        try {
            if (Remove-OneLoginAppSecret -Record $Record @secretArgs) { $secretsDeleted.Add($Record.Path) }
        } catch {
            $message = "Could not delete the saved client secret at $($Record.Path): $($_.Exception.Message)"
            Add-TestStepFailure -ErrorList $errors -Message $message
        }
    }
    $secretsDeleted = [System.Collections.Generic.List[string]]::new()

    $goneGroupId = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    # Deletes one object, and gives back the error when OneLogin refused.
    $deleteObject = {
        param([string]$Type, $Object)
        $label = & $labelOf $Type $Object
        $secret = if ($Type -eq 'Apps') { $secretByAppId[[string]$Object.id] } else { $null }
        if (-not $PSCmdlet.ShouldProcess($label, "Delete OneLogin $($noun[$Type])")) {
            # Under -WhatIf, name the saved secret that would go with the app; it removes nothing.
            if ($secret) { & $removeSecret $secret }
            return
        }
        try {
            $deleteArgs = @{
                Method = 'DELETE'; Path = (& $pathOf $Type $Object); Connection = $connection; IgnoreStatus = 404
            }
            $null = Invoke-OneLoginRequest @deleteArgs
        } catch {
            return $_
        }
        $removed[$Type]++
        if ($Type -eq 'Groups') { $null = $goneGroupId.Add([string]$Object.id) }
        if ($secret) {
            & $removeSecret $secret
            $secretByAppId.Remove([string]$Object.id)
        }
    }

    # OneLogin's documentation names one policy that it will not delete, the default one, with a 422, and
    # says nothing of one that a group uses. So an answer about the request itself is taken for that, and
    # any other one, such as a missing right or a fault of the service, for a policy that has to stay.
    $usedPolicy = [System.Collections.Generic.List[object]]::new()
    foreach ($type in $order) {
        if ($kept.Contains($type)) { continue }
        # An app rule goes with its app; it is deleted on its own only when the app stays.
        if ($type -eq 'AppRules' -and -not $kept.Contains('Apps')) { continue }
        if (@($found[$type]).Count -eq 0) { continue }

        Write-TestInformation ('Removing {0}' -f $noun[$type])
        $isRefused = $false
        foreach ($object in $found[$type]) {
            $refusal = & $deleteObject $type $object
            if ($null -eq $refusal) { continue }
            if ($type -eq 'Policies' -and $refusal.Exception.Data['OneLoginStatusCode'] -in 400, 409, 422) {
                $usedPolicy.Add($object)
                continue
            }
            $isRefused = $true
            $message = ("Could not delete $($noun[$type]) '$(& $labelOf $type $object)': " +
                $refusal.Exception.Message)
            Add-TestStepFailure -ErrorList $errors -Message $message
        }
        if (-not $isRefused) { continue }

        $implied = @(& $keepWithProof $type | Sort-Object)
        if ($implied.Count -gt 0) {
            $message = ("Also left, because the $($noun[$type]) that could not be deleted is proved by them and " +
                "without them no later teardown could claim it: $($implied -join ', ').")
            Add-TestStepFailure -ErrorList $errors -Message $message
        }
    }

    foreach ($policy in $usedPolicy) {
        $refusal = & $deleteObject 'Policies' $policy
        if ($null -eq $refusal) { continue }
        $message = "Could not delete $($noun['Policies']) '$($policy.name)': $($refusal.Exception.Message)"
        # A policy is proved by every group that uses it, so one that is still there is enough.
        $provingGroup = @($policy.GroupIds | Where-Object { -not $goneGroupId.Contains([string]$_) })
        if ($provingGroup.Count -eq 0) {
            $message += (' The groups that proved it are gone, so no later teardown can claim it: delete it ' +
                'by hand.')
        }
        Add-TestStepFailure -ErrorList $errors -Message $message
    }

    # Saved secrets whose app is no longer in the account, whatever removed it. Read against every
    # app in the account, not only the seeded ones, so a record is never deleted while its app lives.
    if ($secretByAppId.Count -gt 0) {
        $liveAppIds = $null
        try {
            $liveAppIds = @(Invoke-OneLoginRequest -Method GET -Path 'apps' -Paginate -Connection $connection |
                    Where-Object { $null -ne $_ } | ForEach-Object { [string]$_.id })
        } catch {
            $message = ("Could not list the account's apps, so saved client secrets of apps deleted elsewhere " +
                "were left: $($_.Exception.Message)")
            Add-TestStepFailure -ErrorList $errors -Message $message
        }
        if ($null -ne $liveAppIds) {
            foreach ($appId in @($secretByAppId.Keys)) {
                if ($liveAppIds -notcontains $appId) { & $removeSecret $secretByAppId[$appId] }
            }
        }
    }
    $appSecretsRemoved = $secretsDeleted.Count

    $result = & $buildResult $false

    Write-TestMessage -Message 'Teardown Summary' -Type Header
    Write-TestInformation ('Objects removed: {0}' -f $result.TotalRemoved)
    foreach ($type in $removed.Keys) { Write-TestInformation ('  {0,-17} {1}' -f $type, $removed[$type]) }
    if ($appSecretsRemoved -gt 0) { Write-TestInformation ('Saved app secrets deleted from this machine: {0}' -f $appSecretsRemoved) }
    if ($leftAlone.Count -gt 0) {
        Write-TestInformation ('Left alone, because they could not be proved seeded: {0}' -f $leftAlone.Count)
        foreach ($item in $leftAlone) { Write-TestInformation ('  {0} {1} ({2}): {3}' -f $noun[$item.Type], $item.Name, $item.Id, $item.Reason) }
    }
    foreach ($message in $errors) { Write-TestInformation ('  ! {0}' -f $message) }

    if ($PassThru) { return $result }
}
