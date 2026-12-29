#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The bootstrap creates a privileged application, so these tests are mostly about what it
    does not do and what it refuses to claim.

    The two that matter most:

    - The private key is never sent. Only the DER-encoded public certificate goes to Entra, and
      the assertion below decodes what was actually uploaded to prove there is no key in it.
    - Success is not reported until the new application has authenticated. An application that
      exists, is consented, and cannot get a token is the worst outcome of the three, because
      the failure surfaces later and somewhere else.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Calls', 'Consented', 'VaultWrites', 'RecordPathInModule', 'OwnPassword', 'SecretTable'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraServiceApp' -Tag 'Unit', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
                AuthMode = 'DeviceCode'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            $script:Calls = [System.Collections.Generic.List[object]]::new()
            $script:Consented = [System.Collections.Generic.List[string]]::new()

            Mock Start-Sleep { }
            Mock Get-TestCredentialPath { Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'entralab-test.serviceapp.json' }
            Mock Set-Content { }
            Mock Get-EntraAccessToken { $null }

            # The suite must not touch the machine's certificate store. This mock is why
            # Save-TestCertificate exists as a function at all: the inline X509Store
            # calls it replaced could not be intercepted, and running these tests installed a
            # certificate into the developer's personal store every single time.
            Mock Save-TestCertificate { $true }
            Mock Remove-TestCertificate { $true }
            # Nor the vaults of the person who runs it.
            Mock Remove-TestVaultSecret { $true }

            Mock Invoke-EntraRequest {
                $script:Calls.Add([PSCustomObject]@{
                        Method = $Method
                        Path = $Path
                        Body = $Body
                        RetryOnErrorMatch = $RetryOnErrorMatch
                        RetryOnNotFound = [bool]$RetryOnNotFound
                    })

                if ($Method -eq 'GET' -and $Path -eq '/applications') { return @() }
                if ($Path -like "*servicePrincipals?`$filter=appId eq '00000003*") {
                    return [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'graph-sp-id' }) }
                }
                if ($Method -eq 'GET' -and $Path -eq '/servicePrincipals') { return @() }
                if ($Method -eq 'POST' -and $Path -eq '/applications') {
                    return [PSCustomObject]@{ id = 'app-object-id'; appId = 'app-client-id' }
                }
                if ($Method -eq 'POST' -and $Path -eq '/servicePrincipals') {
                    return [PSCustomObject]@{ id = 'new-sp-id' }
                }
                if ($Path -like '*/appRoleAssignments') {
                    $script:Consented.Add($Body.appRoleId)
                    return [PSCustomObject]@{ id = 'assignment' }
                }
                return $null
            }
        }
    }

    Context 'Parameter Validation' {

        Context 'Consent' {

            It 'refuses a permission it does not have a role id for' {
                InModuleScope TestEnvironment {
                    # Guesswork here would mean sending a GUID Entra rejects, or worse, one that
                    # grants something else.
                    { New-EntraServiceApp -Confirm:$false -Scope 'Directory.ReadWrite.All' -ErrorAction Stop } |
                        Should-Throw -ExceptionMessage '*Unknown permission*'
                }
            }
        }
    }

    Context 'Core Functionality' {

        Context 'The private key never leaves the machine' {

            It 'uploads a certificate that contains no private key' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    $patch = $script:Calls | Where-Object { $_.Method -eq 'PATCH' -and $_.Path -like '/applications/*' } | Select-Object -First 1
                    $patch | Should-NotBeNull

                    $uploaded = @($patch.Body.keyCredentials)[0]
                    $uploaded.type | Should-Be 'AsymmetricX509Cert'
                    $uploaded.usage | Should-Be 'Verify'

                    # Decoded back into a certificate, this must be the public half only. If a PFX
                    # or a key had been sent, HasPrivateKey would be true.
                    $bytes = [Convert]::FromBase64String($uploaded.key)
                    $sent = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
                    try {
                        $sent.HasPrivateKey | Should-BeFalse
                        $sent.Subject | Should-MatchString 'ENTRALAB-ServiceApp'
                    } finally { $sent.Dispose() }
                }
            }

            It 'never sends anything resembling a private key blob' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    # Only a call with a body can carry a key, and there has to be one to look at.
                    $withBody = @($script:Calls | Where-Object { $null -ne $_.Body })
                    $withBody.Count | Should-BeGreaterThan 0
                    foreach ($call in $withBody) {
                        $json = $call.Body | ConvertTo-Json -Depth 10 -Compress
                        $json | Should-NotMatchString 'PRIVATE KEY'
                        $json | Should-NotMatchString 'passwordCredentials'
                    }
                }
            }
        }

        Context 'The private key in a vault' {

            # The one caller that hands Set-TestVaultSecret its secrets directly. A wrong value in
            # either is an application whose private key cannot be recovered.
            It 'stores the PFX and the password that unwraps it as two different SecureStrings under -UseSecretStore' {
                InModuleScope TestEnvironment {
                    Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
                    $script:VaultWrites = [System.Collections.Generic.List[object]]::new()
                    Mock Set-TestVaultSecret {
                        $script:VaultWrites.Add([PSCustomObject]@{ VaultName = $VaultName; SecretName = $SecretName; Secret = $Secret })
                        $true
                    }

                    $null = New-EntraServiceApp -UseSecretStore -VaultName 'Lab' -Confirm:$false 6>$null

                    Should-Invoke Set-TestVaultSecret -Times 2 -Exactly
                    Should-NotInvoke Save-TestCertificate
                    $script:VaultWrites | Should-BeCollection -Count 2
                    $script:VaultWrites | Should-All { $_.VaultName -eq 'Lab' -and $_.Secret -is [System.Security.SecureString] }

                    $tenant = '00000000-0000-0000-0000-000000000001'
                    $script:VaultWrites[0].SecretName | Should-Be "EntraEnvironment-$tenant"
                    $script:VaultWrites[1].SecretName | Should-Be "EntraEnvironment-$tenant-password"

                    $pfxText = ConvertFrom-TestSecureString -SecureString $script:VaultWrites[0].Secret
                    $transitPassword = ConvertFrom-TestSecureString -SecureString $script:VaultWrites[1].Secret
                    $transitPassword.Length | Should-Be 48
                    [string]::Equals($pfxText, $transitPassword, [System.StringComparison]::Ordinal) | Should-BeFalse

                    # The stored pair has to open: the first decodes from base64 to a PFX that the
                    # second unwraps, and what comes out holds the private key.
                    $pfxBytes = [Convert]::FromBase64String($pfxText)
                    $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
                    $opened = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($pfxBytes, $transitPassword, $flags)
                    try {
                        $opened.HasPrivateKey | Should-BeTrue
                    } finally {
                        $opened.Dispose()
                    }
                }
            }
        }

        Context 'Replication' {

            It 'retries the service principal on every wording Graph gives the replication race' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    $created = @($script:Calls | Where-Object {
                            $_.Method -eq 'POST' -and $_.Path -eq '/servicePrincipals'
                        })
                    $created | Should-BeCollection -Count 1
                    $created[0].RetryOnNotFound | Should-BeTrue
                    $pattern = $created[0].RetryOnErrorMatch

                    # The 400, and the 403 in Graph's own words: it says "must in", not "must be in".
                    $badRequest = 'Request_BadRequest: The appId does not reference a valid application object.'
                    $forbidden = 'backing application of the service principal being created must in the local tenant'
                    $badRequest | Should-MatchString $pattern
                    $forbidden | Should-MatchString $pattern
                    $notOwner = ('Authorization_RequestDenied: Insufficient privileges to complete ' +
                        'the operation. Request principal is not the owner.')
                    $notOwner | Should-MatchString $pattern

                    # A refusal that is not the race is not retried: the bootstrap has no other
                    # app to fall back on, so a real denial has to be reported at once.
                    $denied = 'Authorization_RequestDenied: Insufficient privileges to complete the operation.'
                    $denied | Should-NotMatchString $pattern
                }
            }

            It 'retries the certificate on the 404 and on an owner that Graph does not know yet, and not on a denial' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    $upload = @($script:Calls | Where-Object {
                            $_.Method -eq 'PATCH' -and $_.Path -like '/applications/*' })
                    $upload | Should-BeCollection -Count 1
                    $upload[0].RetryOnNotFound | Should-BeTrue
                    $denied = 'Authorization_RequestDenied: Insufficient privileges to complete the operation.'
                    "$denied Request principal is not the owner." |
                        Should-MatchString $upload[0].RetryOnErrorMatch
                    $denied | Should-NotMatchString $upload[0].RetryOnErrorMatch
                }
            }

            It 'retries a grant on the 400 about an object that is not there yet, and not on a denial' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false -Scope User.ReadWrite.All 6>$null | Out-Null

                    $grants = @($script:Calls | Where-Object { $_.Path -like '*/appRoleAssignments' })
                    $grants | Should-BeCollection -Count 1
                    $grants[0].RetryOnNotFound | Should-BeTrue
                    $pattern = $grants[0].RetryOnErrorMatch

                    'Request_BadRequest: The principalId does not reference a valid object.' |
                        Should-MatchString $pattern
                    'Authorization_RequestDenied: Insufficient privileges to complete the operation.' |
                        Should-NotMatchString $pattern
                }
            }
        }

        Context 'Consent' {

            It 'grants consent as appRoleAssignments on the Graph service principal' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    $assignments = @($script:Calls | Where-Object { $_.Path -like '*/appRoleAssignments' })
                    $assignments.Count | Should-BeGreaterThan 0
                    # resourceId is Graph, principalId is the new app: consent is the app being
                    # assigned a role ON Graph, not the other way round.
                    $assignments[0].Body.resourceId | Should-Be 'graph-sp-id'
                    $assignments[0].Body.principalId | Should-Be 'new-sp-id'
                }
            }

            It 'grants only the permissions asked for' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false -Scope User.ReadWrite.All, Group.ReadWrite.All 6>$null | Out-Null

                    $script:Consented.Count | Should-Be 2
                    @($script:Consented) | Should-ContainCollection @('741f803b-c850-494e-b5df-cde7c675a1ca') -IgnoreOrder
                }
            }

            It 'grants the full catalogue by default' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    $catalogue = @(Get-EntraSeedData -Name 'EntraServiceAppPermissions')
                    $script:Consented.Count | Should-Be $catalogue.Count
                }
            }
        }

        Context 'The question before a replacement' {

            BeforeAll {
                . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/AnsweringHost.ps1')
            }

            It 'is asked once, names all that is deleted, and <Case>' -ForEach @(
                @{ Case = 'a No changes nothing'; InTenant = $true; HasKey = $true; Answer = 'No'
                    Expected = '*Delete the existing app client-1, create *remove*AB12AB12*private key*'
                    Sent = @()
                }
                @{ Case = 'a Yes covers the deletion, the new app and the old key'; InTenant = $true
                    HasKey = $true; Answer = 'Yes'
                    Expected = '*Delete the existing app client-1, create *remove*AB12AB12*private key*'
                    Sent = 'DELETE /applications/object-1', 'POST /applications', 'REMOVE'
                }
                @{ Case = 'a Yes removes the key of an app that is already gone, without -Force'; InTenant = $false
                    HasKey = $true; Answer = 'Yes'
                    Expected = '*"Create an application and *remove*AB12AB12*private key*'
                    Sent = 'POST /applications', 'REMOVE'
                }
                @{ Case = 'a No keeps the key of an app that is already gone'; InTenant = $false; HasKey = $true
                    Answer = 'No'; Expected = '*"Create an application and *remove*AB12AB12*private key*'
                    Sent = @()
                }
                @{ Case = 'no certificate is named when none is removed'; InTenant = $true; HasKey = $false
                    Answer = 'Yes'; Expected = '*Delete the existing app client-1, create an application*Contoso"*'
                    Sent = 'DELETE /applications/object-1', 'POST /applications'
                }
                @{ Case = 'a Yes covers the vault key of an app that is gone, which is written over'
                    InTenant = $false; HasKey = $false; Vault = 'ENTRAENVIRONMENT'; UseSecretStore = $true
                    Answer = 'Yes'
                    Expected = ('*"Create an application and *write the new private key over the private key of ' +
                        "the previous app, 'EntraEnvironment-tenant-1' in vault 'ENTRAENVIRONMENT'*")
                    Sent = 'POST /applications', 'STORE EntraEnvironment-tenant-1',
                    'STORE EntraEnvironment-tenant-1-password'
                }
                @{ Case = 'a No keeps the vault key of an app that is gone'
                    InTenant = $false; HasKey = $false; Vault = 'EntraEnvironment'; UseSecretStore = $true
                    Answer = 'No'; Expected = '*write the new private key over*'; Sent = @()
                }
                # Two vaults of SecretStore are two names for one store, so there is nothing to remove.
                @{ Case = 'a Yes covers the key under another vault name, which is written over'
                    InTenant = $false; HasKey = $false; Vault = 'OldVault'; UseSecretStore = $true
                    Answer = 'Yes'
                    Expected = ('*"Create an application and *write the new private key over the private key of ' +
                        "the previous app, 'EntraEnvironment-tenant-1' in vault 'OldVault'*")
                    Sent = 'POST /applications', 'STORE EntraEnvironment-tenant-1',
                    'STORE EntraEnvironment-tenant-1-password'
                }
                @{ Case = 'a Yes covers the removal of a key in a vault of another extension'
                    InTenant = $false; HasKey = $false; Vault = 'CloudVault'; UseSecretStore = $true
                    Answer = 'Yes'
                    Expected = ("*then remove the private key of the previous app, 'EntraEnvironment-tenant-1' " +
                        "in vault 'CloudVault'*")
                    Sent = 'POST /applications', 'STORE EntraEnvironment-tenant-1',
                    'STORE EntraEnvironment-tenant-1-password', 'DROP EntraEnvironment-tenant-1',
                    'DROP EntraEnvironment-tenant-1-password'
                }
                @{ Case = 'a Yes covers the key of a record without a tenant, which is written over'
                    InTenant = $true; HasKey = $false; Vault = 'EntraEnvironment'; UseSecretStore = $true
                    TenantInRecord = ''; Answer = 'Yes'
                    Expected = "*write the new private key over *'EntraEnvironment-tenant-1' in vault*"
                    Sent = 'DELETE /applications/object-1', 'POST /applications',
                    'STORE EntraEnvironment-tenant-1', 'STORE EntraEnvironment-tenant-1-password'
                }
            ) {
                # A mock cannot answer a prompt, so the command runs in a runspace whose host does, with
                # stand-ins for Graph and the certificate store.
                $recordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                $record = @{
                    tenantId = 'tenant-1'; clientId = 'client-1'; certificateThumbprint = 'AB12' * 10
                    keyProtection = $(if ($HasKey) { 'CertificateStore' } else { 'SecretStore' })
                }
                if ($Vault) {
                    $record['vaultName'] = $Vault
                    $record['secretName'] = 'EntraEnvironment-tenant-1'
                }
                if ($null -ne $TenantInRecord) { $record['tenantId'] = $TenantInRecord }
                [System.IO.File]::WriteAllText($recordPath, ($record | ConvertTo-Json))
                $manifest = (Get-Module -Name TestEnvironment).Path -replace '\.psm1$', '.psd1'

                # A later question, which there must not be, is answered Yes.
                $answers = @{
                    Answer = $Answer, 'Yes', 'Yes'
                    Argument = $manifest, $recordPath, $InTenant, [bool]$UseSecretStore
                }
                $run = Invoke-WithAnswer @answers -ScriptBlock {
                    param($Manifest, $RecordPath, $InTenant, $UseSecretStore)
                    Import-Module -Name $Manifest
                    & (Get-Module -Name TestEnvironment) {
                        param($RecordPath, $InTenant, $UseSecretStore)
                        $script:AppInTenant = $InTenant
                        $script:Sent = [System.Collections.Generic.List[string]]::new()
                        $script:RecordPathInModule = $RecordPath
                        $script:EntraConnection = @{
                            TenantId = 'tenant-1'; TenantName = 'Contoso'; AuthMode = 'DeviceCode'
                            GraphBaseUri = 'https://graph.example.com'; Prefix = 'ZZ-TEST-'
                        }
                        # A mock does not reach this runspace, and the guard refuses off Windows before
                        # there is a question.
                        function script:Assert-TestSecretProtection { }
                        function script:Get-TestCredentialPath { $script:RecordPathInModule }
                        function script:Get-EntraAccessToken { }
                        function script:Start-Sleep { }
                        function script:Save-TestCertificate { $true }
                        function script:Remove-TestCertificate { $script:Sent.Add('REMOVE'); $true }
                        function script:Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
                        function script:Get-TestSecretVault {
                            param($VaultName)
                            $extension = 'Microsoft.PowerShell.SecretStore'
                            if ($VaultName -eq 'CloudVault') { $extension = 'Example.CloudVault' }
                            [PSCustomObject]@{ Name = $VaultName; ModuleName = $extension }
                        }
                        function script:Set-TestVaultSecret {
                            # The other arguments of a call are not read, and land in the rest. Secret is
                            # named, or it would be taken for the start of SecretName.
                            param($SecretName, $Secret)
                            $null = $Secret
                            $script:Sent.Add("STORE $SecretName")
                        }
                        function script:Remove-TestVaultSecret {
                            param($SecretName)
                            $script:Sent.Add("DROP $SecretName")
                            $true
                        }
                        function script:Invoke-EntraRequest {
                            param($Method, $Path)
                            $script:Sent.Add("$Method $Path")
                            switch ("$Method $Path") {
                                'GET /applications' {
                                    if ($script:AppInTenant) {
                                        [PSCustomObject]@{
                                            id = 'object-1'; appId = 'client-1'; displayName = 'ZZ-TEST-ServiceApp'
                                        }
                                    }
                                }
                                'POST /applications' { [PSCustomObject]@{ id = 'object-2'; appId = 'client-2' } }
                                'POST /servicePrincipals' { [PSCustomObject]@{ id = 'principal-2' } }
                            }
                        }
                        $quiet = @{ InformationAction = 'Ignore'; WarningAction = 'SilentlyContinue' }
                        New-EntraServiceApp -Force:$InTenant -UseSecretStore:$UseSecretStore @quiet
                        $script:Sent
                    } $RecordPath $InTenant $UseSecretStore
                }

                $run.Question | Should-BeCollection -Count 1
                $run.Question[0] | Should-BeLikeString $Expected
                $changes = @($run.Output |
                        Where-Object { $_ -match '^(DELETE|POST) /applications|^(REMOVE|STORE|DROP)\b' })
                ($changes -join '; ') | Should-Be ($Sent -join '; ')
            }
        }

        Context 'Restraint' {

            It 'creates nothing under -WhatIf' {
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -WhatIf 6>$null | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'POST' }).Count | Should-Be 0
                }
            }

            It 'refuses to replace an existing app without -Force' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Method -eq 'GET' -and $Path -eq '/applications') {
                            return @([PSCustomObject]@{ id = 'existing'; appId = 'existing-client'; displayName = 'ENTRALAB-ServiceApp' })
                        }
                        return $null
                    }

                    New-EntraServiceApp -Confirm:$false -WarningAction SilentlyContinue 6>$null | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'POST' }).Count | Should-Be 0
                }
            }

            It 'tags the app so teardown will not sweep it up' {
                InModuleScope TestEnvironment {
                    # The single most important property of the bootstrapped app: without this tag
                    # Remove-EntraEnvironment would delete the credential it is using.
                    New-EntraServiceApp -Confirm:$false 6>$null | Out-Null

                    $create = $script:Calls | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq '/applications' } | Select-Object -First 1
                    @($create.Body.tags) | Should-ContainCollection @('EntraEnvironmentServiceApp')
                }
            }
        }

        Context 'The certificate of the app that is replaced' {

            BeforeEach {
                # Set-Content is mocked, so the record on disk stays the old one and the calls tell the order.
                $script:Tenant = '"tenantId":"00000000-0000-0000-0000-000000000001"'
                $script:OldKey = '"certificateThumbprint":"{0}"' -f ('AB12' * 10)
                $script:OldRecord = "{$script:Tenant,`"clientId`":`"old`",$script:OldKey}"
                $script:RecordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:RecordPath } {
                    param($RecordPath)
                    $script:RecordPathInModule = $RecordPath
                    Mock Get-TestCredentialPath { $script:RecordPathInModule }
                    Mock Get-EntraCredentialRecordAccount { }
                    Mock Set-Content {
                        $script:Calls.Add([PSCustomObject]@{ Method = 'RECORD'; Path = ''; Body = $null })
                    }
                    Mock Remove-TestCertificate {
                        $script:Calls.Add([PSCustomObject]@{ Method = 'REMOVE'; Path = $Thumbprint; Body = $null })
                        $true
                    }
                }
            }

            It 'removes the one the old record names, after the new record is written, when <Case>' -ForEach @(
                @{ Case = 'the record says it is in the certificate store'
                    Protection = '"keyProtection":"CertificateStore",'
                }
                @{ Case = 'the record is from before the vault existed'; Protection = '' }
            ) {
                $text = "{$script:Tenant,`"clientId`":`"old`",$Protection$script:OldKey}"
                [System.IO.File]::WriteAllText($script:RecordPath, $text)
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Force -Confirm:$false 6>$null | Out-Null

                    $last = @($script:Calls | Select-Object -Last 2)
                    $last[0].Method | Should-Be 'RECORD'
                    $last[1].Method | Should-Be 'REMOVE'
                    $last[1].Path | Should-Be ('AB12' * 10)
                    Should-Invoke Remove-TestCertificate -Times 1 -Exactly
                }
            }

            It 'removes none when <Case>' -ForEach @(
                @{ Case = 'the old key is in a vault'
                    Text = '{<tenant>,"clientId":"old","keyProtection":"SecretStore",<key>}'
                }
                @{ Case = 'the old record names none'; Text = '{<tenant>,"clientId":"old"}' }
                # -Force passes this record without a look at whether its app still exists.
                @{ Case = 'the old record names no tenant'; Text = '{"clientId":"another-app",<key>}' }
                @{ Case = 'the old record cannot be read'; Text = 'not json' }
                @{ Case = 'there is no old record'; Text = '' }
            ) {
                if ($Text) {
                    $record = $Text.Replace('<tenant>', $script:Tenant).Replace('<key>', $script:OldKey)
                    [System.IO.File]::WriteAllText($script:RecordPath, $record)
                }
                InModuleScope TestEnvironment {
                    New-EntraServiceApp -Force -Confirm:$false 6>$null | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'RECORD' }) | Should-BeCollection -Count 1
                    Should-Invoke Remove-TestCertificate -Times 0 -Exactly
                }
            }

            It 'keeps the old one when the new record cannot be written' {
                $text = $script:OldRecord
                [System.IO.File]::WriteAllText($script:RecordPath, $text)
                InModuleScope TestEnvironment {
                    Mock Set-Content { throw 'the disk is full' }

                    { New-EntraServiceApp -Force -Confirm:$false -ErrorAction Stop 6>$null } |
                        Should-Throw -FullyQualifiedErrorId 'EntraServiceAppRecordNotWritten,*'

                    Should-Invoke Remove-TestCertificate -Times 0 -Exactly
                }
            }

            It 'warns and still succeeds when the old one cannot be removed, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                $text = $script:OldRecord
                [System.IO.File]::WriteAllText($script:RecordPath, $text)
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Remove-TestCertificate { throw 'Access is denied.' }

                    $runArgs = @{
                        Force = $true; PassThru = $true; Confirm = $false; ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'; WarningVariable = 'removeWarning'
                    }
                    $app = New-EntraServiceApp @runArgs 6>$null

                    $app.ClientId | Should-Be 'app-client-id'
                    $pattern = "*previous certificate '$('AB12' * 10)'*Access is denied"
                    @($removeWarning | Where-Object { "$_" -like $pattern }) | Should-BeCollection -Count 1
                }
            }
        }

        Context 'The vault key of the app that is replaced' {

            BeforeEach {
                # Set-Content is mocked, so the record on disk stays the old one and the calls tell the order.
                $script:RecordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                $script:OldRecord = @{
                    tenantId = '00000000-0000-0000-0000-000000000001'; clientId = 'old'
                    keyProtection = 'SecretStore'; vaultName = 'OldVault'; secretName = 'old-key'
                }
                InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:RecordPath } {
                    param($RecordPath)
                    $script:RecordPathInModule = $RecordPath
                    Mock Get-TestCredentialPath { $script:RecordPathInModule }
                    Mock Get-EntraCredentialRecordAccount { }
                    Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
                    # One store under every vault name, as SecretStore keeps it.
                    $script:SecretTable = @{}
                    Mock Get-TestSecretVault {
                        [PSCustomObject]@{ Name = $VaultName; ModuleName = 'Microsoft.PowerShell.SecretStore' }
                    }
                    Mock Set-TestVaultSecret { $script:SecretTable[$SecretName] = 'new'; $true }
                    Mock Set-Content {
                        $script:Calls.Add([PSCustomObject]@{ Method = 'RECORD'; Path = ''; Body = $null })
                    }
                    Mock Remove-TestVaultSecret {
                        $script:Calls.Add([PSCustomObject]@{
                                Method = 'DROP'; Path = "$VaultName/$SecretName"; Body = $null
                            })
                        $script:SecretTable.Remove($SecretName)
                        $true
                    }
                }
            }

            It 'goes with its password, after the record is written, when the new key goes to <Case>' -ForEach @(
                @{ Case = 'the certificate store'; Arguments = @{} }
                @{ Case = 'another name in another vault'
                    Arguments = @{ UseSecretStore = $true; VaultName = 'NewVault' }
                }
                @{ Case = 'another name in the same vault'
                    Arguments = @{ UseSecretStore = $true; VaultName = 'OldVault' }
                }
            ) {
                [System.IO.File]::WriteAllText($script:RecordPath, ($script:OldRecord | ConvertTo-Json))
                InModuleScope TestEnvironment -Parameters @{ Arguments = $Arguments } {
                    param($Arguments)
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                    $runArgs = @{ Force = $true; Confirm = $false; VaultPassword = $script:OwnPassword }
                    New-EntraServiceApp @runArgs @Arguments 6>$null | Out-Null

                    $last = @($script:Calls | Select-Object -Last 3)
                    $last[0].Method | Should-Be 'RECORD'
                    $last[1].Path | Should-Be 'OldVault/old-key'
                    $last[2].Path | Should-Be 'OldVault/old-key-password'
                    Should-Invoke Remove-TestVaultSecret -Times 2 -Exactly -ExclusiveFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword) -and $Confirm -eq $false
                    }
                }
            }

            It 'leaves the new key in the store when the old one was there under <Case>' -ForEach @(
                @{ Case = 'the same vault name'; OldVaultName = 'NewVault' }
                @{ Case = 'another vault name'; OldVaultName = 'OldVault' }
            ) {
                $keyName = "EntraEnvironment-$($script:OldRecord.tenantId)"
                $script:OldRecord['vaultName'] = $OldVaultName
                $script:OldRecord['secretName'] = $keyName
                [System.IO.File]::WriteAllText($script:RecordPath, ($script:OldRecord | ConvertTo-Json))
                InModuleScope TestEnvironment -Parameters @{ KeyName = $keyName } {
                    param($KeyName)
                    $script:SecretTable[$KeyName] = 'old'
                    $script:SecretTable["$KeyName-password"] = 'old'
                    $runArgs = @{ Force = $true; UseSecretStore = $true; VaultName = 'NewVault'; Confirm = $false }

                    New-EntraServiceApp @runArgs 6>$null | Out-Null

                    $script:SecretTable[$KeyName] | Should-Be 'new'
                    $script:SecretTable["$KeyName-password"] | Should-Be 'new'
                }
            }

            It 'ends before any change when the old vault cannot be looked up, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                $script:OldRecord['secretName'] = "EntraEnvironment-$($script:OldRecord.tenantId)"
                [System.IO.File]::WriteAllText($script:RecordPath, ($script:OldRecord | ConvertTo-Json))
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Get-TestSecretVault { throw 'The registry cannot be read.' }
                    $runArgs = @{
                        Force = $true; UseSecretStore = $true; VaultName = 'NewVault'; Confirm = $false
                        ErrorAction = $Preference
                    }

                    { New-EntraServiceApp @runArgs 6>$null } |
                        Should-Throw -ExceptionMessage 'The registry cannot be read.'

                    @($script:Calls | Where-Object { $_.Method -ne 'GET' }) | Should-BeCollection -Count 0
                    Should-Invoke Set-TestVaultSecret -Times 0 -Exactly
                }
            }

            It 'is not removed when <Case>' -ForEach @(
                # -Force passes this record without a look at whether its app still exists.
                @{ Case = 'the old record names no tenant'; Change = @{ tenantId = '' }; WarningCount = 1 }
                @{ Case = 'the old record names no secret'; Change = @{ secretName = '' }; WarningCount = 0 }
            ) {
                foreach ($name in $Change.Keys) { $script:OldRecord[$name] = $Change[$name] }
                [System.IO.File]::WriteAllText($script:RecordPath, ($script:OldRecord | ConvertTo-Json))
                InModuleScope TestEnvironment -Parameters @{ WarningCount = $WarningCount } {
                    param($WarningCount)
                    $runArgs = @{
                        Force = $true; UseSecretStore = $true; VaultName = 'NewVault'; Confirm = $false
                        WarningAction = 'SilentlyContinue'; WarningVariable = 'leftWarning'
                    }
                    New-EntraServiceApp @runArgs 6>$null | Out-Null

                    @($script:Calls | Where-Object { $_.Method -eq 'RECORD' }) | Should-BeCollection -Count 1
                    Should-Invoke Remove-TestVaultSecret -Times 0 -Exactly
                    # What is left, and which no record names any more, is said.
                    @($leftWarning | Where-Object { "$_" -like "*'OldVault'*'old-key' and 'old-key-password'*" }) |
                        Should-BeCollection -Count $WarningCount
                }
            }

            It 'stays when the new record cannot be written' {
                [System.IO.File]::WriteAllText($script:RecordPath, ($script:OldRecord | ConvertTo-Json))
                InModuleScope TestEnvironment {
                    Mock Set-Content { throw 'the disk is full' }

                    { New-EntraServiceApp -Force -Confirm:$false -ErrorAction Stop 6>$null } |
                        Should-Throw -FullyQualifiedErrorId 'EntraServiceAppRecordNotWritten,*'

                    Should-Invoke Remove-TestVaultSecret -Times 0 -Exactly
                }
            }

            It 'is reported when it cannot be removed, and the run goes on, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                [System.IO.File]::WriteAllText($script:RecordPath, ($script:OldRecord | ConvertTo-Json))
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Remove-TestVaultSecret { throw 'A valid password is required.' }

                    $runArgs = @{
                        Force = $true; PassThru = $true; Confirm = $false; ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'; WarningVariable = 'removeWarning'
                    }
                    $app = New-EntraServiceApp @runArgs 6>$null

                    $app.ClientId | Should-Be 'app-client-id'
                    $pattern = ("*from vault 'OldVault'*'old-key' and 'old-key-password'*" +
                        'valid password is required*')
                    @($removeWarning | Where-Object { "$_" -like $pattern }) | Should-BeCollection -Count 1
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'One service app per tenant' {

            BeforeEach {
                $script:RecordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                $script:RecordText = '{"tenantId":"00000000-0000-0000-0000-000000000001","clientId":"other-client"}'
                [System.IO.File]::WriteAllText($script:RecordPath, $script:RecordText)
                InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:RecordPath } {
                    param($RecordPath)
                    $script:RecordPathInModule = $RecordPath
                    Mock Get-TestCredentialPath { $script:RecordPathInModule }
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Path -eq "/applications(appId='other-client')") {
                            return [PSCustomObject]@{ id = 'other-object'; appId = 'other-client'; displayName = 'LAB2-ServiceApp' }
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/applications') { return @() }
                        return $null
                    }
                }
            }

            It 'refuses before any change while the record names another app that exists, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                $thrown = $null
                try {
                    InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                        param($Preference)
                        New-EntraServiceApp -Confirm:$false -ErrorAction $Preference 6>$null | Out-Null
                    }
                } catch {
                    $thrown = $_
                }

                $thrown.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordInUse,*'
                $thrown.Exception.Message | Should-BeLikeString "*'LAB2-ServiceApp', which still exists*one service app*"
                InModuleScope TestEnvironment {
                    @($script:Calls | Where-Object { $_.Method -ne 'GET' }).Count | Should-Be 0
                }
                [System.IO.File]::ReadAllText($script:RecordPath) | Should-Be $script:RecordText
            }

            It 'refuses under -Force too while the record names an app of another name, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Path -eq "/applications(appId='other-client')") {
                            return [PSCustomObject]@{ id = 'other-object'; appId = 'other-client'; displayName = 'LAB2-ServiceApp' }
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/applications') {
                            return @([PSCustomObject]@{ id = 'object-1'; appId = 'client-1'; displayName = 'ENTRALAB-ServiceApp' })
                        }
                        return $null
                    }
                }

                $thrown = $null
                try {
                    InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                        param($Preference)
                        New-EntraServiceApp -Force -Confirm:$false -ErrorAction $Preference 6>$null | Out-Null
                    }
                } catch {
                    $thrown = $_
                }

                $thrown.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordInUse,*'
                InModuleScope TestEnvironment {
                    @($script:Calls | Where-Object { $_.Method -ne 'GET' }).Count | Should-Be 0
                }
                [System.IO.File]::ReadAllText($script:RecordPath) | Should-Be $script:RecordText
            }

            It 'sets up no vault before it refuses, under -UseSecretStore' {
                $thrown = $null
                try {
                    InModuleScope TestEnvironment {
                        Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
                        New-EntraServiceApp -UseSecretStore -Confirm:$false -ErrorAction Stop 6>$null | Out-Null
                    }
                } catch {
                    $thrown = $_
                }

                $thrown.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordInUse,*'
                InModuleScope TestEnvironment {
                    Should-Invoke Initialize-TestSecretVault -Times 0 -Exactly
                }
            }

            It 'replaces every app of its name under -Force, when the record names the second of two' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Method -eq 'GET' -and $Path -eq '/applications') {
                            return @(
                                [PSCustomObject]@{ id = 'old-object'; appId = 'old-client'; displayName = 'ENTRALAB-ServiceApp' }
                                [PSCustomObject]@{ id = 'other-object'; appId = 'other-client'; displayName = 'ENTRALAB-ServiceApp' }
                            )
                        }
                        if ($Path -like "*servicePrincipals?`$filter=appId eq '00000003*") {
                            return [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'graph-sp-id' }) }
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/servicePrincipals') { return @() }
                        if ($Method -eq 'POST' -and $Path -eq '/applications') {
                            return [PSCustomObject]@{ id = 'app-object-id'; appId = 'app-client-id' }
                        }
                        if ($Method -eq 'POST' -and $Path -eq '/servicePrincipals') { return [PSCustomObject]@{ id = 'new-sp-id' } }
                        return $null
                    }

                    New-EntraServiceApp -Force -Confirm:$false -WarningAction SilentlyContinue 6>$null | Out-Null

                    $deleted = @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '/applications/*' })
                    $deleted | Should-BeCollection -Count 2
                    @($deleted.Path) | Should-ContainCollection @('/applications/old-object', '/applications/other-object')
                    @($script:Calls | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq '/applications' }).Count | Should-Be 1
                }
            }

            It 'replaces the app the record names under -Force without asking whether it is another one' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Method -eq 'GET' -and $Path -eq '/applications') {
                            return @([PSCustomObject]@{ id = 'other-object'; appId = 'other-client'; displayName = 'ENTRALAB-ServiceApp' })
                        }
                        if ($Path -like "*servicePrincipals?`$filter=appId eq '00000003*") {
                            return [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'graph-sp-id' }) }
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/servicePrincipals') { return @() }
                        if ($Method -eq 'POST' -and $Path -eq '/applications') {
                            return [PSCustomObject]@{ id = 'app-object-id'; appId = 'app-client-id' }
                        }
                        if ($Method -eq 'POST' -and $Path -eq '/servicePrincipals') { return [PSCustomObject]@{ id = 'new-sp-id' } }
                        return $null
                    }

                    New-EntraServiceApp -Force -Confirm:$false -WarningAction SilentlyContinue 6>$null | Out-Null

                    @($script:Calls | Where-Object { $_.Path -like '/applications(appId=*' }).Count | Should-Be 0
                    @($script:Calls | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -eq '/applications/other-object' }).Count |
                        Should-Be 1
                    @($script:Calls | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq '/applications' }).Count | Should-Be 1
                }
            }

            It 'ends before any change when the lookup of an existing app fails, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                [System.IO.File]::Delete($script:RecordPath)
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Method -eq 'GET' -and $Path -eq '/applications') { throw 'Graph GET failed with HTTP 503' }
                        return $null
                    }
                }

                $thrown = $null
                try {
                    InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                        param($Preference)
                        New-EntraServiceApp -Confirm:$false -ErrorAction $Preference 6>$null | Out-Null
                    }
                } catch {
                    $thrown = $_
                }

                $thrown.FullyQualifiedErrorId | Should-BeLikeString 'EntraServiceAppLookupFailed,*'
                InModuleScope TestEnvironment {
                    @($script:Calls | Where-Object { $_.Method -ne 'GET' }).Count | Should-Be 0
                }
            }
        }

        Context 'Honesty about the handover' {

            It 'reports HandoverVerified false when the new app cannot yet authenticate' {
                InModuleScope TestEnvironment {
                    Mock Get-EntraAccessToken { throw 'not published yet' }

                    $result = New-EntraServiceApp -Confirm:$false -PassThru -WarningAction SilentlyContinue 6>$null

                    $result.HandoverVerified | Should-BeFalse
                }
            }

            It 'reports which permissions were refused rather than claiming them all' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraRequest {
                        $script:Calls.Add([PSCustomObject]@{ Method = $Method; Path = $Path; Body = $Body })
                        if ($Method -eq 'GET' -and $Path -eq '/applications') { return @() }
                        if ($Path -like "*servicePrincipals?`$filter=appId eq '00000003*") {
                            return [PSCustomObject]@{ value = @([PSCustomObject]@{ id = 'graph-sp-id' }) }
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/servicePrincipals') { return @() }
                        if ($Method -eq 'POST' -and $Path -eq '/applications') { return [PSCustomObject]@{ id = 'a'; appId = 'b' } }
                        if ($Method -eq 'POST' -and $Path -eq '/servicePrincipals') { return [PSCustomObject]@{ id = 'sp' } }
                        if ($Path -like '*/appRoleAssignments') { throw 'Authorization_RequestDenied' }
                        return $null
                    }

                    $result = New-EntraServiceApp -Confirm:$false -PassThru -WarningAction SilentlyContinue 6>$null

                    $result.GrantedPermissions.Count | Should-Be 0
                    $result.RefusedPermissions.Count | Should-BeGreaterThan 0
                }
            }
        }
    }
}
