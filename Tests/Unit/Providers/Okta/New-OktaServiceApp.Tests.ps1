#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Registering the OAuth service app that replaces the bootstrap SSWS token.

    Most of this is ordinary seeding, but three behaviours are irreversible or close to it, and
    those are what most of the file is about:

    - Refusing to create a second app with the same label. Re-registering does not replace the
      first app, it produces a second, and the credential file for the old one stops working -
      so the private key of a still-existing app is gone.
    - Revoking the bootstrap API token ONLY after the new app has proven it can issue a token.
      Okta cannot restore a revoked token or recreate one with the same value, and rotating this
      app's key later needs an SSWS token, so revoking an unproven replacement leaves no way
      back except the admin console.
    - Saying out loud when the private key ended up unencrypted.

    A test that passes because a mock was never reached would hide exactly these, so the
    interlock tests assert on the revoke call not happening rather than on the warning text.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'AppStatus', 'OwnPassword', 'RefusedMethods'
        )
    }
}


Describe 'New-OktaServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-1.okta.com'
                    Prefix = 'OKTALAB'
                    AuthType = 'ApiToken'
                }
            }

            Mock Get-OktaCredentialPath { 'TestDrive:/okta-app.json' }
            Mock New-OktaRsaKeyPair {
                @{
                    PublicJwk = @{ kty = 'RSA'; kid = 'kid-1'; n = 'nnn'; e = 'AQAB' }
                    PrivateJwk = @{ kty = 'RSA'; kid = 'kid-1'; d = 'ddd' }
                }
            }

            # Protected and encrypted by default, so the warning paths only fire where a test
            # deliberately puts them in a worse state.
            Mock Export-OktaAppCredential {
                @{ Protection = 'DPAPI'; VaultName = $null; FileProtected = $true }
            }

            Mock Get-OktaAccessToken { @{ Scopes = @('okta.users.manage') } }
            Mock Write-TestMessage { }
            Mock Resolve-OktaApiToken { @{ id = 'tok1'; name = 'bootstrap' } }
            Mock Revoke-OktaApiToken { $true }

            # No app exists yet; registration returns a client id.
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') { return @() }
                if ($Path -eq '/oauth2/v1/clients') { return [PSCustomObject]@{ client_id = 'cid1' } }
                if ($Method -eq 'GET' -and $Path -like '/api/v1/apps/*') {
                    return [PSCustomObject]@{ id = 'app1' }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'registers a service app that authenticates with a key rather than a secret' {
            # private_key_jwt with an inline JWKS is what makes the app usable without storing
            # a shared secret anywhere. A client secret would defeat the point of the exercise.
            InModuleScope TestEnvironment {
                $r = New-OktaServiceApp -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaServiceApp'

                $r.ClientId | Should-Be 'cid1'
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/oauth2/v1/clients' -and
                    $Body.token_endpoint_auth_method -eq 'private_key_jwt' -and
                    $Body.application_type -eq 'service' -and
                    $Body.grant_types -contains 'client_credentials' -and
                    @($Body.jwks.keys).Count -eq 1
                }
            }
        }

        It 'reads the app instance back rather than assuming the id matches the client id' {
            InModuleScope TestEnvironment {
                $r = New-OktaServiceApp -PassThru -Confirm:$false
                $r.AppId | Should-Be 'app1'
            }
        }

        It 'grants every requested scope and assigns every requested role' {
            InModuleScope TestEnvironment {
                $appArgs = @{
                    Scope = 'okta.users.read', 'okta.groups.read'
                    AdminRole = 'READ_ONLY_ADMIN'
                    PassThru = $true
                    Confirm = $false
                }
                $r = New-OktaServiceApp @appArgs

                @($r.Scopes) | Should-BeCollection @('okta.users.read', 'okta.groups.read')
                @($r.AdminRoles) | Should-BeCollection @('READ_ONLY_ADMIN')
                @($r.Warnings) | Should-BeCollection -Count 0
            }
        }

        It 'refuses before any request when connected as something other than an API token' -Tag 'Safety' -ForEach @(
            @{ ErrorAction = 'Stop' }
            @{ ErrorAction = 'Continue' }
        ) {
            # The seeded app is deliberately not granted okta.clients.manage, so it cannot
            # register another app. Under -Force it would first delete the old one, which may be
            # the app this session is signed in as.
            InModuleScope TestEnvironment -Parameters @{ ErrorAction = $ErrorAction } {
                param($ErrorAction)
                Mock Get-OktaConnection {
                    @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB'; AuthType = 'ServiceApp' }
                }
                Mock Invoke-OktaRequest { }

                $appArgs = @{ Force = $true; Confirm = $false; ErrorAction = $ErrorAction }
                $refusal = @{
                    FullyQualifiedErrorId = 'OktaServiceAppNeedsApiToken,*'
                    ExceptionMessage = '*okta.clients.manage*'
                }
                { New-OktaServiceApp @appArgs } | Should-Throw @refusal

                Should-Invoke Invoke-OktaRequest -Times 0 -Exactly
            }
        }

        Context 'Replacing An Existing App' -Tag 'Security' {

            It 'deactivates before deleting when replacing with -Force' {
                # Okta refuses to delete an active app, so a missing deactivate turns -Force into
                # a failure that leaves the old app in place.
                InModuleScope TestEnvironment {
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                            return @([PSCustomObject]@{
                                    id = 'existing1'; label = 'OKTALAB Test Environment Automation'
                                })
                        }
                        if ($Path -eq '/oauth2/v1/clients') {
                            return [PSCustomObject]@{ client_id = 'cid1' }
                        }
                        if ($Method -eq 'GET' -and $Path -like '/api/v1/apps/*') {
                            return [PSCustomObject]@{ id = 'app1' }
                        }
                        return $null
                    }

                    $null = New-OktaServiceApp -Force -PassThru -Confirm:$false

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/api/v1/apps/existing1/lifecycle/deactivate'
                    }
                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/apps/existing1' -and
                        $IgnoreStatus -contains 404
                    }
                }
            }

            It 'registers nothing under -Force when the old app <Case>' -ForEach @(
                @{ Case = 'could neither be deactivated nor deleted'; Status = 'ACTIVE'; Refused = 'POST', 'DELETE'
                    Message = 'DELETE refused. It could not be deactivated before that: POST refused.'
                }
                @{ Case = 'was deactivated and could not be deleted'; Status = 'ACTIVE'; Refused = @('DELETE')
                    Message = 'DELETE refused. It was deactivated before that and is inactive now.'
                }
                @{ Case = 'was inactive and could not be deleted'; Status = 'INACTIVE'; Refused = @('DELETE')
                    Message = 'DELETE refused.'
                }
            ) {
                $testArgs = @{ Status = $Status; Refused = $Refused; Message = $Message }
                InModuleScope TestEnvironment -Parameters $testArgs {
                    param($Status, $Refused, $Message)
                    $script:AppStatus = $Status
                    $script:RefusedMethods = $Refused
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                            return @([PSCustomObject]@{
                                    id = 'existing1'; label = 'OKTALAB Test Environment Automation'
                                    status = $script:AppStatus
                                })
                        }
                        if ($Path -like '/api/v1/apps/existing1*' -and $Method -in $script:RefusedMethods) {
                            throw "$Method refused."
                        }
                    }

                    { New-OktaServiceApp -Force -Confirm:$false } | Should-Throw -ExceptionMessage $Message

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Path -eq '/oauth2/v1/clients' }
                    $posts = if ($Status -eq 'ACTIVE') { 1 } else { 0 }
                    Should-Invoke Invoke-OktaRequest -Times $posts -Exactly -ParameterFilter {
                        $Method -eq 'POST' -and $Path -eq '/api/v1/apps/existing1/lifecycle/deactivate'
                    }
                }
            }

            It 'neither deletes nor registers when -Force is combined with <Case>' -ForEach @(
                @{ Case = '-WhatIf'; AppArgs = @{ WhatIf = $true }; Message = $null }
                @{ Case = 'a vault that cannot be used'; AppArgs = @{ UseSecretStore = $true; Confirm = $false }
                    Message = "*not usable, so no service app was deleted or registered*"
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ AppArgs = $AppArgs; Message = $Message } {
                    param($AppArgs, $Message)
                    Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                            return @([PSCustomObject]@{
                                    id = 'existing1'; label = 'OKTALAB Test Environment Automation'
                                })
                        }
                    }

                    if ($Message) {
                        { New-OktaServiceApp -Force @AppArgs } | Should-Throw -ExceptionMessage $Message
                    } else {
                        $null = New-OktaServiceApp -Force @AppArgs
                        Should-NotInvoke Initialize-TestSecretVault
                    }

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                }
            }
        }

        Context 'Credential Protection' -Tag 'Security' {

            It 'passes the vault through when asked for SecretStore' {
                InModuleScope TestEnvironment {
                    # Mocked because the real one reaches the machine's SecretStore, which is per
                    # user and shared with anything else that has ever used it. This test asks one
                    # question - is -VaultName forwarded - and it was answering it only on machines
                    # whose store happened to open with the module's default password. It began
                    # failing the moment the Okta provider started using Core's vault helper, whose
                    # default differs from the one this workstation's store was configured with,
                    # which is a fact about the workstation rather than about the code under test.
                    Mock Initialize-TestSecretVault {
                        [PSCustomObject]@{ VaultName = $VaultName; Available = $true; Created = $false }
                    }
                    Mock Export-OktaAppCredential {
                        @{ Protection = 'SecretStore'; VaultName = 'MyVault'; FileProtected = $true }
                    }

                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    $vaultArgs = @{
                        UseSecretStore = $true
                        VaultName = 'MyVault'
                        VaultPassword = $script:OwnPassword
                    }

                    $r = New-OktaServiceApp @vaultArgs -PassThru -Confirm:$false

                    $r.Protection | Should-Be 'SecretStore'
                    Should-Invoke Export-OktaAppCredential -Times 1 -Exactly -ParameterFilter {
                        $UseSecretStore -and $VaultName -eq 'MyVault' -and
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }

            It 'hands on the vault password without -UseSecretStore, for the key of the previous record' {
                InModuleScope TestEnvironment {
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                    $null = New-OktaServiceApp -VaultPassword $script:OwnPassword -Confirm:$false

                    Should-Invoke Export-OktaAppCredential -Times 1 -Exactly -ParameterFilter {
                        -not $UseSecretStore -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }

            It 'says so when the file could not be locked down' {
                InModuleScope TestEnvironment {
                    Mock Export-OktaAppCredential {
                        @{ Protection = 'DPAPI'; VaultName = $null; FileProtected = $false }
                    }

                    $r = New-OktaServiceApp -PassThru -Confirm:$false -WarningAction SilentlyContinue

                    @($r.Warnings | Where-Object { $_ -match 'could not be' }) |
                        Should-BeCollection -Count 1
                }
            }
        }

        Context 'API Token Revocation' -Tag 'Security' {

            It 'revokes the named token once the new app has issued one' {
                InModuleScope TestEnvironment {
                    $r = New-OktaServiceApp -RevokeApiToken bootstrap -PassThru -Confirm:$false

                    $r.ApiTokenRevoked | Should-Be 'bootstrap'
                    Should-Invoke Revoke-OktaApiToken -Times 1 -Exactly -ParameterFilter {
                        $TokenId -eq 'tok1'
                    }
                }
            }

            It 'leaves the token alone when no revocation was asked for' {
                InModuleScope TestEnvironment {
                    $r = New-OktaServiceApp -PassThru -Confirm:$false

                    Should-NotInvoke Revoke-OktaApiToken
                    Should-NotInvoke Resolve-OktaApiToken
                    $r.ApiTokenRevoked | Should-BeNull
                }
            }
        }

        It 'registers nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaServiceApp -WhatIf

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Path -eq '/oauth2/v1/clients'
                }
                Should-NotInvoke New-OktaRsaKeyPair
                Should-NotInvoke Export-OktaAppCredential
            }
        }

        It 'revokes nothing under -WhatIf, even when a token is named' {
            InModuleScope TestEnvironment {
                $null = New-OktaServiceApp -RevokeApiToken bootstrap -WhatIf

                Should-NotInvoke Revoke-OktaApiToken
            }
        }
    }

    Context 'Error Handling' {

        It 'falls back to the client id when the app instance cannot be read' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') { return @() }
                    if ($Path -eq '/oauth2/v1/clients') {
                        return [PSCustomObject]@{ client_id = 'cid1' }
                    }
                    if ($Method -eq 'GET' -and $Path -like '/api/v1/apps/*') { throw 'HTTP 404' }
                    return $null
                }

                $r = New-OktaServiceApp -PassThru -Confirm:$false
                $r.AppId | Should-Be 'cid1'
            }
        }

        Context 'Replacing An Existing App' -Tag 'Security' {

            It 'refuses to create a second app with the same label' {
                # Re-registering produces a second app rather than replacing the first, and the
                # credential file for the old one is overwritten - so its key is gone while the app
                # itself still exists and still has SUPER_ADMIN.
                InModuleScope TestEnvironment {
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                            return @([PSCustomObject]@{
                                    id = 'existing1'; label = 'OKTALAB Test Environment Automation'
                                })
                        }
                        return $null
                    }

                    { New-OktaServiceApp -Confirm:$false } |
                        Should-Throw -ExceptionMessage '*already exists*'

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Path -eq '/oauth2/v1/clients'
                    }
                }
            }
        }

        Context 'API Token Revocation' -Tag 'Security' {

            It 'does not revoke when the new app could not issue a token' {
                # The interlock that matters most. Revocation is irreversible, and rotating this
                # app's key later needs an SSWS token - so throwing the bootstrap credential away
                # before its replacement works leaves no route back except the admin console.
                InModuleScope TestEnvironment {
                    Mock Get-OktaAccessToken { throw 'HTTP 403 grant not yet propagated' }

                    $appArgs = @{
                        RevokeApiToken = 'bootstrap'
                        PassThru = $true
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $r = New-OktaServiceApp @appArgs

                    Should-NotInvoke Revoke-OktaApiToken
                    Should-NotInvoke Resolve-OktaApiToken
                    $r.ApiTokenRevoked | Should-BeNull
                    @($r.Warnings | Where-Object { $_ -match 'unproven' }) | Should-BeCollection -Count 1
                }
            }

            It 'revokes nothing when the token name cannot be resolved' {
                # An ambiguous or unknown name is refused rather than guessed at. An org routinely
                # holds several tokens, and guessing would eventually revoke somebody's CI.
                InModuleScope TestEnvironment {
                    Mock Resolve-OktaApiToken { throw "More than one token matches 'bootstrap'" }

                    $appArgs = @{
                        RevokeApiToken = 'bootstrap'
                        PassThru = $true
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $r = New-OktaServiceApp @appArgs

                    Should-NotInvoke Revoke-OktaApiToken
                    $r.ApiTokenRevoked | Should-BeNull
                    $r.ClientId | Should-Be 'cid1'
                    @($r.Warnings | Where-Object { $_ -match 'Could not revoke' }) |
                        Should-BeCollection -Count 1
                }
            }
        }

        It 'keeps going when a single scope grant fails, and reports which' {
            # A partially granted app is recoverable by hand; a failed run that created the app
            # anyway and said nothing is not.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') { return @() }
                    if ($Path -eq '/oauth2/v1/clients') {
                        return [PSCustomObject]@{ client_id = 'cid1' }
                    }
                    if ($Method -eq 'GET' -and $Path -like '/api/v1/apps/*') {
                        return [PSCustomObject]@{ id = 'app1' }
                    }
                    if ($Path -like '*/grants' -and $Body.scopeId -eq 'okta.groups.read') {
                        throw 'HTTP 403 scope not available'
                    }
                    return $null
                }

                $appArgs = @{
                    Scope = 'okta.users.read', 'okta.groups.read'
                    PassThru = $true
                    Confirm = $false
                    WarningAction = 'SilentlyContinue'
                }
                $r = New-OktaServiceApp @appArgs

                @($r.Scopes) | Should-BeCollection @('okta.users.read')
                @($r.Warnings | Where-Object { $_ -match 'okta\.groups\.read' }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'explains the consequence when the admin role cannot be assigned' {
            # Scopes without a role produce an app that authenticates and then 403s on every
            # call, which is a confusing state to debug from the symptom.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') { return @() }
                    if ($Path -eq '/oauth2/v1/clients') {
                        return [PSCustomObject]@{ client_id = 'cid1' }
                    }
                    if ($Method -eq 'GET' -and $Path -like '/api/v1/apps/*') {
                        return [PSCustomObject]@{ id = 'app1' }
                    }
                    if ($Path -like '*/roles') { throw 'HTTP 403 requires super admin' }
                    return $null
                }

                $r = New-OktaServiceApp -PassThru -Confirm:$false -WarningAction SilentlyContinue

                @($r.AdminRoles) | Should-BeCollection -Count 0
                @($r.Warnings | Where-Object { $_ -match '403' }) | Should-BeCollection -Count 1
            }
        }
    }
}
