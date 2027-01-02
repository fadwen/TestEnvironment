#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What stands in front of a change that cannot be taken back, for a caller with -ErrorAction
    SilentlyContinue and no try around the call. PowerShell steps over a throw there: the next
    statement deleted the account in use, or wrote a credential record that names no app.

    The first block holds the guards in front of a deletion in New-FreeIPAServiceApp and
    New-OktaServiceApp and the creation steps of New-EntraServiceApp. The Authentik bootstrap has
    its own tests of those. The second holds every command that saves a secret, on Authentik,
    Entra, FreeIPA, Okta, OneLogin and PingOne: where the secret cannot be encrypted, the command is
    refused before its first change.

    Pester runs every test inside a try, where a throw is never stepped over. These run in a
    runspace of their own, with the functions the command calls replaced in its own copy of the
    module, because a mock does not reach it.
#>

BeforeDiscovery {
    # What every error after the application exists says: which one was left, and how to replace it.
    $script:LeftBehind = "*'ZZ-TEST-*' (a1) was left in the tenant; run again with -Force to replace it.*"
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $script:Shell = [powershell]::Create()
    $setup = {
        param($ManifestPath, $StandInRoot)
        Import-Module -Name $ManifestPath
        & (Get-Module -Name TestEnvironment) {
            param($StandInRoot)
            # The real folder may hold a person's records. TestDrive is not a drive in this
            # runspace, so its path comes in as text.
            $script:StandInCredentialRoot = $StandInRoot
            function script:Get-TestCredentialRoot { $script:StandInCredentialRoot }
            function script:Get-FreeIPAConnection {
                @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; ApiVersion = '2.257' }
            }
            function script:Get-OktaConnection {
                $authType = 'ApiToken'
                if ($script:AuthType) { $authType = $script:AuthType }
                @{ OrgUrl = 'https://lab.example.com'; Prefix = 'ZZ-TEST'; AuthType = $authType }
            }
            # Windows where DPAPI does not work, as in a session whose user profile is not loaded.
            function script:ConvertFrom-SecureString {
                param($SecureString)
                if ($script:EncryptionFails) { throw 'The system cannot find the file specified.' }
                # Without DPAPI the real cmdlet only encodes, which the module does not accept.
                if ($script:TestEnvironmentRuntime.Platform -ne 'Windows') { return 'encrypted' }
                Microsoft.PowerShell.Security\ConvertFrom-SecureString -SecureString $SecureString
            }
            # Each case says which platform the command is on, whichever the tests run on. Off Windows
            # is for the commands that must refuse to save a secret there.
            function script:Get-TestRuntime {
                $platform = if ($script:OffWindows) { 'Linux' } else { 'Windows' }
                [PSCustomObject]@{ Platform = $platform; Capability = $script:TestEnvironmentRuntime.Capability }
            }
            function script:Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed' }
            }
            function script:Test-AuthentikOwnAccount { $false }
            function script:Invoke-AuthentikRequest { param($Method, $Path) $script:Sent.Add("$Method $Path") }
            function script:Get-OneLoginConnection {
                @{ Subdomain = 'contoso'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com' }
            }
            function script:Get-OneLoginSeededObject { }
            function script:Invoke-OneLoginRequest { param($Method, $Path) $script:Sent.Add("$Method $Path") }
            function script:Export-OneLoginCredential { $script:Sent.Add('RECORD') }
            function script:Export-PingOneCredential { $script:Sent.Add('RECORD') }
            function script:Invoke-PingOneRequest {
                param($Method, $Path)
                $script:Sent.Add("$Method $Path")
                [PSCustomObject]@{
                    name = 'lab'; type = 'SANDBOX'
                    organization = [PSCustomObject]@{ id = 'o1' }; license = [PSCustomObject]@{ id = 'l1' }
                }
            }
            function script:Invoke-TestSeedStep {
                param($Name, $StepType)
                $script:Sent.Add("STEP $Name")
                [PSCustomObject]@{
                    PSTypeName = 'TestSeedStepCall'
                    Step = [PSCustomObject]@{
                        PSTypeName = $StepType
                        Name = $Name
                        Attempted = $true
                        Success = $true
                        Result = $null
                        Errors = @()
                    }
                    ErrorRecord = @()
                }
            }
            function script:Initialize-TestSecretVault { [PSCustomObject]@{ Available = [bool]$script:VaultUsable } }
            function script:Set-TestVaultSecret {
                $script:Sent.Add('VAULT')
                if ($script:Fails -eq 'VAULT') { throw 'the vault refused the secret' }
            }
            function script:New-OktaRsaKeyPair { @{ PublicJwk = @{ kid = 'k' }; PrivateJwk = @{ kid = 'k' } } }
            function script:Set-FreeIPAPassword { $script:Sent.Add('PASSWORD') }
            function script:New-FreeIPAHttpClient {
                [PSCustomObject]@{ Client = [System.IO.MemoryStream]::new(); Cookies = $null }
            }
            function script:Connect-FreeIPASession {
                [PSCustomObject]@{ Success = $false; Reason = 'password-expired' }
            }
            function script:Import-FreeIPACredential {
                [PSCustomObject]@{
                    BaseUrl = 'https://ipa.example.com'
                    Username = 'zz-test-automation'
                    Password = 'old-value'
                    CaCertificate = $null
                    Protection = 'None'
                    VaultName = $null
                }
            }
            function script:Export-FreeIPACredential { $script:Sent.Add('RECORD') }
            function script:Export-OktaAppCredential { $script:Sent.Add('RECORD') }
            function script:Get-EntraConnection {
                @{ TenantId = 'tenant1'; TenantName = 'lab'; AuthMode = 'DeviceCode'; GraphBaseUri = 'https://graph.example.com' }
            }
            function script:Get-EntraSeedMarker { @{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; Description = 'seeded' } }
            function script:Get-EntraSeedData { [PSCustomObject]@{ Permission = 'User.Read.All'; AppRoleId = 'role1' } }
            function script:Get-EntraAccessToken { }
            function script:Save-TestCertificate {
                $script:Sent.Add('STORE')
                if ($script:Fails -eq 'STORE') { throw 'the store refused the certificate' }
                $true
            }
            function script:Remove-TestCertificate { $script:Sent.Add('STORE REMOVE') }
            function script:Get-TestCredentialPath { 'record.json' }
            # The Entra record is written with Set-Content; this copy in the module scope is found
            # first, so nothing reaches the disk.
            function script:Set-Content {
                $script:Sent.Add('RECORD')
                if ($script:Fails -eq 'RECORD') { throw 'the record could not be written' }
            }
            function script:Start-Sleep { }
            function script:Invoke-EntraRequest {
                param($Method, $Path)
                $script:Sent.Add("$Method $Path")
                if ("$Method $Path" -eq $script:Fails) { throw "$Method $Path failed" }
                if ("$Method $Path" -eq 'POST /applications') { return [PSCustomObject]@{ id = 'app1'; appId = 'a1' } }
                # A previous app exists only in the cases about replacing it.
                if ($script:Fails -like 'DELETE *' -or $script:EntraAppExists) {
                    if ("$Method $Path" -eq 'GET /applications') { return [PSCustomObject]@{ id = 'old1'; appId = 'olda' } }
                    if ("$Method $Path" -eq 'GET /servicePrincipals') { return [PSCustomObject]@{ id = 'oldsp' } }
                }
                if ("$Method $Path" -eq 'POST /servicePrincipals') { return [PSCustomObject]@{ id = 'sp1' } }
            }
            function script:Invoke-FreeIPARequest {
                # The other arguments of a call are not read, and land in the rest.
                param($Method)
                $script:Sent.Add($Method)
                if ($Method -eq $script:Fails) { throw "$Method failed" }
                if ($Method -in 'user_show', 'user_add') { return [PSCustomObject]@{ result = [PSCustomObject]@{} } }
            }
            function script:Invoke-OktaRequest {
                param($Method, $Path)
                $script:Sent.Add("$Method $Path")
                if ("$Method $Path" -eq $script:Fails) { throw "$Method $Path failed" }
                if ("$Method $Path" -eq 'GET /api/v1/apps') {
                    return [PSCustomObject]@{ id = 'old1'; label = 'ZZ-TEST Test Environment Automation' }
                }
            }
        } $StandInRoot
    }
    $standInRoot = Join-Path -Path $TestDrive -ChildPath '.testenvironment'
    $manifestPath = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
    $null = $script:Shell.AddScript($setup.ToString()).AddArgument($manifestPath).AddArgument(
        $standInRoot).Invoke()
}

