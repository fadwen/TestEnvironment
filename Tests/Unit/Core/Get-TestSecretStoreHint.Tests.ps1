#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A message about a stored credential ends with the command that writes it again. Off Windows that
    command is refused without -UseSecretStore, so the message has to name the switch there, and on
    Windows it must not ask for a vault nobody needs.
#>

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # One case calls a connect in the module the whole run shares; AfterAll puts its connection back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Get-TestSecretStoreHint' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'gives nothing on Windows' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }

                Get-TestSecretStoreHint | Should-Be ''
            }
        }

        It 'names the switch on <Platform>, as a sentence to put behind another' -ForEach @(
            @{ Platform = 'Linux' }
            @{ Platform = 'macOS' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Platform = $Platform } {
                param($Platform)
                $runtime = [PSCustomObject]@{ Platform = $Platform }
                Mock Get-TestRuntime { $runtime }

                Get-TestSecretStoreHint |
                    Should-BeLikeString ' Add -UseSecretStore to the command that saves the secret, *.'
            }
        }
    }

    Context 'Error Handling' {

        BeforeAll {
            # Runs the reader and returns the one message it gives, as an error or as a warning.
            $script:ReadMessage = {
                param([scriptblock]$Call, [string]$Platform, [string]$Folder)
                InModuleScope TestEnvironment -Parameters @{ Call = $Call; Platform = $Platform; Folder = $Folder } {
                    param($Call, $Platform, $Folder)
                    $runtime = [PSCustomObject]@{ Platform = $Platform }
                    Mock Get-TestRuntime { $runtime }
                    Mock Get-TestCredentialRoot { $Folder }
                    # The case was written in the test file. Bound to the module, it finds the
                    # private functions and its mocks land there.
                    $bound = (Get-Module -Name TestEnvironment).NewBoundScriptBlock($Call)
                    $output = try { & $bound $Folder 3>&1 } catch { $_ }
                    @($output | Where-Object {
                            $_ -is [System.Management.Automation.ErrorRecord] -or
                            $_ -is [System.Management.Automation.WarningRecord]
                        } | ForEach-Object { "$_" })
                }
            }
        }

        It 'has the message for <Case> name the switch off Windows and not on it' -ForEach @(
            @{
                Case = 'a PingOne secret file that cannot be read'
                Call = {
                    param($Folder)
                    $legacyPath = Join-Path -Path $Folder -ChildPath 'broken.secret'
                    [System.IO.File]::WriteAllText($legacyPath, 'not a protected secret')
                    Import-PingOneCredential -Path (Join-Path -Path $Folder -ChildPath 'none.json') -LegacyPath $legacyPath
                }
            }
            @{
                Case = 'a PingOne secret file that an earlier version wrote'
                Call = {
                    param($Folder)
                    $legacyPath = Join-Path -Path $Folder -ChildPath 'older.secret'
                    $older = ConvertTo-TestSecureString -PlainText 'older-worker-value'
                    [System.IO.File]::WriteAllText($legacyPath, (ConvertFrom-SecureString -SecureString $older))
                    Import-PingOneCredential -Path (Join-Path -Path $Folder -ChildPath 'none.json') -LegacyPath $legacyPath
                }
            }
            @{
                Case = 'a PingOne secret stored for another client'
                Call = {
                    param($Folder)
                    $stored = [PSCustomObject]@{ ClientId = 'other'; Path = $Folder }
                    Mock Import-PingOneCredential { $stored }
                    $connectArgs = @{
                        EnvironmentId = '11111111-1111-1111-1111-111111111111'
                        ClientId = '22222222-2222-2222-2222-222222222222'
                        UseStoredSecret = $true
                    }
                    Connect-PingOneEnvironment @connectArgs
                }
            }
            @{
                Case = 'an Okta record that holds its key unencrypted'
                Call = {
                    param($Folder)
                    $path = Join-Path -Path $Folder -ChildPath 'version1.json'
                    $record = @{
                        orgUrl = 'https://lab.example.com'; clientId = 'c1'; appId = 'a1'; label = 'Lab'
                        scopes = @('okta.users.manage'); privateJwk = @{ kid = 'k' }
                    }
                    [System.IO.File]::WriteAllText($path, ($record | ConvertTo-Json -Depth 5))
                    Import-OktaAppCredential -Path $path
                }
            }
            @{
                Case = 'no Okta record'
                Call = {
                    param($Folder)
                    Import-OktaAppCredential -Path (Join-Path -Path $Folder -ChildPath 'none.json')
                }
            }
            @{
                Case = 'an Okta key without its private half'
                Call = {
                    $publicJwk = [PSCustomObject]@{ n = 'x'; e = 'AQAB'; d = '' }
                    New-OktaClientAssertion -PrivateJwk $publicJwk -ClientId 'c1' -Audience 'https://lab.example.com'
                }
            }
            @{
                Case = 'no Authentik record'
                Call = {
                    param($Folder)
                    Import-AuthentikCredential -Path (Join-Path -Path $Folder -ChildPath 'none.json')
                }
            }
            @{
                Case = 'a FreeIPA record without its password'
                Call = {
                    param($Folder)
                    $path = Join-Path -Path $Folder -ChildPath 'nopassword.json'
                    $record = @{ baseUrl = 'https://ipa.example.com'; username = 'zz-test-automation'; protection = 'None' }
                    [System.IO.File]::WriteAllText($path, ($record | ConvertTo-Json))
                    Import-FreeIPACredential -Path $path
                }
            }
            @{
                Case = 'no OneLogin record'
                Call = {
                    param($Folder)
                    Import-OneLoginCredential -Path (Join-Path -Path $Folder -ChildPath 'none.json')
                }
            }
            @{
                Case = 'a OneLogin app record without its secret'
                Call = {
                    param($Folder)
                    $path = Join-Path -Path $Folder -ChildPath 'app.json'
                    $record = @{ appId = 7; clientId = 'c1'; protection = 'DPAPI' }
                    [System.IO.File]::WriteAllText($path, ($record | ConvertTo-Json))
                    $listed = [PSCustomObject]@{
                        Path = $path
                        Subdomain = 'lab'
                        AppId = 7
                        AppKey = 'portal'
                        AppName = 'Portal'
                        ClientId = 'c1'
                        Protection = 'DPAPI'
                    }
                    Mock Get-OneLoginAppSecretRecord { $listed }
                    Get-OneLoginAppCredential -Subdomain 'lab'
                }
            }
            @{
                Case = 'no Authentik record to show the status of'
                Call = {
                    param($Folder)
                    $recordPath = Join-Path -Path $Folder -ChildPath 'none.json'
                    Mock Get-AuthentikCredentialPath { $recordPath }
                    Get-AuthentikServiceApp -BaseUrl 'https://auth.example.com'
                }
            }
            @{
                Case = 'no Entra record to connect with'
                Call = {
                    param($Folder)
                    $recordPath = Join-Path -Path $Folder -ChildPath 'none.json'
                    Mock Get-TestCredentialPath { $recordPath }
                    Get-EntraStoredCredential -TenantId 'tenant1'
                }
            }
            @{
                Case = 'an Entra key whose vault cannot be read'
                Call = {
                    param($Folder)
                    $recordPath = Join-Path -Path $Folder -ChildPath 'vault.json'
                    $record = @{
                        clientId = 'c1'; keyProtection = 'SecretStore'; vaultName = 'Lab'; secretName = 's1'
                    }
                    [System.IO.File]::WriteAllText($recordPath, ($record | ConvertTo-Json))
                    Mock Get-TestCredentialPath { $recordPath }
                    # SecretManagement is not installed.
                    Mock Get-Module { & (Get-Command -Name Get-Module -CommandType Cmdlet) @PesterBoundParameters }
                    Mock Get-Module { } -ParameterFilter { $ListAvailable }
                    Get-EntraStoredCredential -TenantId 'tenant1'
                }
            }
            @{
                Case = 'no Entra record to show the status of'
                Call = {
                    param($Folder)
                    $recordPath = Join-Path -Path $Folder -ChildPath 'none.json'
                    Mock Get-TestCredentialPath { $recordPath }
                    Get-EntraServiceApp -TenantId 'tenant1'
                }
            }
            @{
                Case = 'no FreeIPA record to show the status of'
                Call = {
                    param($Folder)
                    $recordPath = Join-Path -Path $Folder -ChildPath 'none.json'
                    Mock Get-FreeIPACredentialPath { $recordPath }
                    Get-FreeIPAServiceApp -BaseUrl 'https://ipa.example.com'
                }
            }
        ) {
            $folder = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $folder -ItemType Directory

            $elsewhere = @(& $script:ReadMessage $Call 'Linux' $folder)
            $onWindows = @(& $script:ReadMessage $Call 'Windows' $folder)

            $elsewhere | Should-BeCollection -Count 1
            $elsewhere[0] | Should-BeLikeString '*. Add -UseSecretStore to the command that saves the secret, *'
            $onWindows | Should-BeCollection -Count 1
            $onWindows[0] | Should-NotBeLikeString '*-UseSecretStore*'
            # The same advice on both, apart from the sentence about the switch.
            $elsewhere[0].StartsWith($onWindows[0].TrimEnd('.')) | Should-BeTrue
        }
    }
}
