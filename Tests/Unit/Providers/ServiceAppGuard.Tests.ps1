#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The guards in front of a deletion in New-FreeIPAServiceApp and New-OktaServiceApp, and the
    creation steps of New-EntraServiceApp, for a caller with -ErrorAction SilentlyContinue and no
    try around the call. PowerShell steps over a throw there: the next statement deleted the account
    in use, or wrote a credential record that names no app.

    Pester runs every test inside a try, where a throw is never stepped over. These run in a
    runspace of their own, with the functions the command calls replaced in its own copy of the
    module, because a mock does not reach it. The Authentik bootstrap has its own such tests.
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
            # Off Windows, for the commands that must refuse to save a secret there.
            function script:Get-TestRuntime {
                if (-not $script:OffWindows) { return $script:TestEnvironmentRuntime }
                [PSCustomObject]@{ Platform = 'Linux'; Capability = $script:TestEnvironmentRuntime.Capability }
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
                param($Name)
                $script:Sent.Add("STEP $Name")
                [PSCustomObject]@{
                    Outcome = [PSCustomObject]@{ Name = $Name; Attempted = $true; Success = $true; Result = $null; Errors = @() }
                    ErrorRecord = @()
                }
            }
            function script:Initialize-TestSecretVault { [PSCustomObject]@{ Available = [bool]$script:VaultUsable } }
            function script:Set-TestVaultSecret {
                $script:Sent.Add('VAULT')
                if ($script:Fails -eq 'VAULT') { throw 'the vault refused the secret' }
            }
            function script:New-OktaRsaKeyPair { @{ PublicJwk = @{ kid = 'k' }; PrivateJwk = @{ kid = 'k' } } }
            function script:Set-FreeIPAPassword { }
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
                if ($script:Fails -like 'DELETE *') {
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
                AppArgs = @{ Force = $true }; Fails = 'DELETE /api/v1/apps/old1'; Id = 'DELETE /api/v1/apps/old1 failed'
                Writes = @('POST /api/v1/apps/old1/lifecycle/deactivate', 'DELETE /api/v1/apps/old1')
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

Describe 'Saving a secret off Windows' -Tag 'Unit', 'Public', 'Safety' {

    BeforeAll {
        $script:RunOffWindows = {
            param([string]$Command, [hashtable]$AppArgs)
            $script:Shell.Commands.Clear()
            $script:Shell.Streams.ClearStreams()
            $run = {
                param($Command, $AppArgs)
                & (Get-Module -Name TestEnvironment) {
                    param($Command, $AppArgs)
                    $script:Fails = ''
                    $script:AuthType = ''
                    $script:VaultUsable = $true
                    $script:Sent = [System.Collections.Generic.List[string]]::new()
                    $script:OffWindows = $true
                    try {
                        $secret = ConvertTo-TestSecureString -PlainText 'example-client-value'
                        if ($Command -like 'Connect-*') { $AppArgs['ClientSecret'] = $secret }
                        # No catch: a caller that has none is the one a guard can fail to stop.
                        & $Command @AppArgs -ErrorAction SilentlyContinue
                    } finally {
                        $script:OffWindows = $false
                    }
                } $Command $AppArgs
            }
            $null = $script:Shell.AddScript($run.ToString()).AddArgument($Command).AddArgument($AppArgs).Invoke()
            $script:Shell.Commands.Clear()
            $read = '& (Get-Module -Name TestEnvironment) { $script:Sent }'
            @($script:Shell.AddScript($read).Invoke() | ForEach-Object { "$_" })
        }
        $script:RefusalCount = {
            @($script:Shell.Streams.Error |
                    Where-Object { $_.FullyQualifiedErrorId -like 'TestSecretNotEncryptable*' }).Count
        }
    }

    Context 'Error Handling' {

        It '<Command> <Case> is refused before it changes anything, and goes on with -UseSecretStore' -ForEach @(
            @{ Command = 'New-AuthentikServiceApp'; Case = 'without a vault'; AppArgs = @{ Confirm = $false } }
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

            $refused = @(& $script:RunOffWindows $Command $AppArgs)
            & $script:RefusalCount | Should-Be 1
            @($refused | Where-Object { -not (& $isRead) }) | Should-BeCollection -Count 0
            if ($NoRequest) { $refused | Should-BeCollection -Count 0 }

            $vaultArgs = $AppArgs.Clone()
            $vaultArgs['UseSecretStore'] = $true
            $sent = @(& $script:RunOffWindows $Command $vaultArgs)
            & $script:RefusalCount | Should-Be 0
            @($sent | Where-Object { -not (& $isRead) }).Count | Should-BeGreaterThan 0
        }
    }
}