AfterAll {
    $script:Shell.Dispose()
}

Describe 'Replacing a service app under SilentlyContinue' -Tag 'Unit', 'Public', 'Safety' {

    Context 'Error Handling' {

        It '<Command> sends only what it should and gives <Id> when <Case>' -ForEach @(
            @{ Command = 'New-FreeIPAServiceApp'; Case = 'the account exists and -Force is not given'
                AppArgs = @{}; Fails = ''; Id = 'FreeIPAServiceAccountExists'; Writes = @()
            }
            @{ Command = 'New-FreeIPAServiceApp'; Case = 'the account cannot be looked up'
                AppArgs = @{ Force = $true }; Fails = 'user_show'; Id = 'user_show failed'; Writes = @()
            }
            @{ Command = 'New-FreeIPAServiceApp'; Case = 'the vault is not usable'
                AppArgs = @{ Force = $true; UseSecretStore = $true }; Fails = ''; Id = 'FreeIPAVaultNotUsable'; Writes = @()
            }
            @{ Command = 'New-FreeIPAServiceApp'; Case = 'the deletion is refused'
                AppArgs = @{ Force = $true }; Fails = 'user_del'; Id = 'user_del failed'; Writes = @('user_del')
            }
            @{ Command = 'New-FreeIPAServiceApp'; Case = 'the new account has no password'
                AppArgs = @{ Force = $true }; Fails = ''; Id = 'FreeIPANoPasswordReturned'; Writes = @('user_del', 'user_add')
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'the session is not on an API token'
                AppArgs = @{ Force = $true }; Fails = ''; Id = 'OktaServiceAppNeedsApiToken'; Writes = @()
                AuthType = 'ServiceApp'
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'the app exists and -Force is not given'
                AppArgs = @{}; Fails = ''; Id = 'OktaServiceAppExists'; Writes = @()
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'the apps cannot be listed'
                AppArgs = @{ Force = $true }; Fails = 'GET /api/v1/apps'; Id = 'GET /api/v1/apps failed'; Writes = @()
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'the vault is not usable'
                AppArgs = @{ Force = $true; UseSecretStore = $true }; Fails = ''; Id = 'OktaVaultNotUsable'; Writes = @()
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'the deletion is refused'
                AppArgs = @{ Force = $true }; Fails = 'DELETE /api/v1/apps/old1'; Id = 'OktaObjectNotDeleted'
                Writes = @('POST /api/v1/apps/old1/lifecycle/deactivate', 'DELETE /api/v1/apps/old1')
                Says = 'DELETE /api/v1/apps/old1 failed. It was deactivated before that and is inactive now.'
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'the registration is refused'
                AppArgs = @{ Force = $true }; Fails = 'POST /oauth2/v1/clients'; Id = 'POST /oauth2/v1/clients failed'
                Writes = @('POST /api/v1/apps/old1/lifecycle/deactivate', 'DELETE /api/v1/apps/old1', 'POST /oauth2/v1/clients')
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'a permission is unknown'
                AppArgs = @{ Scope = 'Nope.All' }; Fails = ''; Id = 'EntraServiceAppUnknownPermission'; Writes = @()
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the vault is not usable'
                AppArgs = @{ UseSecretStore = $true }; Fails = ''; Id = 'EntraVaultNotUsable'; Writes = @()
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the application is refused'
                AppArgs = @{}; Fails = 'POST /applications'; Id = 'EntraServiceAppNotCreated'
                Writes = @('POST /applications')
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the certificate is refused'
                AppArgs = @{}; Fails = 'PATCH /applications/app1'; Id = 'EntraServiceAppCertificateNotAttached'
                Writes = @('POST /applications', 'PATCH /applications/app1'); Says = $script:LeftBehind
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the previous application cannot be deleted'
                AppArgs = @{ Force = $true }; Fails = 'DELETE /applications/old1'; Id = 'EntraServiceAppNotRemoved'
                Writes = @('DELETE /servicePrincipals/oldsp', 'DELETE /applications/old1')
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'only the previous service principal cannot be deleted'
                AppArgs = @{ Force = $true }; Fails = 'DELETE /servicePrincipals/oldsp'; Id = 'no error'
                Writes = @('DELETE /servicePrincipals/oldsp', 'DELETE /applications/old1', 'POST /applications',
                    'PATCH /applications/app1', 'POST /servicePrincipals', 'STORE', 'RECORD')
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the service principal is refused'
                AppArgs = @{}; Fails = 'POST /servicePrincipals'; Id = 'EntraServicePrincipalNotCreated'
                Writes = @('POST /applications', 'PATCH /applications/app1', 'POST /servicePrincipals'); Says = $script:LeftBehind
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the vault refuses the key'
                AppArgs = @{ UseSecretStore = $true }; VaultUsable = $true; Fails = 'VAULT'; Id = 'EntraServiceAppKeyNotStored'
                Writes = @('POST /applications', 'PATCH /applications/app1', 'POST /servicePrincipals',
                    'VAULT'); Says = $script:LeftBehind
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the certificate store refuses the key'
                AppArgs = @{}; Fails = 'STORE'; Id = 'EntraServiceAppKeyNotStored'
                Writes = @('POST /applications', 'PATCH /applications/app1', 'POST /servicePrincipals',
                    'STORE'); Says = $script:LeftBehind
            }
            @{ Command = 'New-EntraServiceApp'; Case = 'the record cannot be written'
                AppArgs = @{}; Fails = 'RECORD'; Id = 'EntraServiceAppRecordNotWritten'
                Writes = @('POST /applications', 'PATCH /applications/app1', 'POST /servicePrincipals',
                    'STORE', 'RECORD'); Says = $script:LeftBehind
            }
        ) {
            $script:Shell.Commands.Clear()
            $script:Shell.Streams.ClearStreams()
            $run = {
                param($Command, $AppArgs, $Fails, $AuthType, $VaultUsable)
                & (Get-Module -Name TestEnvironment) {
                    param($Command, $AppArgs, $Fails, $AuthType, $VaultUsable)
                    $script:Fails = $Fails
                    $script:AuthType = $AuthType
                    $script:VaultUsable = $VaultUsable
                    $script:Sent = [System.Collections.Generic.List[string]]::new()
                    & $Command @AppArgs -Confirm:$false -ErrorAction SilentlyContinue
                } $Command $AppArgs $Fails $AuthType $VaultUsable
                & (Get-Module -Name TestEnvironment) { $script:Sent }
            }
            $null = $script:Shell.AddScript($run.ToString())
            foreach ($value in $Command, $AppArgs, $Fails, $AuthType, $VaultUsable) {
                $null = $script:Shell.AddArgument($value)
            }
            $sent = @($script:Shell.Invoke() | ForEach-Object { "$_" })

            @($sent | Where-Object { $_ -notlike 'GET *' -and $_ -ne 'user_show' }) -join '; ' |
                Should-Be ($Writes -join '; ')
            if ($Id -eq 'no error') {
                $script:Shell.Streams.Error.Count | Should-Be 0
            } else {
                $script:Shell.Streams.Error[0].FullyQualifiedErrorId | Should-BeLikeString "*$Id*"
            }
            if ($Says) {
                $script:Shell.Streams.Error[0].Exception.Message | Should-BeLikeString $Says
            }
        }
    }
}

