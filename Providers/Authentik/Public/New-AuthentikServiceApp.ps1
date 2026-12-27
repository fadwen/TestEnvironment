function New-AuthentikServiceApp {
    <#
    .SYNOPSIS
        Creates the automation service account the module connects as from then on

    .DESCRIPTION
        Authentik's equivalent of a service app is a service account: a user of the
        service_account type carrying a token. The account-creation call returns a token of
        its own, but that one has the app-password intent, which the API refuses as a bearer
        credential; a live run proved it with 'Token invalid/expired'. So this creates the
        account, replaces that token with one of the api intent and no expiry, reads its key
        back, places the account under the seed path with the seed tag, adds it to the
        instance's superuser group so it can create and delete everything the seed touches,
        proves the token by calling the API with it, and writes the credential record that
        Connect-AuthentikEnvironment -ServiceAccount reads.

        The token is written where the record says: into a SecretStore vault under
        -UseSecretStore, which is proven usable before the account exists so a created
        account is never left without a saved token, or DPAPI-protected in the record itself.

        The account is a seeded user in every respect but one: teardown keeps it unless told
        otherwise, because it is the credential doing the tearing down.

    .PARAMETER CredentialPath
        Where to write the credential record, when not the default location.
        The default is named after the host alone. When the file there belongs to another account
        that still exists, the command ends with an error and changes nothing, because that file
        holds the only copy of its credential.

    .PARAMETER UseSecretStore
        Keep the token in a SecretStore vault rather than in the record. Required off Windows, where
        the record cannot be encrypted and the command ends with an error without this.

    .PARAMETER VaultName
        The vault to use with -UseSecretStore.

    .PARAMETER VaultPassword
        The password of the SecretStore, when it is not the module default. It is used with
        -UseSecretStore, and also without it when the old record keeps its token in a vault.

    .PARAMETER Force
        Replace an existing service account and mint a new token. The hidden role Authentik may have
        made for the old account is removed after it; one that may be left is named in a warning and
        in Warnings. A session that is signed in as that account is refused, because it could not
        make the new one: connect with an API token of another administrator.
        It also writes over a credential file at the record path that is not JSON or names no
        service, but never over the record of another account that still exists: use -CredentialPath
        for that.

    .PARAMETER PassThru
        Returns the result object.

    .INPUTS
        None.

    .OUTPUTS
        AuthentikServiceApp, with BaseUrl, Username, UserPk, SuperuserGroup, CredentialPath,
        Protection, VaultName, HandoverVerified and Warnings.

    .EXAMPLE
        New-AuthentikServiceApp

        DESCRIPTION: Creates the service account and writes the record
        OUTPUT: A banner naming the command to connect with from now on
        USE CASE: Once per instance, after connecting with an API token

    .EXAMPLE
        Connect-AuthentikEnvironment -BaseUrl $url -ApiToken $adminToken
        New-AuthentikServiceApp -UseSecretStore -Force

        DESCRIPTION: Replaces the account and keeps the new token in the vault. The first command
            connects as another administrator, because a session that runs on the account cannot
            replace it
        OUTPUT: The banner, and the result under -PassThru
        USE CASE: Rotating the token, or moving it off disk on a shared machine

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialPath',
        Justification = 'A file path to a credential record, not a credential.')]
    # The handover banner is an instruction to the person who just bootstrapped, naming the exact
    # command to connect with from now on. It must survive a caller who is capturing the output.
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('AuthentikServiceApp')]
    param(
        [Parameter()]
        [string]$CredentialPath,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = 'AuthentikEnvironment',

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$PassThru
    )

    $warnings = @()

    # One try around everything that can fail. A request that failed ends with throw, and where no try
    # is on the stack a caller's -ErrorAction SilentlyContinue steps over that: the next statement
    # would delete the old account, or write a record for one that was never made.
    try {
        $connection = Get-AuthentikConnection
        $marker = Get-AuthentikSeedMarker -Connection $connection
        $username = Get-AuthentikServiceAccountName -Marker $marker
        $recordPath = Get-AuthentikCredentialPath -BaseUrl $connection.BaseUrl -Path $CredentialPath

        # --- An existing account ----------------------------------------------------------------
        $requestArgs = @{
            Method = 'GET'
            Path = '/core/users/'
            Query = @{ username = $username }
            Connection = $connection
            Paginate = $true
        }
        $existing = @(Invoke-AuthentikRequest @requestArgs)

        if ($existing.Count -gt 0 -and -not $Force) {
            $message = ("'$username' already exists (pk $($existing[0].pk)). Use -Force to replace it and mint " +
                'a new token, or Get-TestServiceApp to see what is stored.')
            $errorArgs = @{ ErrorId = 'AuthentikServiceAccountExists'; Category = 'ResourceExists'; TargetObject = $username }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
        }
        if ($existing.Count -gt 0) {
            # The account goes before the new one is made, so a session that runs on it would be cut off
            # in between, with the old account gone and no new one.
            if (Test-AuthentikOwnAccount -Connection $connection -Username $username) {
                $message = ("This session is signed in as '$username', the account that -Force replaces, so it " +
                    'could not create the new one. Nothing was changed. Connect with an API token of another ' +
                    'administrator and run this again.')
                $errorArgs = @{ ErrorId = 'AuthentikServiceAccountInUse'; Category = 'InvalidOperation'; TargetObject = $username }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
            }
        }

        # Before anything is created: off Windows the record cannot hold the secret.
        Assert-TestSecretProtection -UseSecretStore:$UseSecretStore

        # --- The record of another account --------------------------------------------------------
        # The file is named after the host alone. An account made under another prefix has its only
        # credential there, and the last step here writes over it.
        # The teardown asks the same function, so the two read a record alike.
        $recordArgs = @{
            Path = $recordPath
            ServiceUrl = $connection.BaseUrl
            ServiceField = 'baseUrl'
            FindAccount = ${function:Get-AuthentikCredentialRecordAccount}
            FindAccountParameter = @{ Connection = $connection; SkipUsername = $username }
            AllowUnreadable = $Force
        }
        Assert-TestCredentialRecordFree @recordArgs

        # The vault secret that only the record written over at the end names. Looked up here as well as
        # there, so that the question names it and a vault that cannot be looked up changes nothing.
        $replacedArgs = @{
            Path = $recordPath
            ServiceField = 'baseUrl'
            ServiceValue = $connection.BaseUrl
        }
        if ($UseSecretStore) {
            $replacedArgs['VaultName'] = $VaultName
            $nameArgs = @{ Provider = 'Authentik'; BaseUrl = $connection.BaseUrl; Account = $username }
            $replacedArgs['SecretName'] = Get-TestVaultSecretName @nameArgs
        }
        $replaced = Get-TestReplacedSecret @replacedArgs

        $action = 'Create a superuser service account with a non-expiring api-intent token'
        if ($null -ne $replaced) { $action += ", $($replaced.Consequence)" }
        if (-not $PSCmdlet.ShouldProcess($username, $action)) {
            return
        }

        # --- The vault, before anything is created ----------------------------------------------
        if ($UseSecretStore) {
            $vault = Initialize-TestSecretVault -VaultName $VaultName -VaultPassword $VaultPassword -Install
            if (-not $vault -or -not $vault.Available) {
                $message = "Vault '$VaultName' is not usable, so nothing was created."
                $errorArgs = @{ ErrorId = 'AuthentikVaultNotUsable'; Category = 'ResourceUnavailable'; TargetObject = $username }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
            }
        }

        if ($existing.Count -gt 0) {
            Write-Verbose "Replacing service account $username (pk $($existing[0].pk))"
            $requestArgs = @{
                Method = 'DELETE'
                Path = "/core/users/$($existing[0].pk)/"
                Connection = $connection
                IgnoreStatus = 404
            }
            $deleteFailure = $null
            try {
                $null = Invoke-AuthentikRequest @requestArgs
            } catch {
                $deleteFailure = $_
            }

            # Also after a failure: the deletion can have worked and still have answered with an error,
            # and no later run knows the key that the role is found by.
            $roleArgs = @{
                Account = $existing[0]
                RemovedKey = @(if ($null -eq $deleteFailure) { [string]$existing[0].pk })
                Connection = $connection
                Confirm = $false
            }
            $roleOutcome = Remove-AuthentikManagedRole @roleArgs
            if ($roleOutcome.Message) {
                $warnings += $roleOutcome.Message
                Write-Warning $roleOutcome.Message
            }
            if ($null -ne $deleteFailure) { $PSCmdlet.ThrowTerminatingError($deleteFailure) }
        }

        # --- Create ------------------------------------------------------------------------------
        $requestArgs = @{ Method = 'POST'; Path = '/core/users/service_account/'; Connection = $connection }
        $created = Invoke-AuthentikRequest @requestArgs -Body @{
            name = $username
            create_group = $false
            expiring = $false
        }
        if (-not $created -or -not $created.user_pk) {
            $message = 'Authentik created the service account but returned no user.'
            $errorArgs = @{ ErrorId = 'AuthentikNoUserReturned'; Category = 'InvalidResult'; TargetObject = $username }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
        }
        $userPk = [int]$created.user_pk

        # The creation call's token has the app_password intent and is refused as a bearer
        # credential. It is removed rather than left as an unused way in, and an api-intent
        # token is minted in its place, whose key the API hands back exactly once through
        # view_key.
        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/core/tokens/'
                Query = @{ user__username = $username; intent = 'app_password' }
                Connection = $connection
                Paginate = $true
            }
            $leftover = @(Invoke-AuthentikRequest @requestArgs)
            foreach ($item in $leftover) {
                $requestArgs = @{
                    Method = 'DELETE'
                    Path = "/core/tokens/$($item.identifier)/"
                    Connection = $connection
                    IgnoreStatus = 404
                }
                $null = Invoke-AuthentikRequest @requestArgs
            }
        } catch {
            Write-Verbose "Could not remove the app-password token: $($_.Exception.Message)"
        }

        $tokenIdentifier = '{0}-api' -f $username
        $null = Invoke-AuthentikRequest -Method POST -Path '/core/tokens/' -Connection $connection -Body @{
            identifier = $tokenIdentifier
            intent = 'api'
            user = $userPk
            expiring = $false
            description = 'TestEnvironment automation. Safe to delete; teardown removes it with the account.'
        }
        $requestArgs = @{
            Method = 'GET'
            Path = "/core/tokens/$tokenIdentifier/view_key/"
            Connection = $connection
        }
        $key = Invoke-AuthentikRequest @requestArgs
        if (-not $key -or -not $key.key) {
            $message = "Authentik created the token '$tokenIdentifier' but did not return its key."
            $errorArgs = @{ ErrorId = 'AuthentikNoTokenKeyReturned'; Category = 'InvalidResult'; TargetObject = $username }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
        }
        $token = [string]$key.key

        # Stamped like every other seeded user, so it is found by the same evidence and kept
        # apart only by its reserved username.
        $attributes = [ordered]@{}
        $attributes[$marker.Attribute] = $marker.Tag
        $attributes['labKey'] = $username
        $null = Invoke-AuthentikRequest -Method PATCH -Path "/core/users/$userPk/" -Connection $connection -Body @{
            name = '{0}Automation' -f $marker.Prefix
            path = $marker.UserPath
            attributes = $attributes
        }

        # --- Rights ------------------------------------------------------------------------------
        $superuserGroup = $null
        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/core/groups/'
                Query = @{ is_superuser = 'true' }
                Connection = $connection
                Paginate = $true
            }
            $superusers = @(Invoke-AuthentikRequest @requestArgs)
            if ($superusers.Count -eq 0) { throw 'no superuser group exists in this instance' }
            $superuserGroup = $superusers[0]
            $requestArgs = @{
                Method = 'POST'
                Path = "/core/groups/$($superuserGroup.pk)/add_user/"
                Body = @{ pk = $userPk }
                Connection = $connection
            }
            $null = Invoke-AuthentikRequest @requestArgs
        } catch {
            $reason = Get-TestErrorMessage -ErrorRecord $_
            $warnings += ("Could not add the account to a superuser group: $reason. " +
                'It exists but cannot seed anything until it has rights.')
            Write-Warning $warnings[-1]
        }

        # --- The record --------------------------------------------------------------------------
        $exportArgs = @{
            Path = $recordPath
            BaseUrl = $connection.BaseUrl
            Username = $username
            UserPk = $userPk
            Token = ConvertTo-TestSecureString -PlainText $token
            UseSecretStore = $UseSecretStore
            VaultName = $VaultName
            Confirm = $false
        }
        if ($VaultPassword) { $exportArgs['VaultPassword'] = $VaultPassword }
        $stored = Export-AuthentikCredential @exportArgs
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Handover ------------------------------------------------------------------------------
    $handover = $false
    try {
        $probe = @{
            BaseUrl = $connection.BaseUrl
            AuthorizationHeader = "Bearer $token"
            AuthType = 'ServiceAccount'
        }
        $me = Invoke-AuthentikRequest -Method GET -Path '/core/users/me/' -Connection $probe
        $handover = [bool]($me -and $me.user -and $me.user.username -eq $username)
    } catch {
        $warnings += "The account was created but its token did not authenticate: $($_.Exception.Message)"
        Write-Warning $warnings[-1]
    }

    Write-TestInformation ''
    Write-TestInformation '  Bootstrap complete. From now on, connect as the service account:' -ForegroundColor Green
    Write-TestInformation ''
    $command = "    Connect-TestEnvironment -Provider Authentik -BaseUrl $($connection.BaseUrl) -ServiceAccount"
    Write-TestInformation $command -ForegroundColor Cyan
    Write-TestInformation ''
    if ($UseSecretStore) {
        $note = "    (token in vault '$VaultName'; the account comes from the record at $recordPath)"
        Write-TestInformation $note -ForegroundColor DarkGray
    } else {
        $note = "    (token $($stored.Protection)-protected in the record at $recordPath)"
        Write-TestInformation $note -ForegroundColor DarkGray
    }
    Write-TestInformation ''

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'AuthentikServiceApp'
            BaseUrl = $connection.BaseUrl
            Username = $username
            UserPk = $userPk
            SuperuserGroup = $(if ($superuserGroup) { $superuserGroup.name } else { $null })
            CredentialPath = $recordPath
            Protection = $stored.Protection
            VaultName = $stored.VaultName
            HandoverVerified = $handover
            Warnings = $warnings
        }
    }
}
