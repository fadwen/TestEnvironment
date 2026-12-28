#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    -VaultPassword is the only way to open a SecretStore whose password is not one of the module's
    defaults, and it passes through up to four commands before it reaches the store. A link that drops
    it fails nothing by itself: the defaults are tried, the store stays locked, and the user is told
    that the password they gave is needed. Every link is therefore judged on its own, by the same
    SecureString arriving at the next command.

    The links that a command reaches only after other work are in that command's own suite, next to the
    mocks they need. $elsewhere lists them, and the last tests here compare every link with the places
    in the source where a command hands the password on.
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
            Arguments = $writerArgs + @{
                Record = @{ a = 1 }
                ServiceField = 'a'
                SecretField = 'f'
                SecretName = 'n'
            }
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
        # These two delete what a record points to.
        @{
            Command = 'Remove-TestCredentialRecord'
            Next = 'Remove-TestVaultSecret'
            Calls = 1
            Arguments = @{ Confirm = $false }
        }
        @{
            Command = 'Remove-OneLoginAppSecret'
            Next = 'Remove-TestCredentialRecord'
            Calls = 1
            Arguments = @{ Record = [PSCustomObject]@{ Path = 'x'; AppId = '1'; AppName = 'n' }; Confirm = $false }
        }
    )

    $bootstraps = @(
        @{ Command = 'New-AuthentikServiceApp' }
        @{ Command = 'New-EntraServiceApp' }
        @{ Command = 'New-FreeIPAServiceApp' }
        @{ Command = 'New-OktaServiceApp' }
    )

    # Parameter names what the next command calls the password.
    $script:Elsewhere = @(
        @{ Command = 'Get-TestVaultSecret'; Next = 'Unlock-TestSecretStore'; Suite = 'Core/Get-TestVaultSecret' }
        @{
            Command = 'Initialize-TestSecretVault'
            Next = 'Unlock-TestSecretStore'
            Suite = 'Core/Initialize-TestSecretVault'
        }
        @{
            Command = 'Initialize-TestSecretVault'
            Next = 'Set-SecretStoreConfiguration'
            Parameter = 'Password'
            Suite = 'Core/Initialize-TestSecretVault'
        }
        @{
            Command = 'New-AuthentikServiceApp'
            Next = 'Export-AuthentikCredential'
            Suite = 'Providers/Authentik/New-AuthentikServiceApp'
        }
        @{
            Command = 'New-EntraServiceApp'
            Next = 'Remove-TestVaultSecret'
            Suite = 'Providers/Entra/New-EntraServiceApp'
        }
        @{
            Command = 'Repair-TestEnvironment'
            Next = 'New-ADEnvironment'
            Suite = 'Public/Repair-TestEnvironment'
        }
        @{
            Command = 'New-FreeIPAServiceApp'
            Next = 'Export-FreeIPACredential'
            Suite = 'Providers/FreeIPA/New-FreeIPAServiceApp'
        }
        @{
            Command = 'Connect-FreeIPAEnvironment'
            Next = 'Export-FreeIPACredential'
            Suite = 'Providers/FreeIPA/Connect-FreeIPAEnvironment'
        }
        @{
            Command = 'New-OktaServiceApp'
            Next = 'Export-OktaAppCredential'
            Suite = 'Providers/Okta/New-OktaServiceApp'
        }
        @{
            Command = 'New-OktaEnvironment'
            Next = 'New-OktaServiceApp'
            Suite = 'Providers/Okta/New-OktaEnvironment'
        }
        @{
            Command = 'Connect-OneLoginEnvironment'
            Next = 'Export-OneLoginCredential'
            Suite = 'Providers/OneLogin/Connect-OneLoginEnvironment'
        }
        @{
            Command = 'New-OneLoginApp'
            Next = 'Export-OneLoginAppSecret'
            Suite = 'Providers/OneLogin/OneLoginAppSecret'
        }
        @{
            Command = 'New-OneLoginEnvironment'
            Next = 'New-OneLoginApp'
            Suite = 'Providers/OneLogin/OneLoginAppSecret'
        }
        @{
            Command = 'Connect-PingOneEnvironment'
            Next = 'Export-PingOneCredential'
            Suite = 'Providers/PingOne/Connect-PingOneEnvironment'
        }
        @{
            Command = 'Remove-TestVaultSecret'
            Next = 'Unlock-TestSecretStore'
            Suite = 'Core/Remove-TestVaultSecret'
        }
        @{
            Command = 'Remove-AuthentikEnvironment'
            Next = 'Remove-TestCredentialRecord'
            Suite = 'Providers/Authentik/Remove-AuthentikEnvironment'
        }
        @{
            Command = 'Remove-FreeIPAEnvironment'
            Next = 'Remove-TestCredentialRecord'
            Suite = 'Providers/FreeIPA/Remove-FreeIPAEnvironment'
        }
        @{
            Command = 'Remove-OktaEnvironment'
            Next = 'Remove-TestCredentialRecord'
            Suite = 'Providers/Okta/Remove-OktaEnvironment'
        }
        @{
            Command = 'Remove-OneLoginEnvironment'
            Next = 'Remove-OneLoginAppSecret'
            Suite = 'Providers/OneLogin/OneLoginAppSecret'
        }
        @{
            Command = 'New-ADEnvironment'
            Next = 'New-ADTestServiceAccount'
            Suite = 'Providers/AD/New-ADEnvironment'
        }
        @{
            Command = 'New-ADTestServiceAccount'
            Next = 'Save-ADTestServiceAccountPassword'
            Suite = 'Providers/AD/New-ADTestServiceAccount'
        }
        @{
            Command = 'Save-ADTestServiceAccountPassword'
            Next = 'Invoke-ADTestSecretStoreOrchestration'
            Suite = 'Providers/AD/Save-ADTestServiceAccountPassword'
        }
        @{
            Command = 'Invoke-ADTestSecretStoreOrchestration'
            Next = 'New-ADTestSecretVault'
            Suite = 'Providers/AD/Invoke-ADTestSecretStoreOrchestration'
        }
        @{
            Command = 'New-ADTestSecretVault'
            Next = 'Reset-SecretStore'
            Parameter = 'Password'
            Suite = 'Providers/AD/New-ADTestSecretVault'
        }
        @{
            Command = 'New-ADTestSecretVault'
            Next = 'Unlock-TestSecretStore'
            Suite = 'Providers/AD/New-ADTestSecretVault'
        }
        @{
            Command = 'Get-ADTestVaultSecretInfo'
            Next = 'Unlock-TestSecretStore'
            Suite = 'Providers/AD/Get-ADTestVaultSecretInfo'
        }
        @{
            Command = 'Remove-ADEnvironment'
            Next = 'Remove-ADTestSecretVault'
            Suite = 'Providers/AD/Remove-ADEnvironment'
        }
        @{
            Command = 'Remove-TestReplacedSecret'
            Next = 'Remove-TestVaultSecret'
            Suite = 'Core/Remove-TestReplacedSecret'
        }
        # Through Remove-TestReplacedSecret, which runs for real in its suite, as it does in that of
        # New-EntraServiceApp above.
        @{
            Command = 'Export-TestCredentialRecord'
            Next = 'Remove-TestVaultSecret'
            Suite = 'Core/Export-TestCredentialRecord'
        }
        # These two reach the store through Get-ADTestVaultSecretInfo, which runs for real in their suites.
        @{
            Command = 'Get-ADTestPasswordFromVault'
            Next = 'Unlock-TestSecretStore'
            Suite = 'Providers/AD/Get-ADTestPasswordFromVault'
        }
        @{
            Command = 'Remove-ADTestSecretVault'
            Next = 'Unlock-TestSecretStore'
            Suite = 'Providers/AD/Remove-ADTestSecretVault'
        }
    )
    foreach ($link in $script:Elsewhere) {
        if (-not $link.ContainsKey('Parameter')) { $link['Parameter'] = 'VaultPassword' }
    }

    $testedPlaces = @{}
    foreach ($link in @($writers) + @($readers) + @($bootstraps) + @($script:Elsewhere)) {
        $places = if ($link.ContainsKey('Calls')) { $link['Calls'] } else { 1 }
        $testedPlaces[$link['Command']] = [int]$testedPlaces[$link['Command']] + $places
    }
    $script:Completeness = @(@{ TestedPlaces = $testedPlaces })
}

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    # The tables name a SecretStore command, and the mocks take their names from the tables. Where
    # SecretStore is not installed, a stub has to exist before such a name can be mocked.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Stubs/Add-ADTestStubPath.ps1')
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:UnitRoot = Join-Path -Path $moduleRoot -ChildPath 'Tests/Unit'
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'EndsCommand', 'LinkRecordPath', 'NextTakesSwitch', 'OwnPassword'
        )
    }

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

                $linkArgs['WarningAction'] = 'SilentlyContinue'
                $linkArgs['WarningVariable'] = 'linkWarnings'
                $linkWarnings = @()
                try {
                    $null = & $Command @linkArgs
                } catch {
                    # Most commands end here, and Get-EntraServiceApp warns of a key it cannot read
                    # instead. What counts is what the next command was given.
                    Write-Debug "$Command ended: $($_.Exception.Message)"
                }
                $expected = @(if ($Command -eq 'Get-EntraServiceApp') { '*private key*The link was reached.' })
                @($linkWarnings).Count | Should-Be $expected.Count
                if ($expected) { "$($linkWarnings[0])" | Should-BeLikeString $expected[0] }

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
                Mock Get-TestCredentialRoot { 'TestDrive:/.testenvironment' }
                $connection = @{
                    BaseUrl = 'https://lab.example.com'
                    OrgUrl = 'https://lab.example.com'
                    AuthType = 'ApiToken'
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
                # The record of this suite names no account; ServiceAppRecord.Tests.ps1 tests the check.
                Mock Assert-TestCredentialRecordFree { }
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

        It 'has a test for each place where a command hands it on' -ForEach $script:Completeness {
            $handedOn = InModuleScope TestEnvironment {
                $isUse = {
                    param($Node)
                    # A test of whether there is a password hands it to nobody.
                    $Node -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $Node.VariablePath.UserPath -eq 'VaultPassword' -and
                    $Node.Parent -isnot [System.Management.Automation.Language.ParameterAst] -and
                    $Node.Parent -isnot [System.Management.Automation.Language.UnaryExpressionAst] -and
                    $Node.Parent.Parent.Parent -isnot [System.Management.Automation.Language.IfStatementAst]
                }
                foreach ($function in Get-ChildItem -Path 'function:') {
                    if ($function.Module.Name -ne 'TestEnvironment' -or -not $function.Parameters) { continue }
                    if (-not $function.Parameters.ContainsKey('VaultPassword')) { continue }
                    [PSCustomObject]@{
                        Name = $function.Name
                        Places = @($function.ScriptBlock.Ast.FindAll($isUse, $true)).Count
                    }
                }
            }
            # The last command offers the password to the store itself, which its own suite checks.
            $handedOn = @($handedOn | Where-Object { $_.Name -ne 'Unlock-TestSecretStore' })

            $handedOn.Count | Should-BeGreaterThan 40
            # A command, or a place in one, that was added is named here until it has a test, and so is
            # a row whose place is gone. A command that takes the password and has no place drops it.
            $different = foreach ($command in $handedOn) {
                $count = if ($TestedPlaces.ContainsKey($command.Name)) { $TestedPlaces[$command.Name] } else { 0 }
                if ($command.Places -eq 0 -or $count -ne $command.Places) { "$($command.Name): $($command.Places) places, $count tested" }
            }
            @($different) -join '; ' | Should-Be ''
            @($TestedPlaces.Keys | Where-Object { $handedOn.Name -notcontains $_ }) -join ', ' | Should-Be ''
        }

        It 'goes from <Command> to <Next> in a test of <Suite>' -ForEach $script:Elsewhere {
            # The link is tested there because the command reaches it only after other work. This
            # fails when that test is removed or no longer asks for the same password.
            $suitePath = Join-Path -Path $script:UnitRoot -ChildPath "$Suite.Tests.ps1"
            $tokens = $null
            $parseErrors = $null
            $tree = [System.Management.Automation.Language.Parser]::ParseFile(
                $suitePath, [ref]$tokens, [ref]$parseErrors)
            $script:Asserted = "Should-Invoke (-CommandName )?$Next "
            $script:SamePassword = [regex]::Escape("ReferenceEquals(`$$Parameter, `$script:")

            $checks = @($tree.FindAll({
                        param($Node)
                        $Node -is [System.Management.Automation.Language.CommandAst] -and
                        $Node.Extent.Text -match $script:Asserted -and
                        $Node.Extent.Text -match $script:SamePassword
                    }, $true))

            $checks.Count | Should-BeGreaterThan 0
        }
    }
}
