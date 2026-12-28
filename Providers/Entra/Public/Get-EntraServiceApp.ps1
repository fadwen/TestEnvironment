function Get-EntraServiceApp {
    <#
    .SYNOPSIS
        Reports the bootstrapped service app, and whether its credential still works

    .DESCRIPTION
        Answers the question you actually have after a bootstrap: what am I meant to connect
        as, and does it still work.

        Both halves are checked independently, because they fail apart. The record on disk says
        which application and which certificate; the tenant says whether the application still
        exists and what it is consented for; the certificate store says whether the private key
        is still here. Any one of the three can be missing while the others look fine - a certificate
        deleted from the store leaves a perfectly valid application nobody can authenticate as, and an
        application deleted in the portal leaves a record and a certificate that point at nothing.

        A property is $null, and a warning says why, when the answer is not known. ApplicationExists
        and GrantedNow are when the session is connected to another tenant or Graph refused the read,
        CertificatePresent when the vault of the key could not be read, and CredentialWorks when the
        token endpoint did not decide or there was no key to ask it with. $false is an answer: the
        application is gone, no usable key is in the certificate store, or the credential was refused.

        The certificate is never exported and its private key is never returned. There is
        nothing here that would be dangerous in a transcript.

    .PARAMETER TenantId
        Which tenant's record to read. Defaults to the connected tenant.

    .PARAMETER TestCredential
        Attempts a token request with the stored certificate and reports whether it worked.
        CredentialWorks is $null without it

    .PARAMETER VaultPassword
        The password of the vault that holds the key, when the record keeps it in a SecretStore
        vault whose password is not a default. Without it the key on such a vault cannot be read, so
        neither the certificate nor a -TestCredential check has an answer.

    .INPUTS
        None.

    .OUTPUTS
        EntraServiceAppStatus

    .EXAMPLE
        Get-EntraServiceApp -TestCredential

        DESCRIPTION: Reports what is stored and proves the credential still authenticates
        OUTPUT: The client id, thumbprint, granted permissions and a CredentialWorks flag
        USE CASE: Working out why a connection stopped working

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('EntraServiceAppStatus')]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$TenantId,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword,

        [Parameter()]
        [switch]$TestCredential
    )

    $tenantIdInUse = $TenantId
    if (-not $tenantIdInUse) {
        $connection = Get-EntraConnection
        $tenantIdInUse = $connection.TenantId
    }

    $recordPath = Get-TestCredentialPath -TenantId $tenantIdInUse
    if (-not (Test-Path -LiteralPath $recordPath)) {
        Write-Warning ("No credential record for tenant $tenantIdInUse at $recordPath. Run New-TestServiceApp " +
            "after connecting with -Interactive." + (Get-TestSecretStoreHint))
        return
    }

    $record = $null
    try {
        $record = Get-Content -LiteralPath $recordPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Error "The credential record at $recordPath could not be read: $($_.Exception.Message)" -ErrorAction Stop
        return
    }

    $protection = Get-EntraKeyProtection -Record $record

    # The private key, checked separately from the record that names it, and looked for where
    # the record says it is rather than always in the store.
    $certificate = $null
    $certificatePresent = $false
    try {
        if ($protection -eq 'SecretStore') {
            # -VaultPassword is threaded through rather than left to the default, because the
            # store can have a password that is not the module's own.
            $storedArgs = @{ TenantId = $tenantIdInUse; VaultPassword = $VaultPassword; ErrorAction = 'Stop' }
            $stored = Get-EntraStoredCredential @storedArgs
            $certificate = $stored.Certificate
        } else {
            $certificate = Get-TestCertificate -Thumbprint $record.certificateThumbprint -ErrorAction Stop
        }
        $certificatePresent = [bool]$certificate
    } catch {
        if ($protection -eq 'SecretStore') {
            # The store can be locked or its vault not registered, which does not say that the key is gone.
            $certificatePresent = $null
            Write-Warning ('Could not read the private key from its vault, so whether it is there is not ' +
                "known: $($_.Exception.Message)")
        } else {
            Write-Verbose "The private key is not usable: $($_.Exception.Message)"
        }
    }

    # The application, checked separately again. Only attempted when connected to the tenant of the
    # record, since reading it needs a token of its own, and another tenant would answer that it does
    # not exist. Both stay $null while the answer is not known: "gone" is what sends a reader off to
    # bootstrap a second application.
    $applicationExists = $null
    $grantedNow = $null
    $isRecordTenant = $script:EntraConnection -and [string]::Equals([string]$script:EntraConnection.TenantId,
        [string]$record.tenantId, [System.StringComparison]::OrdinalIgnoreCase)
    if ($isRecordTenant) {
        try {
            $findArgs = @{ Record = $record; Connection = $script:EntraConnection; ErrorAction = 'Stop' }
            $applicationExists = $null -ne (Get-EntraCredentialRecordAccount @findArgs)
            if (-not $applicationExists) { $grantedNow = @() }
        } catch {
            Write-Warning ('Could not read the application, so whether it exists is not known: ' +
                "$($_.Exception.Message)")
        }
    } elseif ($script:EntraConnection) {
        Write-Warning ("The record belongs to tenant $($record.tenantId) and this session is connected to " +
            "tenant $($script:EntraConnection.TenantId), so whether the application exists and what it is " +
            'consented for is not known.')
    }
    if ($applicationExists) {
        try {
            $requestArgs = @{
                Method = 'GET'
                Paginate = $true
                Path = "/servicePrincipals/$($record.servicePrincipalId)/appRoleAssignments"
                ErrorAction = 'Stop'
            }
            $assignments = @(Invoke-EntraRequest @requestArgs)
            $catalogue = @{}
            foreach ($permission in (Get-EntraSeedData -Name 'EntraServiceAppPermissions')) {
                $catalogue[$permission.AppRoleId] = $permission.Permission
            }
            $grantedNow = @($assignments | ForEach-Object {
                    if ($catalogue.ContainsKey($_.appRoleId)) { $catalogue[$_.appRoleId] } else { $_.appRoleId }
                } | Sort-Object)
        } catch {
            if (Test-EntraNotFoundError -ErrorRecord $_) {
                # The application has lost its service principal, and every consent with it.
                $grantedNow = @()
            } else {
                Write-Warning ('Could not read what the application is consented for, so it is not known: ' +
                    "$($_.Exception.Message)")
            }
        }
    }

    $credentialWorks = $null
    if ($TestCredential) {
        if (-not $certificate) {
            # Without a key nothing can sign in. A key that could not be read says nothing.
            $credentialWorks = $certificatePresent
        } else {
            try {
                $probe = @{
                    TenantId = $tenantIdInUse
                    ClientId = $record.clientId
                    Certificate = $certificate
                    AuthMode = 'Certificate'
                    GraphBaseUri = if ($script:EntraConnection) { $script:EntraConnection.GraphBaseUri } else { 'https://graph.microsoft.com' }
                    AccessToken = $null
                    TokenExpiresOn = $null
                    TokenRoles = @()
                }
                $null = Get-EntraAccessToken -Connection $probe
                $credentialWorks = $true
            } catch {
                # Only the token endpoint can refuse the credential, and it does with a 4xx. A throttle, a
                # server error and a connection that dropped say nothing about it.
                $status = 0
                $cause = $_.Exception.InnerException
                if ($cause -and $cause.PSObject.Properties['Response'] -and $cause.Response) {
                    $status = [int]$cause.Response.StatusCode
                }
                if ($status -ge 400 -and $status -lt 500 -and $status -notin 408, 429) {
                    $credentialWorks = $false
                    Write-Verbose "The credential was refused: $($_.Exception.Message)"
                } else {
                    Write-Warning ('Could not test the credential, so whether it works is not known: ' +
                        "$($_.Exception.Message)")
                }
            }
        }
    }

    return [PSCustomObject]@{
        PSTypeName = 'EntraServiceAppStatus'
        TenantId = $record.tenantId
        TenantName = $record.tenantName
        DisplayName = $record.displayName
        ClientId = $record.clientId
        CertificateThumbprint = $record.certificateThumbprint
        CertificateExpires = $record.certificateExpires
        KeyProtection = $protection
        VaultName = $(if ($record.PSObject.Properties['vaultName']) { $record.vaultName } else { $null })
        CertificatePresent = $certificatePresent
        ApplicationExists = $applicationExists
        GrantedAtBootstrap = @($record.grantedPermissions)
        GrantedNow = $grantedNow
        CredentialWorks = $credentialWorks
        RecordPath = $recordPath
        CreatedOn = $record.createdOn
    }
}