Describe 'Saving a secret that cannot be encrypted' -Tag 'Unit', 'Public', 'Safety' {

    BeforeAll {
        $script:RunWithoutEncryption = {
            param([string]$Command, [hashtable]$AppArgs, [string]$Where, [bool]$ExistingApp)
            $script:Shell.Commands.Clear()
            $script:Shell.Streams.ClearStreams()
            $run = {
                param($Command, $AppArgs, $Where, $ExistingApp)
                & (Get-Module -Name TestEnvironment) {
                    param($Command, $AppArgs, $Where, $ExistingApp)
                    $script:Fails = ''
                    $script:EntraAppExists = $ExistingApp
                    $script:AuthType = ''
                    $script:VaultUsable = $true
                    $script:Sent = [System.Collections.Generic.List[string]]::new()
                    $script:OffWindows = $Where -eq 'off Windows'
                    $script:EncryptionFails = $Where -ne 'off Windows'
                    $secret = ConvertTo-TestSecureString -PlainText 'example-client-value'
                    if ($AppArgs.ContainsKey('SaveSecret')) { $AppArgs['ClientSecret'] = $secret }
                    # No try, not even one with only a finally: under a try anywhere up the stack an
                    # error ends the command, and a guard that fails to stop it would still pass.
                    & $Command @AppArgs -ErrorAction SilentlyContinue
                } $Command $AppArgs $Where $ExistingApp
            }
            $null = $script:Shell.AddScript($run.ToString()).AddArgument($Command).AddArgument($AppArgs).AddArgument(
                $Where).AddArgument($ExistingApp).Invoke()
            $script:Shell.Commands.Clear()
            $read = {
                & (Get-Module -Name TestEnvironment) {
                    $script:OffWindows = $false
                    $script:EncryptionFails = $false
                    $script:EntraAppExists = $false
                    $script:Sent
                }
            }
            @($script:Shell.AddScript($read.ToString()).Invoke() | ForEach-Object { "$_" })
        }
        $script:HasFreeIPAConnection = {
            $script:Shell.Commands.Clear()
            $read = '& (Get-Module -Name TestEnvironment) { $null -ne $script:FreeIPAConnection }'
            $script:Shell.AddScript($read).Invoke()[0]
        }
        # The refusal has an ID of its own for each reason.
        $script:RefusalId = @{
            'off Windows' = 'TestSecretNotEncryptable'
            'on Windows without DPAPI' = 'TestSecretEncryptionFailed'
        }
        $script:RefusalCount = {
            param([string]$Where)
            $id = $script:RefusalId[$Where]
            @($script:Shell.Streams.Error | Where-Object { $_.FullyQualifiedErrorId -like "$id*" }).Count
        }
    }

    Context 'Error Handling, a login that the realm refuses' {

        It 'Connect-FreeIPAEnvironment gives the error and stores no connection' {
            $password = [System.Security.SecureString]::new()
            $password.AppendChar('x')
            $connectArgs = @{
                BaseUrl = 'https://ipa.example.com'
                Credential = [pscredential]::new('admin', $password)
            }

            $sent = @(& $script:RunWithoutEncryption 'Connect-FreeIPAEnvironment' $connectArgs 'off Windows')

            $sent | Should-BeCollection -Count 0
            @($script:Shell.Streams.Error |
                    Where-Object { $_.FullyQualifiedErrorId -like 'FreeIPAConnectFailed*' }) |
                Should-BeCollection -Count 1
            & $script:HasFreeIPAConnection | Should-BeFalse
        }
    }

    Context 'Error Handling, <Where>' -ForEach @(
        @{ Where = 'off Windows' }
        @{ Where = 'on Windows without DPAPI' }
    ) {

        It 'Connect-FreeIPAEnvironment leaves an expired password alone and stores no connection' {
            $connectArgs = @{ BaseUrl = 'https://ipa.example.com'; ServiceAccount = $true }

            $sent = @(& $script:RunWithoutEncryption 'Connect-FreeIPAEnvironment' $connectArgs $Where)

            $sent | Should-BeCollection -Count 0
            $refusal = @($script:Shell.Streams.Error |
                    Where-Object { $_.FullyQualifiedErrorId -like 'FreeIPAPasswordNotRotated*' })
            $refusal | Should-BeCollection -Count 1
            $refusal[0].Exception.Message |
                Should-BeLikeString '*was not changed*-Credential*New-TestServiceApp -Force -UseSecretStore*'
            & $script:HasFreeIPAConnection | Should-BeFalse
        }

        It '<Command> <Case> is refused before it changes anything, and goes on with -UseSecretStore' -ForEach @(
            @{ Command = 'New-AuthentikServiceApp'; Case = 'without a vault'; AppArgs = @{ Confirm = $false } }
            @{ Command = 'New-EntraServiceApp'; Case = 'without a vault'; AppArgs = @{ Confirm = $false } }
            @{ Command = 'New-EntraServiceApp'; Case = 'replacing an app'; ExistingApp = $true
                AppArgs = @{ Force = $true; Confirm = $false }
            }
            @{ Command = 'New-FreeIPAServiceApp'; Case = 'replacing an account'
                AppArgs = @{ Force = $true; Confirm = $false }
            }
            @{ Command = 'New-OktaServiceApp'; Case = 'replacing an app'; AppArgs = @{ Force = $true; Confirm = $false } }
            @{ Command = 'Connect-OneLoginEnvironment'; Case = '-SaveSecret'; NoRequest = $true
                AppArgs = @{ Subdomain = 'contoso'; ClientId = 'abc123'; SaveSecret = $true }
            }
            @{ Command = 'Connect-PingOneEnvironment'; Case = '-SaveSecret'; NoRequest = $true
                AppArgs = @{
                    EnvironmentId = '11111111-1111-1111-1111-111111111111'
                    ClientId = '22222222-2222-2222-2222-222222222222'
                    SaveSecret = $true
                }
            }
            @{ Command = 'New-OneLoginApp'; Case = '-SaveAppSecret'; AppArgs = @{ SaveAppSecret = $true; Confirm = $false } }
            @{ Command = 'New-OneLoginEnvironment'; Case = '-SaveAppSecret'; NoRequest = $true
                AppArgs = @{ SaveAppSecret = $true; Confirm = $false }
            }
        ) {
            $isRead = { $_ -like 'GET *' -or $_ -eq 'user_show' }

            # A copy each time: the run adds to the table, which the other condition is given too.
            $refused = @(& $script:RunWithoutEncryption $Command $AppArgs.Clone() $Where ([bool]$ExistingApp))
            & $script:RefusalCount $Where | Should-Be 1
            @($refused | Where-Object { -not (& $isRead) }) | Should-BeCollection -Count 0
            if ($NoRequest) { $refused | Should-BeCollection -Count 0 }

            $vaultArgs = $AppArgs.Clone()
            $vaultArgs['UseSecretStore'] = $true
            $sent = @(& $script:RunWithoutEncryption $Command $vaultArgs $Where ([bool]$ExistingApp))
            & $script:RefusalCount $Where | Should-Be 0
            @($sent | Where-Object { -not (& $isRead) }).Count | Should-BeGreaterThan 0
        }
    }
}
