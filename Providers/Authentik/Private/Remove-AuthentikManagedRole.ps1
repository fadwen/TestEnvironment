function Remove-AuthentikManagedRole {
    <#
    .SYNOPSIS
        Removes the hidden roles that Authentik leaves behind when an account is deleted

    .DESCRIPTION
        Authentik gives some users a hidden role of their own, named ak-managed-role--user-<pk>, to
        carry object permissions: every outpost's service account has one, for instance. Deleting the
        user does not delete the role, and nothing else ever names it, so for a user the seed owns it
        is ours by construction.

        It is removed after the user, because Authentik makes it again for a user that still exists:
        a role deleted before its outpost was back by the time the outpost went. The user's key has to
        be read before that, since it is the only thing the role can be proved by. The one exception is
        the account that a session runs on: nothing can be removed after it, so its role goes first,
        with -BeforeAccount.

        An account that is not known to be deleted is asked for, because a deletion can work and still
        answer with an error. The first question without an answer is the last, so that an instance
        that is down is not asked about every account in turn.

        No error is written for a role that may be left. Message names every one of them, because a
        later teardown does not find the role of an account that is gone, and the caller reports it
        where its own failures go.

    .PARAMETER Account
        The accounts whose deletion has been tried, each with pk and username.

    .PARAMETER RemovedKey
        The pk of each account that is known to be deleted.

    .PARAMETER BeforeAccount
        Removes the roles of accounts that still exist, for a session that cannot do it afterwards.
        Roles that cannot be listed are then a terminating error, so that the caller does not go on to
        delete the account.

    .PARAMETER Connection
        The connection to use.

    .INPUTS
        None.

    .OUTPUTS
        AuthentikManagedRoleRemoval. Removed, the names of the deleted roles with the account of each;
        Message, what may be left and why, or $null.

    .EXAMPLE
        Remove-AuthentikManagedRole -Account $users -RemovedKey $users.pk -Connection $connection

        DESCRIPTION: Removes the hidden roles of users that were deleted
        OUTPUT: The names of the roles, and a message when one may be left
        USE CASE: A teardown, or the replacement of the service account

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('AuthentikManagedRoleRemoval')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Account,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$RemovedKey = @(),

        [Parameter()]
        [switch]$BeforeAccount,

        [Parameter(Mandatory)]
        [hashtable]$Connection
    )

    $usernameByRole = @{}
    $left = [System.Collections.Generic.List[string]]::new()
    $reasons = [System.Collections.Generic.List[string]]::new()
    $isUnanswered = $false

    foreach ($user in $Account) {
        $roleName = 'ak-managed-role--user-{0}' -f $user.pk
        # Under -WhatIf nothing is deleted, and the preview names the roles of all of them.
        $isGone = $BeforeAccount -or $WhatIfPreference -or $RemovedKey -contains [string]$user.pk
        if (-not $isGone -and -not $isUnanswered) {
            $requestArgs = @{
                Method = 'GET'
                Path = "/core/users/$($user.pk)/"
                Connection = $Connection
                IgnoreStatus = 404
            }
            try {
                if ($null -ne (Invoke-AuthentikRequest @requestArgs)) { continue }
                $isGone = $true
            } catch {
                $isUnanswered = $true
                $reasons.Add("Could not tell whether the account still exists: $($_.Exception.Message)")
            }
        }
        if ($isGone) { $usernameByRole[$roleName] = $user.username } else { $left.Add($roleName) }
    }

    $removed = [System.Collections.Generic.List[string]]::new()
    if ($usernameByRole.Count -gt 0) {
        $requestArgs = @{
            Method = 'GET'
            Path = '/rbac/roles/'
            Query = @{ search = 'ak-managed-role--user-' }
            Connection = $Connection
            Paginate = $true
        }
        $items = @()
        try {
            $items = @(Invoke-AuthentikRequest @requestArgs |
                    Where-Object { $usernameByRole.ContainsKey([string]$_.name) } |
                    ForEach-Object {
                        [PSCustomObject]@{
                            Name = '{0} ({1})' -f $_.name, $usernameByRole[[string]$_.name]
                            Path = "/rbac/roles/$($_.pk)/"
                        }
                    })
        } catch {
            if ($BeforeAccount -or $WhatIfPreference) { $PSCmdlet.ThrowTerminatingError($_) }
            $left.AddRange([string[]]@($usernameByRole.Keys))
            $reasons.Add("Could not list the hidden roles: $($_.Exception.Message)")
        }
        foreach ($answer in @(Remove-AuthentikObject -Item $items -Kind 'managed user role' -Connection $Connection)) {
            if ($answer.Success) {
                $removed.Add($answer.Name)
            } else {
                $left.Add($answer.Name)
                $reasons.Add($answer.Error)
            }
        }
    }

    $message = $null
    if ($left.Count -gt 0) {
        $message = "These hidden roles may be left: $(@($left | Sort-Object) -join ', '). A later teardown does " +
        'not find the role of an account that is gone, so delete any that remains by hand. ' +
        (@($reasons | Select-Object -Unique) -join ' ')
    }
    [PSCustomObject]@{
        PSTypeName = 'AuthentikManagedRoleRemoval'
        Removed = $removed.ToArray()
        Message = $message
    }
}
