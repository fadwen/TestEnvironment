#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    -VaultPassword is the only way to open a SecretStore whose password is not one of the module's
    defaults, and it passes through up to four commands before it reaches the store. A link that drops
    it fails nothing by itself: the defaults are tried, the store stays locked, and the user is told
    that the password they gave is needed. Every link is therefore judged on its own, by the same
    SecureString arriving at the next command.

    The links that a command reaches only after it has created something are in that command's own
    suite, next to the mocks they need; the last test here names them. The Active Directory commands
    keep their passwords through functions of their own and are covered in their own suites.
#>

BeforeDiscovery {
    $writerArgs = @{ UseSecretStore = $true; VaultName = 'LabVault'; Confirm = $false }
    $authentik = 'https://auth.example.com'
    $freeIPA = 'https://ipa.example.com'
    $tenant = '11111111-1111-1111-1111-111111111111'
    $writer = 'Export-TestCredentialRecord'
    $reader = 'Import-TestCredentialRecord'
    $vault = 'Initialize-TestSecretVault'

    # Secret names the parameter that takes the secret itself, which the test fills in.
    $writers = @(
        @{
            Command = 'Export-TestCredentialRecord'
            Next = $vault
            Secret = 'Secret'
            Arguments = $writerArgs + @{ Record = @{ a = 1 }; SecretField = 'f'; SecretName = 'n' }
        }
        @{
            Command = 'Export-AuthentikCredential'
            Next = $writer
            Secret = 'Token'
            Arguments = $writerArgs + @{ BaseUrl = $authentik; Username = 'u'; UserPk = 1 }
        }
        @{
            Command = 'Export-FreeIPACredential'
            Next = $writer
            Secret = 'Password'
            Arguments = $writerArgs + @{ BaseUrl = $freeIPA; Username = 'u' }
        }
        @{
            Command = 'Export-PingOneCredential'
            Next = $writer
            Secret = 'ClientSecret'
            Arguments = $writerArgs + @{ EnvironmentId = $tenant; ClientId = 'c' }
        }
        @{
            Command = 'Export-OneLoginCredential'
            Next = $writer
            Secret = 'ClientSecret'
            Arguments = $writerArgs + @{ Subdomain = 'contoso'; ClientId = 'c' }
        }
        @{
            Command = 'Export-OneLoginAppSecret'
            Next = $writer
            Secret = 'ClientSecret'
            Arguments = $writerArgs + @{
                Subdomain = 'contoso'; AppId = '1'; AppKey = 'k'; AppName = 'n'; ClientId = 'c'
            }
        }
        @{
            Command = 'Export-OktaAppCredential'
            Next = $writer
            Secret = $null
            Arguments = $writerArgs + @{
                OrgUrl = 'https://okta.example.com'
                ClientId = 'c'
                AppId = 'a'
                Label = 'l'
                Scopes = 's'
                PrivateJwk = @{ kty = 'RSA' }
            }
        }
    )

    $readers = @(
        @{
            Command = 'Import-TestCredentialRecord'
            Next = 'Get-TestVaultSecret'
            Calls = 1
            Arguments = @{ SecretField = 'f'; MissingRecordMessage = 'm'; RewriteHint = 'h' }
        }
        @{ Command = 'Import-AuthentikCredential'; Next = $reader; Calls = 1; Arguments = @{} }
        @{ Command = 'Import-FreeIPACredential'; Next = $reader; Calls = 1; Arguments = @{} }
        @{ Command = 'Import-PingOneCredential'; Next = $reader; Calls = 1; Arguments = @{} }
        @{ Command = 'Import-OneLoginCredential'; Next = $reader; Calls = 1; Arguments = @{} }
        @{ Command = 'Import-OktaAppCredential'; Next = $reader; Calls = 1; Arguments = @{} }
        @{
            Command = 'Get-OneLoginAppCredential'
            Next = $reader
            Calls = 1
            Arguments = @{ Subdomain = 'contoso' }
        }
        @{
            Command = 'Connect-AuthentikEnvironment'
            Next = 'Import-AuthentikCredential'
            Calls = 1
            Arguments = @{ BaseUrl = $authentik; ServiceAccount = $true }
        }
        @{
            Command = 'Get-AuthentikAccessToken'
            Next = 'Import-AuthentikCredential'
            Calls = 1
            Arguments = @{ BaseUrl = $authentik }
        }
        @{
            Command = 'Get-AuthentikServiceApp'
            Next = 'Import-AuthentikCredential'
            Calls = 1
            Arguments = @{ BaseUrl = $authentik }
        }
        @{
            Command = 'Connect-FreeIPAEnvironment'
            Next = 'Import-FreeIPACredential'
            Calls = 1
            Arguments = @{ BaseUrl = $freeIPA; ServiceAccount = $true }
        }
        @{
            Command = 'Get-FreeIPAServiceApp'
            Next = 'Import-FreeIPACredential'
            Calls = 1
            Arguments = @{ BaseUrl = $freeIPA }
        }
        @{
            Command = 'Connect-OneLoginEnvironment'
            Next = 'Import-OneLoginCredential'
            Calls = 1
            Arguments = @{ Subdomain = 'contoso'; UseStoredSecret = $true }
        }
        @{
            Command = 'Connect-PingOneEnvironment'
            Next = 'Import-PingOneCredential'
            Calls = 1
            Arguments = @{ EnvironmentId = $tenant; ClientId = $tenant; UseStoredSecret = $true }
        }
        @{
            Command = 'Get-OktaAccessToken'
            Next = 'Import-OktaAppCredential'
            Calls = 1
            Arguments = @{ CredentialPath = 'x' }
        }
        @{
            Command = 'Get-OktaServiceApp'
            Next = 'Import-OktaAppCredential'
            Calls = 1
            Arguments = @{ CredentialPath = 'x' }
        }
        @{
            Command = 'Connect-EntraEnvironment'
            Next = 'Get-EntraStoredCredential'
            Calls = 1
            Arguments = @{ TenantId = $tenant; UseSecretStore = $true }
        }
        @{
            Command = 'Get-EntraServiceApp'
            Next = 'Get-EntraStoredCredential'
            Calls = 1
            Arguments = @{ TenantId = $tenant }
        }
        # The certificate and its password are two secrets.
        @{
            Command = 'Get-EntraStoredCredential'
            Next = 'Get-TestVaultSecret'
            Calls = 2
            Arguments = @{ TenantId = $tenant }
        }
    )

    $bootstraps = @(
        @{ Command = 'New-AuthentikServiceApp' }
        @{ Command = 'New-EntraServiceApp' }
        @{ Command = 'New-FreeIPAServiceApp' }
        @{ Command = 'New-OktaServiceApp' }
    )

    $script:Completeness = @(
        @{ Covered = @(@($writers) + @($readers) + @($bootstraps) | ForEach-Object { $_.Command }) }
    )
}

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'The vault password' -Tag 'Unit', 'Private', 'Security' {

    BeforeEach {
        # A record that says its secret is in a vault, in the fields of every reader that looks at one
        # before it hands the path on.
        $recordPath = Join-Path -Path $TestDrive -ChildPath 'record.json'
        $record = @{
            protection = 'SecretStore'
            keyProtection = 'SecretStore'
            vaultName = 'LabVault'
            secretName = 'example'
            clientId = 'example'
        }
        Set-Content -LiteralPath $recordPath -Value ($record | ConvertTo-Json) -Encoding ascii

        InModuleScope TestEnvironment -Parameters @{ RecordPath = $recordPath } {
            param($RecordPath)
            $script:LinkRecordPath = $RecordPath
            $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
            foreach ($name in 'Entra', 'Okta', 'Authentik', 'FreeIPA', 'PingOne', 'OneLogin') {
                Set-Variable -Name "${name}Connection" -Scope Script -Value $null
            }
            Mock Get-TestCredentialPath { $script:LinkRecordPath }
            Mock Get-AuthentikCredentialPath { $script:LinkRecordPath }
            Mock Get-FreeIPACredentialPath { $script:LinkRecordPath }
            Mock Get-PingOneCredentialPath { $script:LinkRecordPath }
            Mock Get-OneLoginCredentialPath { $script:LinkRecordPath }
            Mock Get-OneLoginAppSecretPath { $script:LinkRecordPath }
            Mock Get-OneLoginAppSecretRecord { [PSCustomObject]@{ Path = $script:LinkRecordPath; AppKey = 'k' } }
            Mock Invoke-TestWebRequest { throw 'A unit test attempted a real HTTP request.' }
        }
    }

    Context 'Core Functionality' {

        It 'goes from <Command> to <Next>, with the vault that was asked for' -ForEach $writers {
            InModuleScope TestEnvironment -Parameters @{
                Command = $Command
                Next = $Next
                Secret = $Secret
                Arguments = $Arguments
            } {
                param($Command, $Next, $Secret, $Arguments)
                # The next command ends the call, so nothing after the link has to be set up.
                Mock $Next { throw 'The link was reached.' }
                $linkArgs = $Arguments.Clone()
                $linkArgs['VaultPassword'] = $script:OwnPassword
                if ($Secret) { $linkArgs[$Secret] = ConvertTo-TestSecureString -PlainText 'example-value' }
                if ((Get-Command -Name $Command).Parameters.ContainsKey('Path')) {
                    $linkArgs['Path'] = $script:LinkRecordPath
                }

                { & $Command @linkArgs } | Should-Throw -ExceptionMessage 'The link was reached.'

                $script:NextTakesSwitch = (Get-Command -Name $Next).Parameters.ContainsKey('UseSecretStore')
                Should-Invoke $Next -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword) -and
                    $VaultName -eq 'LabVault' -and (-not $script:NextTakesSwitch -or $UseSecretStore)
                }
            }
        }

        It 'goes from <Command> to <Next>' -ForEach $readers {
            InModuleScope TestEnvironment -Parameters @{
                Command = $Command
                Next = $Next
                Calls = $Calls
                Arguments = $Arguments
            } {
                param($Command, $Next, $Calls, $Arguments)
                # Where one call is the link, it ends the command. Where two are, both have to run.
                $script:EndsCommand = $Calls -eq 1
                Mock $Next { if ($script:EndsCommand) { throw 'The link was reached.' } }
                $linkArgs = $Arguments.Clone()
                $linkArgs['VaultPassword'] = $script:OwnPassword
                if ((Get-Command -Name $Command).Parameters.ContainsKey('Path')) {
                    $linkArgs['Path'] = $script:LinkRecordPath
                }

                try {
                    $null = & $Command @linkArgs
                } catch {
                    # Most commands end here, and Get-EntraServiceApp reports a key it cannot read
                    # instead. What counts is what the next command was given.
                    Write-Debug "$Command ended: $($_.Exception.Message)"
                }

                Should-Invoke $Next -Times $Calls -Exactly
                Should-Invoke $Next -Times $Calls -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'goes from <Command> to the vault, before anything is created' -ForEach $bootstraps {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                param($Command)
                Mock Initialize-TestSecretVault { throw 'The link was reached.' }
                $connection = @{
                    BaseUrl = 'https://lab.example.com'
                    OrgUrl = 'https://lab.example.com'
                    AuthType = 'SSWS'
                    TenantId = '11111111-1111-1111-1111-111111111111'
                    TenantName = 'Example'
                    Prefix = 'ZZ-TEST-'
                }
                foreach ($name in 'Entra', 'Okta', 'Authentik', 'FreeIPA') {
                    Set-Variable -Name "${name}Connection" -Scope Script -Value $connection
                }
                Mock Invoke-AuthentikRequest { }
                Mock Invoke-EntraRequest { }
                Mock Invoke-FreeIPARequest { }
                Mock Invoke-OktaRequest { }
                $linkArgs = @{
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    VaultPassword = $script:OwnPassword
                    Confirm = $false
                    WarningAction = 'SilentlyContinue'
                }

                $bootstrap = Get-Command -Name $Command
                { & $bootstrap @linkArgs } | Should-Throw -ExceptionMessage '*The link was reached.*'

                Should-Invoke Initialize-TestSecretVault -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'LabVault' -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'has a test for every command that takes it' -ForEach $script:Completeness {
            # A command added with the parameter is named here until its links are tested.
            $elsewhere = @(
                # Where the password arrives. Each has a suite of its own.
                'Get-TestVaultSecret', 'Initialize-TestSecretVault', 'Unlock-TestSecretStore'
                # Seeds, whose suites check what they hand to the step that stores a secret.
                'New-OktaEnvironment', 'New-OneLoginApp', 'New-OneLoginEnvironment'
            )
            $takers = InModuleScope TestEnvironment {
                Get-ChildItem -Path 'function:' | Where-Object {
                    $_.Module.Name -eq 'TestEnvironment' -and $_.Parameters -and
                    $_.Parameters.ContainsKey('VaultPassword')
                } | ForEach-Object { $_.Name }
            }
            $takers = @($takers | Where-Object { $_ -notlike '*-AD*' })

            $takers.Count | Should-BeGreaterThan 20
            @($takers | Where-Object { $Covered -notcontains $_ -and $elsewhere -notcontains $_ }) -join ', ' |
                Should-Be ''
        }
    }
}
