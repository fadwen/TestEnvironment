#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # SecretManagement is absent on the CI runner, which leaves Pester with no command to mock.
    # See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-ADTestPasswordFromVault' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The command checks that SecretManagement is installed and imports it. Neither may
            # depend on what the machine running the tests has.
            Mock Get-Module -ParameterFilter { $ListAvailable } -MockWith {
                [PSCustomObject]@{ Name = 'Microsoft.PowerShell.SecretManagement' }
            }
            Mock Import-Module { }
            Mock Get-SecretInfo { }
            Mock Get-Secret { }
        }
    }

    Context 'Error Handling' {

        It 'names the commands that fill the vault when the vault is missing' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault { }

                $failure = { Get-ADTestPasswordFromVault -ServiceAccountName 'svc-app1' -VaultName 'Lab' } |
                    Should-Throw -ExceptionMessage "*SecretStore vault 'Lab' not found*"

                $message = $failure.Exception.Message
                $message | Should-BeLikeString '*New-ADTestServiceAccount -UseSecretStore*'
                $message | Should-BeLikeString (
                    '*New-TestEnvironment -UseSecretStore after Connect-TestEnvironment -Provider AD*')
                # Most readers have the accounts already, and the named commands then store nothing.
                $message | Should-BeLikeString '*accounts that already exist stores nothing*'
                $message | Should-BeLikeString '*Remove-TestEnvironment*'
                # A private function that writes the plain-text file and never touches a vault.
                $message | Should-NotBeLikeString '*Export-ADTestPasswordDocumentation*'
                Should-Invoke Get-SecretInfo -Times 0 -Exactly
                Should-Invoke Get-Secret -Times 0 -Exactly
            }
        }

        It 'says SecretManagement did not load, and not that the vault is missing' {
            InModuleScope TestEnvironment {
                # A module that is installed and does not load reports it as a non-terminating
                # error, and leaves no Get-SecretVault for the lookup to find.
                Mock Import-Module {
                    Write-Error -Message 'The module could not be loaded.' -ErrorId 'ModuleBroken'
                }
                Mock Get-TestSecretVault { }

                $caught = $null
                try {
                    $readArgs = @{ ServiceAccountName = 'svc-app1'; VaultName = 'Lab'; ErrorAction = 'Continue' }
                    $null = Get-ADTestPasswordFromVault @readArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-BeLikeString '*could not be loaded*'
                $caught.Exception.Message | Should-NotBeLikeString '*not found*'
                Should-Invoke Get-TestSecretVault -Times 0 -Exactly
            }
        }

        It 'says a vault lookup that failed failed, and not that the vault is missing' {
            InModuleScope TestEnvironment {
                # Not the error a vault that is not registered gives: the store could not be read.
                Mock Get-SecretVault {
                    Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                }

                $caught = $null
                try {
                    $readArgs = @{ ServiceAccountName = 'svc-app1'; VaultName = 'Lab'; ErrorAction = 'Continue' }
                    $null = Get-ADTestPasswordFromVault @readArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message |
                    Should-BeLikeString "*Could not look up SecretStore vault 'Lab'*could not be read*"
                $caught.Exception.Message | Should-NotBeLikeString '*not found*'
                Should-Invoke Get-SecretInfo -Times 0 -Exactly
            }
        }

        It 'says a secret lookup that failed failed, and not that there is no secret, for <Case>' -ForEach @(
            @{ Case = 'a service account'; Arguments = @{ ServiceAccountName = 'svc-app1' } }
            @{ Case = 'a secret name'; Arguments = @{ SecretName = 'svc-app1-20261210' } }
            @{ Case = 'the list'; Arguments = @{ ListSecrets = $true } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Arguments = $Arguments } {
                param($Arguments)

                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
                # A non-terminating error, as the store gives one: only -ErrorAction Stop on the
                # call makes it end the lookup, and without it the command read no secret.
                Mock Get-SecretInfo {
                    Write-Error -Message 'Store file integrity check failed.' -ErrorId 'StoreUnreadable'
                }

                $caught = $null
                $output = $null
                try {
                    $output = @(Get-ADTestPasswordFromVault @Arguments -VaultName 'Lab' -ErrorAction Continue)
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-BeLikeString '*integrity check failed*'
                $caught.Exception.Message | Should-NotBeLikeString '*No secrets found*'
                $caught.Exception.Message | Should-NotBeLikeString '*not found in vault*'
                $output | Should-BeNull
                Should-Invoke Get-Secret -Times 0 -Exactly
            }
        }

        It 'names only commands the module exports, with parameters they have' {
            # Read here and not in the module, where Get-Module is mocked.
            $exported = @((Get-Module TestEnvironment).ExportedFunctions.Keys)

            InModuleScope TestEnvironment -Parameters @{ Exported = $exported } {
                param($Exported)

                Mock Get-SecretVault { }

                $failure = { Get-ADTestPasswordFromVault -ListSecrets -VaultName 'Lab' } | Should-Throw

                # A command, then the parameters the message gives it. AD is the one value.
                $pattern = '\b(?<command>[A-Z][a-z]+-[A-Za-z]+)\b(?<rest>(?: -[A-Za-z]+| AD\b)*)'
                $calls = @([regex]::Matches($failure.Exception.Message, $pattern))
                $named = @($calls | ForEach-Object { $_.Groups['command'].Value })
                ($named -join ', ') | Should-Be (
                    'New-ADTestServiceAccount, New-TestEnvironment, Connect-TestEnvironment, Remove-TestEnvironment')
                $notExported = foreach ($name in $named) {
                    if ($name -notin $Exported) { $name }
                }
                @($notExported) -join ', ' | Should-Be ''

                # New-TestEnvironment declares no parameter of its own: it takes those of the
                # connected provider's command, which for AD is New-ADEnvironment.
                $source = @{ 'New-TestEnvironment' = 'New-ADEnvironment' }
                $checked = 0
                $unknown = foreach ($call in $calls) {
                    $command = $call.Groups['command'].Value
                    if ($source.ContainsKey($command)) { $command = $source[$command] }
                    $parameters = (Get-Command -Name $command).Parameters
                    foreach ($parameter in [regex]::Matches($call.Groups['rest'].Value, '-([A-Za-z]+)')) {
                        $checked++
                        if (-not $parameters.ContainsKey($parameter.Groups[1].Value)) {
                            '{0} {1}' -f $call.Groups['command'].Value, $parameter.Value
                        }
                    }
                }
                $checked | Should-Be 3
                @($unknown) -join ', ' | Should-Be ''
            }
        }
    }

    Context 'Core Functionality' {

        BeforeEach {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
                Mock Get-SecretInfo {
                    [PSCustomObject]@{
                        Name = 'svc-app1-20261210'
                        Metadata = @{ ServiceAccount = 'svc-app1' }
                    }
                }
                Mock Get-Secret { [System.Security.SecureString]::new() }
                Mock ConvertFrom-TestSecureString { 'converted' }
                Mock Write-Warning { }
            }
        }

        It 'converts the password through ConvertFrom-TestSecureString when found by <Case>' -ForEach @(
            @{ Case = 'service account'; Arguments = @{ ServiceAccountName = 'svc-app1' } }
            @{ Case = 'secret name'; Arguments = @{ SecretName = 'svc-app1-20261210' } }
        ) {
            # The helper zeroes and frees the unmanaged copy of the password; a copy of its two
            # lines written here once left that copy in memory until the process ended.
            InModuleScope TestEnvironment -Parameters @{ Arguments = $Arguments } {
                param($Arguments)

                $result = Get-ADTestPasswordFromVault @Arguments -VaultName 'Lab' -AsPlainText

                $result | Should-Be 'converted'
                Should-Invoke ConvertFrom-TestSecureString -Times 1 -Exactly
            }
        }

        It 'lists each stored secret as an ADTestSecretInfo, without reading a password, with -ListSecrets' {
            InModuleScope TestEnvironment {
                Mock Get-SecretInfo {
                    [PSCustomObject]@{
                        Name = 'svc-app1-20261210'
                        Metadata = @{
                            ServiceAccount = 'svc-app1'
                            CreatedDate = '2026-12-10'
                            StoredDate = '2026-12-10'
                            Description = 'App service account'
                            Department = 'IT'
                            ExpirationDate = $null
                            CorrelationId = 'c'
                            Source = 'New-ADTestServiceAccount'
                        }
                    }
                }

                $result = @(Get-ADTestPasswordFromVault -ListSecrets -VaultName 'Lab')

                $result | Should-BeCollection -Count 1
                $result[0] | Should-HaveType 'ADTestSecretInfo'
                $result[0].SecretName | Should-Be 'svc-app1-20261210'
                $result[0].ServiceAccount | Should-Be 'svc-app1'
                Should-Invoke Get-Secret -Times 0 -Exactly
            }
        }
    }
}
