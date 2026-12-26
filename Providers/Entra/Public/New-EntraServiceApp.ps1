function New-EntraServiceApp {
    <#
    .SYNOPSIS
        Bootstraps a dedicated application for this module, and hands over to it

    .DESCRIPTION
        Creates the application the module authenticates as from then on, so that the only
        thing a human ever has to do interactively is authorise it once.

        The flow mirrors OktaTestEnvironment's, which trades a pasted SSWS token for an OAuth
        service app. Entra has no pasted token to trade - there is no long-lived personal API
        key - so the bootstrap credential is the human themselves, signed in by device code.
        Everything after that is app-only:

        1. Generate an RSA key pair locally. **Only the public half is ever sent.** The private
           key stays on this machine, in the certificate store, and Entra never sees it.
        2. Create the application and upload the public key as a credential.
        3. Create its service principal.
        4. Grant admin consent for the application permissions it needs. Consent for an
           application permission IS an appRoleAssignment on the Microsoft Graph service
           principal, which is why this step needs a Global Administrator and cannot be done
           by the application itself.
        5. Prove the handover works by acquiring a token as the new application before
           reporting success. An application that exists and cannot authenticate is worse than
           no application, because the failure surfaces later and somewhere else.

        The credential record is written to ~/.testenvironment/, outside the repository.
        It records which application and which certificate to use; the private key is not in
        it, because the key lives in the certificate store, or with -UseSecretStore in a vault.
        Only Windows encrypts a key in the certificate store in a way this module can rely on, so
        on Linux and macOS -UseSecretStore is required, and so it is on Windows in a session where
        DPAPI does not work. Without it the command is refused there before it changes anything.

        Every step ends the command when it fails, the storing of the key and the writing of
        the record included. A failure after step 2 leaves the application in the tenant, and
        the error names it: run again with -Force to replace it.

        A tenant has one service app, because its credential record and vault secret are named
        after the tenant. While the record names another application that still exists, made under
        another -DisplayName or prefix, the command refuses before it changes anything, and so it
        does when it cannot find out whether that application exists or whether an application of
        this name does.

        When the old record keeps its key in the certificate store, that certificate and its private
        key are removed once the new record is written. That is so when -Force replaces its
        application, and also without -Force when the application is already gone from the tenant. An
        application deleted in the portal can be restored for 30 days and would need that key, so the
        question and -WhatIf name the certificate. The key stays when the record does not name this
        tenant.

        A key that the old record keeps in a vault goes the same way, and the question and -WhatIf name
        it too. The new key is written over it when it goes to a SecretStore vault under the same
        name, whatever the vaults are called: SecretStore has one store for each user, and two vault
        names are two names for it. When the new key goes to the certificate store, or to a vault of
        another extension, the old key and the password that unwraps it are removed from their vault
        once the new record is written, because no record names them any more. That needs a record
        that names this tenant; a key that is written over is named without one as well.

        > **RoleManagement.ReadWrite.Directory is privileged.** It is included by default
        > because the module seeds custom directory roles, and it permits creating and
        > assigning directory roles - an escalation path. Pass -Scope without it, and skip the
        > DirectoryRoles seeding step, if that is not a trade you want.

    .PARAMETER DisplayName
        Name for the application. The seed prefix is applied automatically. A tenant has one
        service app, so while the credential record names an application of another name that
        still exists, a bootstrap under this name is refused.

    .PARAMETER Scope
        Application permissions to grant. Defaults to every permission marked Required in the
        seed data, plus RoleManagement.ReadWrite.Directory.

    .PARAMETER CertificateValidityDays
        How long the generated certificate is valid for

    .PARAMETER Force
        Replaces the bootstrapped application of this -DisplayName and prefix; every application
        of that name is deleted. When one cannot be deleted, the
        command ends before it makes a new one, so that two applications never share the name.
        -Force replaces nothing else: while the credential record names an application of another
        name that still exists, the command is still refused.

    .PARAMETER PassThru
        Returns the details of what was created

    .PARAMETER UseSecretStore
        Keep the private key in a SecretStore vault rather than in the certificate store,
        installing SecretManagement and SecretStore if they are missing. Nothing is created when
        the vault cannot be used. Required on Linux and macOS.

    .PARAMETER VaultName
        The vault to use with -UseSecretStore. Defaults to EntraEnvironment.

    .PARAMETER VaultPassword
        The password of the SecretStore, when it is not the module default. It is used with
        -UseSecretStore, and also without it when the old record keeps its key in a vault.

    .INPUTS
        None.

    .OUTPUTS
        EntraServiceApp when -PassThru is supplied

    .EXAMPLE
        Connect-EntraEnvironment -TenantId $tenantId -Interactive
        New-EntraServiceApp -PassThru

        DESCRIPTION: Signs a human in once, then creates and authorises the application
        OUTPUT: The application id, the certificate thumbprint, and the granted permissions
        USE CASE: First run against a new tenant

    .EXAMPLE
        Connect-EntraEnvironment -TenantId $tenantId -Interactive
        New-EntraServiceApp -Scope User.ReadWrite.All, Group.ReadWrite.All

        DESCRIPTION: Grants only what a directory-only seed needs
        OUTPUT: None
        USE CASE: Deliberately withholding the privileged permissions

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType('EntraServiceApp')]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$DisplayName = 'ServiceApp',

        [Parameter()]
        [string[]]$Scope,

        [Parameter()]
        [ValidateRange(30, 1095)]
        [int]$CertificateValidityDays = 365,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName = 'EntraEnvironment',

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$PassThru
    )

    # One try around everything that can fail, through the credential record. A failed step
    # ends with ThrowTerminatingError, and where no try is on the stack a caller's
    # -ErrorAction SilentlyContinue steps over a plain throw: the steps after it would run on
    # with no application and write a record that names none.
    $certificate = $null
    try {
        $connection = Get-EntraConnection
        $marker = Get-EntraSeedMarker -Connection $connection
        $appName = '{0}{1}' -f $marker.Prefix, $DisplayName

        if ($connection.AuthMode -ne 'DeviceCode') {
            Write-Warning ("Bootstrapping while connected app-only. Granting admin consent needs a Global " +
                "Administrator, which an application usually is not - if this fails with Authorization_RequestDenied, " +
                "reconnect with -Interactive and run it again.")
        }

        # --- Permissions -------------------------------------------------------------------
        $catalogue = @(Get-EntraSeedData -Name 'EntraServiceAppPermissions')
        $wanted = if ($Scope) {
            $unknown = @($Scope | Where-Object { $catalogue.Permission -notcontains $_ })
            if ($unknown) {
                $errorArgs = @{
                    Message = ("Unknown permission(s): $($unknown -join ', '). Known: " +
                        ($catalogue.Permission -join ', '))
                    ErrorId = 'EntraServiceAppUnknownPermission'
                    Category = [System.Management.Automation.ErrorCategory]::InvalidArgument
                    TargetObject = ($unknown -join ', ')
                }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
            }
            @($catalogue | Where-Object { $Scope -contains $_.Permission })
        } else {
            $catalogue
        }

        Write-Verbose "Granting $($wanted.Count) application permission(s)"

        # --- An existing bootstrap ---------------------------------------------------------
        # Before the vault, which -UseSecretStore may install and configure: a refused bootstrap
        # changes nothing.
        $existingApps = @()
        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/applications'
                Connection = $connection
                Paginate = $true
                ConsistencyLevel = $true
                Query = @{
                    '$filter' = "displayName eq '$($appName.Replace("'", "''"))'"
                    '$select' = 'id,appId,displayName'
                }
            }
            $existingApps = @(Invoke-EntraRequest @requestArgs)
        } catch {
            # Read as no app, a failed lookup would make a second app of the same name.
            $errorArgs = @{
                Message = "Could not check for an existing '$appName', so nothing was changed: $($_.Exception.Message)"
                ErrorId = 'EntraServiceAppLookupFailed'
                Category = [System.Management.Automation.ErrorCategory]::ReadError
                TargetObject = $appName
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }
        $existingIds = @($existingApps | ForEach-Object { [string]$_.appId })

        if ($existingApps.Count -gt 0 -and -not $Force) {
            Write-Warning ("'$appName' already exists (appId $($existingIds -join ', ')). Use -Force to " +
                "replace it and mint a new certificate, or Get-TestServiceApp to see what is stored." +
                (Get-TestSecretStoreHint))
            return
        }

        # Before anything is changed: where the key cannot be encrypted it is not saved, and an
        # application whose key nobody holds is of no use.
        Assert-TestSecretProtection -UseSecretStore:$UseSecretStore

        # The record and the vault secret are named after the tenant alone, so a tenant has one
        # service app. One made under another display name or prefix has its only credential there,
        # and the steps below write over both. The client id decides, because an app can be renamed.
        # Every app of this name is one -Force replaces: a failed lookup once made a second one, and
        # the record may name either.
        $recordArgs = @{
            Path = Get-TestCredentialPath -TenantId $connection.TenantId
            ServiceUrl = $connection.TenantId
            ServiceField = 'tenantId'
            FindAccount = ${function:Get-EntraCredentialRecordAccount}
            FindAccountParameter = @{ Connection = $connection; SkipClientId = $existingIds }
            Advice = ('A tenant has one service app. Delete the other app in the tenant first, or connect ' +
                'with its prefix and run this again with its -DisplayName and -Force to replace it.')
            AllowUnreadable = $Force
        }
        Assert-TestCredentialRecordFree @recordArgs

        # The key of the app that the record names, read before the record is written over. The check
        # above let the record go because that app is gone or is replaced here, so its key is of no
        # use, and outside Windows it is a file that anyone who can read it can use. With -Force the
        # check also passes a record that does not name this tenant, without a look at its app. The key
        # of that one is not removed. The new key can still be written over it, and that is said.
        $secretName = "EntraEnvironment-$($connection.TenantId)"
        $oldThumbprint = ''
        $oldSecret = $null
        $isChecked = $false
        if (Test-Path -LiteralPath $recordArgs.Path) {
            try {
                $oldRecord = Get-Content -LiteralPath $recordArgs.Path -Raw -Encoding UTF8 -ErrorAction Stop |
                    ConvertFrom-Json -ErrorAction Stop
                $oldTenant = $oldRecord.PSObject.Properties['tenantId']
                $isChecked = $null -ne $oldTenant -and [string]::Equals([string]$oldTenant.Value,
                    [string]$connection.TenantId, [System.StringComparison]::OrdinalIgnoreCase)
                $oldProtection = Get-EntraKeyProtection -Record $oldRecord
                $oldField = $oldRecord.PSObject.Properties['certificateThumbprint']
                if ($isChecked -and $null -ne $oldField -and $oldProtection -eq 'CertificateStore') {
                    $oldThumbprint = [string]$oldField.Value
                }
                $oldVaultField = $oldRecord.PSObject.Properties['vaultName']
                $oldNameField = $oldRecord.PSObject.Properties['secretName']
                if ($oldProtection -eq 'SecretStore' -and
                    $null -ne $oldVaultField -and $oldVaultField.Value -and
                    $null -ne $oldNameField -and $oldNameField.Value) {
                    $oldSecret = @{ VaultName = [string]$oldVaultField.Value; Name = [string]$oldNameField.Value }
                }
            } catch {
                # Only with -Force, which writes over a record that cannot be read. It names no key.
                Write-Verbose "The previous record names no key: $(Get-TestErrorMessage -ErrorRecord $_)"
            }
        }
        # Outside the try above: a vault that cannot be looked up ends the command before it changes
        # anything. Taken for another vault, the removal below would delete the key just stored.
        $isOverwritten = $false
        if ($null -ne $oldSecret -and $UseSecretStore) {
            $sameArgs = @{
                VaultName = $VaultName
                SecretName = $secretName
                OtherVaultName = $oldSecret.VaultName
                OtherSecretName = $oldSecret.Name
            }
            $isOverwritten = Test-TestSameVaultSecret @sameArgs
        }
        if (-not $isOverwritten -and -not $isChecked) {
            $oldSecret = $null
        }

        # One question for the whole replacement, as New-OktaServiceApp asks. Asked apart, the deletion
        # could be declined and the creation accepted, which leaves two apps with one name, and the key
        # of the one that was kept would still be removed below. It names that key whenever there is one
        # to remove, also when its app is already gone: an app deleted in the portal can be restored for
        # 30 days, and then needs its key.
        $grant = "grant it $($wanted.Count) application permission(s) in tenant $($connection.TenantName)"
        $action = "Create an application and $grant"
        if ($existingApps.Count -gt 0) {
            $action = "Delete the existing app $($existingIds -join ', '), create an application and $grant"
        }
        if ($oldThumbprint) {
            $action += (", then remove the previous certificate $oldThumbprint and its private key " +
                'from this computer')
        }
        if ($null -ne $oldSecret) {
            $oldSecretText = ("the private key of the previous app, '$($oldSecret.Name)' in vault " +
                "'$($oldSecret.VaultName)'")
            if ($isOverwritten) {
                $action += ", and write the new private key over $oldSecretText"
            } else {
                $action += ", then remove $oldSecretText"
            }
        }
        if (-not $PSCmdlet.ShouldProcess($appName, $action)) {
            return
        }

        # --- The vault, before anything is created -----------------------------------------
        # Checked up front rather than at the point the key is stored. A vault that cannot be
        # opened is a very likely failure - SecretStore configuration is per user and shared with
        # whatever else uses it - and discovering that after the application exists leaves an
        # orphaned registration with a private key that was never saved anywhere.
        if ($UseSecretStore) {
            $vault = Initialize-TestSecretVault -VaultName $VaultName -VaultPassword $VaultPassword -Install
            if (-not $vault -or -not $vault.Available) {
                $errorArgs = @{
                    Message = "Vault '$VaultName' is not usable, so nothing was created."
                    ErrorId = 'EntraVaultNotUsable'
                    Category = [System.Management.Automation.ErrorCategory]::ResourceUnavailable
                    TargetObject = $VaultName
                }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
            }
            Write-Verbose "Vault '$VaultName' is ready"
        }

        # Only with -Force: without it the command has ended above when there is one.
        foreach ($existing in $existingApps) {
            # The service principal first, on its own. Deleting the application removes it
            # as well, so a principal that could not be deleted does not stop the
            # application's deletion.
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Path = '/servicePrincipals'
                    Connection = $connection
                    Paginate = $true
                    ConsistencyLevel = $true
                    Query = @{ '$filter' = "appId eq '$($existing.appId)'"; '$select' = 'id' }
                }
                foreach ($oldPrincipal in @(Invoke-EntraRequest @requestArgs)) {
                    $deleteArgs = @{
                        Method = 'DELETE'
                        Path = "/servicePrincipals/$($oldPrincipal.id)"
                        Connection = $connection
                        RetryOnNotFound = $true
                    }
                    $null = Invoke-EntraRequest @deleteArgs
                }
            } catch {
                Write-Warning ("Could not remove the previous service principal, which goes with its " +
                    "application: $($_.Exception.Message)")
            }

            # An application that is still there when the new one is made would leave two
            # with one name, and the next run could pick either.
            try {
                $deleteArgs = @{
                    Method = 'DELETE'
                    Path = "/applications/$($existing.id)"
                    Connection = $connection
                    RetryOnNotFound = $true
                }
                $null = Invoke-EntraRequest @deleteArgs
                Write-Verbose "Removed the previous '$appName' ($($existing.appId))"
            } catch {
                $errorArgs = @{
                    Message = ("Could not remove the previous '$appName', so no new one was made: " +
                        $_.Exception.Message)
                    ErrorId = 'EntraServiceAppNotRemoved'
                    Category = [System.Management.Automation.ErrorCategory]::NotSpecified
                    TargetObject = $appName
                    InnerException = $_.Exception
                }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
            }
        }

        # --- 1. The key pair, generated locally --------------------------------------------
        $rsa = [System.Security.Cryptography.RSA]::Create(2048)
        try {
            $request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
                "CN=$appName", $rsa,
                [System.Security.Cryptography.HashAlgorithmName]::SHA256,
                [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)

            # Backdated slightly so a workstation clock a little ahead of Entra's does not make a
            # certificate that is not yet valid at the moment it is first used.
            $certificate = $request.CreateSelfSigned(
                [DateTimeOffset]::UtcNow.AddMinutes(-5),
                [DateTimeOffset]::UtcNow.AddDays($CertificateValidityDays))
        } finally {
            $rsa.Dispose()
        }

        # --- 2. The application ------------------------------------------------------------
        $application = $null
        try {
            $application = Invoke-EntraRequest -Method POST -Path '/applications' -Connection $connection -Body @{
                displayName = $appName
                signInAudience = 'AzureADMyOrg'
                tags = @($marker.Tag, 'EntraEnvironmentServiceApp')
                notes = "Authenticates EntraEnvironment. $($marker.Description)"
            }
            Write-Verbose "Created application '$appName' ($($application.appId))"
        } catch {
            $errorArgs = @{
                Message = "Could not create the service app: $($_.Exception.Message)"
                ErrorId = 'EntraServiceAppNotCreated'
                Category = [System.Management.Automation.ErrorCategory]::NotSpecified
                TargetObject = $appName
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        # From here on a failure leaves the application in the tenant, and a plain re-run finds it
        # and stops, so every error below says so and names the way past it.
        $leftBehind = ("The application '{0}' ({1}) was left in the tenant; run again with -Force to replace it." -f
            $appName, $application.appId)

        try {
            # Only the public half. RawData is the DER-encoded certificate with no private key in
            # it, which is the entire security property this design rests on.
            Invoke-EntraRequest -Method PATCH -Path "/applications/$($application.id)" -Connection $connection -RetryOnNotFound -Body @{
                keyCredentials = @(@{
                        type = 'AsymmetricX509Cert'
                        usage = 'Verify'
                        key = [Convert]::ToBase64String($certificate.RawData)
                        displayName = "CN=$appName"
                    })
            } | Out-Null
            Write-Verbose 'Uploaded the certificate public key'
        } catch {
            $errorArgs = @{
                Message = "Could not attach the certificate: $($_.Exception.Message) $leftBehind"
                ErrorId = 'EntraServiceAppCertificateNotAttached'
                Category = [System.Management.Automation.ErrorCategory]::NotSpecified
                TargetObject = $appName
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        # --- 3. The service principal ------------------------------------------------------
        $principal = $null
        try {
            $requestArgs = @{
                Method = 'POST'
                Path = '/servicePrincipals'
                Connection = $connection
                RetryOnNotFound = $true
                RetryOnErrorMatch = $script:EntraServicePrincipalRaceMatch
                Body = @{
                    appId = $application.appId
                    tags = @($marker.Tag, 'EntraEnvironmentServiceApp')
                }
            }
            $principal = Invoke-EntraRequest @requestArgs
            Write-Verbose "Created the service principal ($($principal.id))"
        } catch {
            $errorArgs = @{
                Message = "Could not create the service principal: $($_.Exception.Message) $leftBehind"
                ErrorId = 'EntraServicePrincipalNotCreated'
                Category = [System.Management.Automation.ErrorCategory]::NotSpecified
                TargetObject = $appName
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        # --- 4. Admin consent --------------------------------------------------------------
        $graphAppId = '00000003-0000-0000-c000-000000000000'
        $graphPrincipal = $null
        try {
            $requestArgs = @{
                Method = 'GET'
                Connection = $connection
                Path = "/servicePrincipals?`$filter=appId eq '$graphAppId'"
            }
            $graphPrincipal = (Invoke-EntraRequest @requestArgs).value | Select-Object -First 1
        } catch {
            Write-Warning "Could not resolve the Microsoft Graph service principal: $($_.Exception.Message)"
        }

        $granted = [System.Collections.Generic.List[string]]::new()
        $refused = [System.Collections.Generic.List[string]]::new()

        if ($graphPrincipal) {
            foreach ($permission in $wanted) {
                try {
                    # Not $script:EntraServicePrincipalRaceMatch: this request assigns a role and
                    # creates no service principal, so the 403 about one being created is not an
                    # answer to it. The phrase is the 400's without the object it names.
                    $requestArgs = @{
                        Method = 'POST'
                        Connection = $connection
                        RetryOnNotFound = $true
                        RetryOnErrorMatch = 'does not reference a valid'
                        Path = "/servicePrincipals/$($principal.id)/appRoleAssignments"
                        Body = @{
                            principalId = $principal.id
                            resourceId = $graphPrincipal.id
                            appRoleId = $permission.AppRoleId
                        }
                    }
                    Invoke-EntraRequest @requestArgs | Out-Null
                    $granted.Add($permission.Permission)
                    Write-Verbose "Consented: $($permission.Permission)"
                } catch {
                    $refused.Add($permission.Permission)
                    Write-Warning "Could not grant '$($permission.Permission)': $($_.Exception.Message)"
                }
            }
        }

        if ($refused.Count -gt 0) {
            Write-Warning ("$($refused.Count) permission(s) were not granted: $($refused -join ', '). Granting an " +
                "application permission requires a Global Administrator; the seeding steps that need these will fail.")
        }

        # --- 5. Prove the handover before claiming success ---------------------------------
        # Nothing is reported as working until the new application has actually authenticated.
        Write-Verbose 'Waiting for the credential to become usable, then testing the handover'
        $handover = $false
        $handoverRoles = @()

        foreach ($delay in 10, 15, 20, 30, 30) {
            Start-Sleep -Seconds $delay
            try {
                $probe = @{
                    TenantId = $connection.TenantId
                    ClientId = $application.appId
                    Certificate = $certificate
                    AuthMode = 'Certificate'
                    GraphBaseUri = $connection.GraphBaseUri
                    AccessToken = $null
                    TokenExpiresOn = $null
                    TokenRoles = @()
                }
                $null = Get-EntraAccessToken -Connection $probe
                $handoverRoles = @($probe.TokenRoles)
                $handover = $true
                break
            } catch {
                Write-Verbose "Handover not ready yet: $($_.Exception.Message)"
            }
        }

        # --- Store the certificate and the record -------------------------------------------
        $storedThumbprint = $certificate.Thumbprint
        $keyProtection = 'CertificateStore'

        if ($UseSecretStore) {
            # The portable path, and the only one off Windows: the check above refuses the
            # certificate store there, which on Linux is a folder of files that hold their keys
            # unencrypted. The PFX goes into the vault and the certificate store is left alone
            # entirely.
            $keyProtection = 'SecretStore'
            $transitPassword = New-TestPassword -Length 48
            $pfx = $certificate.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $transitPassword)

            try {
                # The vault was already proven usable before anything was created, so this only
                # writes.
                #
                # Two secrets, because the PFX is useless without the password that unwraps it and
                # storing them together would make the vault entry self-decrypting.
                $secretArgs = @{
                    VaultName = $VaultName
                    SecretName = $secretName
                    Secret = ConvertTo-TestSecureString -PlainText ([Convert]::ToBase64String($pfx))
                    Confirm = $false
                }
                $null = Set-TestVaultSecret @secretArgs
                $secretArgs = @{
                    VaultName = $VaultName
                    SecretName = "$secretName-password"
                    Secret = ConvertTo-TestSecureString -PlainText $transitPassword
                    Confirm = $false
                }
                $null = Set-TestVaultSecret @secretArgs

                Write-Verbose "Private key stored in SecretStore vault '$VaultName' as '$secretName'"
            } catch {
                $errorArgs = @{
                    Message = ('The private key could not be stored in the vault: {0} {1}' -f
                        $_.Exception.Message, $leftBehind)
                    ErrorId = 'EntraServiceAppKeyNotStored'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $VaultName
                    InnerException = $_.Exception
                }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
            } finally {
                [Array]::Clear($pfx, 0, $pfx.Length)
            }
        } else {
            # Past this point the private key exists only in $certificate, which is disposed when
            # the command ends, so a certificate the store did not take leaves an application whose
            # key nobody holds. That ends the command, as a key the vault refused does.
            $storeFailure = $null
            $storeError = $null
            try {
                if (-not (Save-TestCertificate -Certificate $certificate)) {
                    $storeFailure = 'The certificate was stored without a usable private key.'
                }
            } catch {
                $storeFailure = "Could not add the certificate to the store: $(Get-TestErrorMessage -ErrorRecord $_)"
                $storeError = $_
            }
            if ($null -ne $storeFailure) {
                $errorArgs = @{
                    Message = "$storeFailure $leftBehind"
                    ErrorId = 'EntraServiceAppKeyNotStored'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $certificate.Thumbprint
                }
                if ($null -ne $storeError) { $errorArgs['InnerException'] = $storeError.Exception }
                $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
            }
        }

        $recordPath = Get-TestCredentialPath -TenantId $connection.TenantId
        try {
            [ordered]@{
                schemaVersion = 1
                tenantId = $connection.TenantId
                tenantName = $connection.TenantName
                applicationObjectId = $application.id
                clientId = $application.appId
                servicePrincipalId = $principal.id
                displayName = $appName
                certificateThumbprint = $storedThumbprint
                certificateExpires = $certificate.NotAfter.ToString('o')
                # Where the private key actually is. Connect-EntraEnvironment reads this to
                # decide whether to look in the certificate store or open the vault, so a record
                # that guessed would send it to the wrong place.
                keyProtection = $keyProtection
                vaultName = $(if ($UseSecretStore) { $VaultName } else { $null })
                secretName = $(if ($UseSecretStore) { $secretName } else { $null })
                grantedPermissions = @($granted)
                createdOn = (Get-Date).ToString('o')
            } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $recordPath -Encoding UTF8 -ErrorAction Stop
            Write-Verbose "Wrote the credential record to $recordPath"
        } catch {
            # The record is what Connect-TestEnvironment -UseSecretStore reads. One left from an
            # earlier bootstrap would pair the new key with the old application, so a record that
            # cannot be written ends the command, as it does in the Okta and FreeIPA bootstraps.
            $errorArgs = @{
                Message = "Could not write the credential record to ${recordPath}: $($_.Exception.Message) $leftBehind"
                ErrorId = 'EntraServiceAppRecordNotWritten'
                Category = [System.Management.Automation.ErrorCategory]::WriteError
                TargetObject = $recordPath
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        # Last, when the new key and its record are saved. A key that stays behind is reported and
        # fails nothing: the new app works.
        if ($oldThumbprint) {
            try {
                if (Remove-TestCertificate -Thumbprint $oldThumbprint -Confirm:$false) {
                    Write-Verbose "Removed the previous certificate $oldThumbprint and its key"
                } else {
                    Write-Verbose "The previous certificate $oldThumbprint was not in the store"
                }
            } catch {
                Write-Warning ("Could not remove the previous certificate '$oldThumbprint', whose private key " +
                    "may still be in the personal certificate store of this user: " +
                    (Get-TestErrorMessage -ErrorRecord $_))
            }
        }
        if ($null -ne $oldSecret -and -not $isOverwritten) {
            # The key and the password that unwraps it are two secrets.
            $oldNames = $oldSecret.Name, "$($oldSecret.Name)-password"
            try {
                foreach ($oldName in $oldNames) {
                    $removeArgs = @{
                        VaultName = $oldSecret.VaultName
                        SecretName = $oldName
                        VaultPassword = $VaultPassword
                        Confirm = $false
                    }
                    if (Remove-TestVaultSecret @removeArgs) {
                        Write-Verbose "Removed '$oldName' of the previous app from vault '$($oldSecret.VaultName)'"
                    }
                }
            } catch {
                Write-Warning ("Could not remove the private key of the previous app from vault " +
                    "'$($oldSecret.VaultName)', and no record names it any more. Remove " +
                    "'$($oldNames -join "' and '")' with Remove-Secret: $(Get-TestErrorMessage -ErrorRecord $_)")
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    } finally {
        if ($null -ne $certificate) {
            $certificate.Dispose()
        }
    }

    if (-not $handover) {
        Write-Warning ("The application was created and consented but has not yet authenticated. Entra sometimes " +
            "takes a few minutes to publish a new credential. Try connecting with the thumbprint below shortly.")
    }

    Write-TestInformation ''
    Write-TestInformation '  Bootstrap complete. From now on, connect app-only:' -ForegroundColor Green
    Write-TestInformation ''
    if ($keyProtection -eq 'SecretStore') {
        Write-TestInformation "    Connect-TestEnvironment -Provider Entra -TenantId $($connection.TenantId) -UseSecretStore" -ForegroundColor Cyan
        Write-TestInformation ''
        Write-TestInformation "    (private key in vault '$VaultName'; the client id and thumbprint come from the record)" -ForegroundColor DarkGray
    } else {
        Write-TestInformation "    Connect-TestEnvironment -Provider Entra -TenantId $($connection.TenantId) ``" -ForegroundColor Cyan
        Write-TestInformation "        -ClientId $($application.appId) ``" -ForegroundColor Cyan
        Write-TestInformation "        -CertificateThumbprint $storedThumbprint" -ForegroundColor Cyan
    }
    Write-TestInformation ''

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'EntraServiceApp'
            TenantId = $connection.TenantId
            TenantName = $connection.TenantName
            DisplayName = $appName
            ClientId = $application.appId
            ApplicationObjectId = $application.id
            ServicePrincipalId = $principal.id
            CertificateThumbprint = $storedThumbprint
            KeyProtection = $keyProtection
            VaultName = $(if ($UseSecretStore) { $VaultName } else { $null })
            GrantedPermissions = @($granted)
            RefusedPermissions = @($refused)
            HandoverVerified = $handover
            HandoverRoles = $handoverRoles
            RecordPath = $recordPath
        }
    }
}
