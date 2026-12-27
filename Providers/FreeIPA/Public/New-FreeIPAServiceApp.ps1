function New-FreeIPAServiceApp {
    <#
    .SYNOPSIS
        Creates the automation service account the module connects as from then on

    .DESCRIPTION
        FreeIPA's equivalent of a service app is a user with no shell whose only purpose is the
        API. This creates one with a random password, adds it to the admins group so it can
        create and delete everything the seed touches, and then deals with the two things
        FreeIPA does to a fresh password: the random one the server handed back is expired the
        moment it was set, so it is changed once as the user to a second random one, which is
        current; and the realm's policy would expire that on its own schedule, so the
        account's password expiry is set far into the future. The account is then proven by
        logging in with it, and the credential record that Connect-FreeIPAEnvironment
        -ServiceAccount reads is written, with the pinned certificate authority inside it.

        The password is written where the record says: into a SecretStore vault under
        -UseSecretStore, which is proven usable before the account exists so a created account
        is never left without a saved password, or DPAPI-protected in the record itself.

        The account is a seeded user in every respect but one: teardown keeps it unless told
        otherwise, because it is the credential doing the tearing down.

    .PARAMETER CredentialPath
        Where to write the credential record, when not the default location.
        The default is named after the host alone. When the file there belongs to another account
        that still exists, the command ends with an error and changes nothing, because that file
        holds the only copy of its credential.

    .PARAMETER UseSecretStore
        Keep the password in a SecretStore vault rather than in the record. Required off Windows, where
        the record cannot be encrypted and the command ends with an error without this.

    .PARAMETER VaultName
        The vault to use with -UseSecretStore.

    .PARAMETER VaultPassword
        The password of the SecretStore, when it is not the module default. It is used with
        -UseSecretStore, and also without it when the old record keeps its password in a vault.

    .PARAMETER Force
        Replace an existing service account and mint a new password.
        It also writes over a credential file at the record path that is not JSON or names no
        service, but never over the record of another account that still exists: use -CredentialPath
        for that.

    .PARAMETER PassThru
        Returns the result object.

    .INPUTS
        None.

    .OUTPUTS
        FreeIPAServiceApp, with BaseUrl, Username, AdminGroup, CredentialPath, Protection,
        VaultName, HandoverVerified and Warnings.

    .EXAMPLE
        New-FreeIPAServiceApp

        DESCRIPTION: Creates the service account and writes the record
        OUTPUT: A banner naming the command to connect with from now on
        USE CASE: Once per realm, after connecting with an administrator's credential

    .EXAMPLE
        New-FreeIPAServiceApp -UseSecretStore -Force

        DESCRIPTION: Replaces the account and keeps the new password in the vault
        OUTPUT: The banner, and the result under -PassThru
        USE CASE: Rotating the password, or moving it off disk on a shared machine

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialPath',
        Justification = 'A file path to a credential record, not a credential.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('FreeIPAServiceApp')]
    param(
        [Parameter()]
        [string]$CredentialPath,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = 'FreeIPAEnvironment',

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
        $connection = Get-FreeIPAConnection
        $marker = Get-FreeIPASeedMarker -Connection $connection
        $username = Get-FreeIPAServiceAccountName -Marker $marker
        $recordPath = Get-FreeIPACredentialPath -BaseUrl $connection.BaseUrl -Path $CredentialPath
        $adminGroup = 'admins'

        # --- An existing account ----------------------------------------------------------------
        $existing = Invoke-FreeIPARequest -Method 'user_show' -Arguments $username -IgnoreError 'NotFound' -Connection $connection

        if ($existing -and -not $Force) {
            $message = ("'$username' already exists. Use -Force to replace it and mint a new password, or " +
                'Get-TestServiceApp to see what is stored.')
            $errorArgs = @{ ErrorId = 'FreeIPAServiceAccountExists'; Category = 'ResourceExists'; TargetObject = $username }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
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
            FindAccount = ${function:Get-FreeIPACredentialRecordAccount}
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
            $nameArgs = @{ Provider = 'FreeIPA'; BaseUrl = $connection.BaseUrl; Account = $username }
            $replacedArgs['SecretName'] = Get-TestVaultSecretName @nameArgs
        }
        $replaced = Get-TestReplacedSecret @replacedArgs

        $action = 'Create an admins-group service account with a random password'
        if ($null -ne $replaced) { $action += ", $($replaced.Consequence)" }
        if (-not $PSCmdlet.ShouldProcess($username, $action)) {
            return
        }

        # --- The vault, before anything is created ----------------------------------------------
        if ($UseSecretStore) {
            $vault = Initialize-TestSecretVault -VaultName $VaultName -VaultPassword $VaultPassword -Install
            if (-not $vault -or -not $vault.Available) {
                $message = "Vault '$VaultName' is not usable, so nothing was created."
                $errorArgs = @{ ErrorId = 'FreeIPAVaultNotUsable'; Category = 'ResourceUnavailable'; TargetObject = $username }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
            }
        }

        if ($existing) {
            Write-Verbose "Replacing service account $username"
            $null = Invoke-FreeIPARequest -Method 'user_del' -Arguments $username -Connection $connection
        }

        # --- Create ------------------------------------------------------------------------------
        # The server mints the first password and hands it back once. It is expired on arrival,
        # as every admin-set password is, so it is changed immediately as the user.
        $created = Invoke-FreeIPARequest -Method 'user_add' -Arguments $username -Connection $connection -Options @{
            givenname = 'TestEnvironment'
            sn = 'Automation'
            cn = '{0}Automation' -f $marker.Prefix
            displayname = '{0}Automation' -f $marker.Prefix
            userclass = @($marker.Tag)
            loginshell = '/sbin/nologin'
            random = $true
        }
        if (-not $created -or -not $created.result -or -not $created.result.randompassword) {
            $message = 'FreeIPA created the service account but returned no password.'
            $errorArgs = @{ ErrorId = 'FreeIPANoPasswordReturned'; Category = 'InvalidResult'; TargetObject = $username }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
        }
        $initial = [string]$created.result.randompassword

        $password = New-TestPassword -Length 32
        $securePassword = ConvertTo-TestSecureString -PlainText $password
        $changeArgs = @{
            Connection = $connection
            Username = $username
            OldPassword = ConvertTo-TestSecureString -PlainText $initial
            NewPassword = $securePassword
            Confirm = $false
        }
        Set-FreeIPAPassword @changeArgs

        # Far enough out that the realm's policy never expires it underneath a run. Connect still
        # rotates on 'password-expired' should an administrator shorten it by hand.
        try {
            $null = Invoke-FreeIPARequest -Method 'user_mod' -Arguments $username -Connection $connection -Options @{
                krbpasswordexpiration = ConvertTo-FreeIPADateTime -Value ([DateTimeOffset]::UtcNow.AddYears(10))
            }
        } catch {
            $warnings += ("Could not extend the password expiry: $(Get-TestErrorMessage -ErrorRecord $_). " +
                "The realm's policy applies and the connect will rotate the password when it expires.")
            Write-Warning $warnings[-1]
        }

        # --- Rights ------------------------------------------------------------------------------
        try {
            $membership = Invoke-FreeIPARequest -Method 'group_add_member' -Arguments $adminGroup -Connection $connection -Options @{ user = @($username) }
            if ($membership -and $membership.completed -ne 1) {
                throw "the realm reported $($membership.completed) completed additions"
            }
        } catch {
            $warnings += ("Could not add the account to '$adminGroup': $(Get-TestErrorMessage -ErrorRecord $_). " +
                'It exists but cannot seed anything until it has rights.')
            Write-Warning $warnings[-1]
        }

        # --- The record --------------------------------------------------------------------------
        $exportArgs = @{
            Path = $recordPath
            BaseUrl = $connection.BaseUrl
            Username = $username
            Password = $securePassword
            CaCertificate = $connection.CaCertificate
            UseSecretStore = $UseSecretStore
            VaultName = $VaultName
            Confirm = $false
        }
        if ($VaultPassword) { $exportArgs['VaultPassword'] = $VaultPassword }
        $stored = Export-FreeIPACredential @exportArgs
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # --- Handover ------------------------------------------------------------------------------
    $handover = $false
    $probeHttp = $null
    try {
        $probeHttp = New-FreeIPAHttpClient -BaseUrl $connection.BaseUrl -CaCertificate $connection.CaCertificate
        $probe = @{
            BaseUrl = $connection.BaseUrl; Username = $username; Password = $password; AuthType = 'ServiceAccount'
            Client = $probeHttp.Client; Cookies = $probeHttp.Cookies; ApiVersion = $connection.ApiVersion
        }
        $login = Connect-FreeIPASession -Connection $probe
        if (-not $login.Success) { throw "login was rejected ($($login.Reason))" }
        $who = Invoke-FreeIPARequest -Method 'whoami' -Connection $probe
        $handover = [bool]($who -and $who.arguments -and (@($who.arguments)[0]) -eq $username)
    } catch {
        $warnings += "The account was created but its password did not authenticate: $($_.Exception.Message)"
        Write-Warning $warnings[-1]
    } finally {
        if ($probeHttp) { $probeHttp.Client.Dispose() }
    }

    Write-TestInformation ''
    Write-TestInformation '  Bootstrap complete. From now on, connect as the service account:' -ForegroundColor Green
    Write-TestInformation ''
    Write-TestInformation "    Connect-TestEnvironment -Provider FreeIPA -BaseUrl $($connection.BaseUrl) -ServiceAccount" -ForegroundColor Cyan
    Write-TestInformation ''
    if ($UseSecretStore) {
        Write-TestInformation "    (password in vault '$VaultName'; the account comes from the record at $recordPath)" -ForegroundColor DarkGray
    } else {
        Write-TestInformation "    (password $($stored.Protection)-protected in the record at $recordPath)" -ForegroundColor DarkGray
    }
    Write-TestInformation ''

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'FreeIPAServiceApp'
            BaseUrl = $connection.BaseUrl
            Username = $username
            AdminGroup = $adminGroup
            CredentialPath = $recordPath
            Protection = $stored.Protection
            VaultName = $stored.VaultName
            HandoverVerified = $handover
            Warnings = $warnings
        }
    }
}
