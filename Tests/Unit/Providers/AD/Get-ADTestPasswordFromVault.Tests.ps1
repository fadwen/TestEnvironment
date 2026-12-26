#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Opened', 'OwnPassword', 'RealUnlock', 'StoreFailure'
        )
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
            Mock Unlock-TestSecretStore { }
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
                $message | Should-NotBeLikeString '*Export-TestPasswordDocumentation*'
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

        It 'names the secret that could not be read, for <Case>' -ForEach @(
            @{ Case = 'a service account'; Arguments = @{ ServiceAccountName = 'svc-app1' } }
            @{ Case = 'a secret name'; Arguments = @{ SecretName = 'svc-app1-20261210' } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Arguments = $Arguments } {
                param($Arguments)
                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
                Mock Get-SecretInfo {
                    [PSCustomObject]@{ Name = 'svc-app1-20261210'; Metadata = @{ ServiceAccount = 'svc-app1' } }
                }
                Mock Get-Secret { throw 'A valid password is required to access the vault.' }

                $readArgs = $Arguments + @{ VaultName = 'Lab'; ErrorAction = 'Continue' }
                { Get-ADTestPasswordFromVault @readArgs } |
                    Should-Throw -ExceptionMessage (
                        "*Could not read secret 'svc-app1-20261210' from vault 'Lab': A valid password*")
            }
        }

        It 'says the store could not be opened before it reads it, for <Case> <With> -VaultPassword' -ForEach @(
            foreach ($lookup in @(
                    @{ Case = 'a service account'; Arguments = @{ ServiceAccountName = 'svc-app1' } }
                    @{ Case = 'a secret name'; Arguments = @{ SecretName = 'svc-app1-20261210' } }
                    @{ Case = 'the list'; Arguments = @{ ListSecrets = $true } }
                )) {
                $lookup + @{
                    With = 'without'
                    Opened = ': *integrity check failed*pass it with -VaultPassword.'
                }
                $lookup + @{
                    With = 'with'
                    Opened = ' with the password given as -VaultPassword*integrity check failed.'
                }
            }
        ) {
            $caseArgs = @{ Arguments = $Arguments; With = $With; Opened = $Opened }
            InModuleScope TestEnvironment -Parameters $caseArgs {
                param($Arguments, $With, $Opened)
                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
                # The real function, because its message is the one a caller reads.
                $script:RealUnlock = Get-Command -Name Unlock-TestSecretStore -CommandType Function
                Mock Unlock-TestSecretStore { & $script:RealUnlock -VaultPassword $VaultPassword }
                Mock Get-TestSecretStoreState { throw 'Store file integrity check failed.' }
                Mock Get-SecretInfo { }
                $readArgs = $Arguments + @{ VaultName = 'Lab'; ErrorAction = 'Continue' }
                if ($With -eq 'with') {
                    $readArgs['VaultPassword'] = ConvertTo-TestSecureString -PlainText 'mine'
                }

                { Get-ADTestPasswordFromVault @readArgs } | Should-Throw -ExceptionMessage (
                    "*could not be opened$Opened")
                # SecretStore would ask for the password of a store that is still locked.
                Should-NotInvoke Get-SecretInfo
            }
        }

        It 'says only what is true of the store when <Case>' -ForEach @(
            @{ Case = 'it declined every default password'; StateError = $null; Offered = 4 }
            @{ Case = 'its state could not be read'; StateError = 'The file is in use.'; Offered = 0 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ StateError = $StateError; Offered = $Offered } {
                param($StateError, $Offered)
                # The real function, because it decides whether a password is offered at all.
                $script:RealUnlock = Get-Command -Name Unlock-TestSecretStore -CommandType Function
                $script:StoreFailure = $StateError
                Mock Unlock-TestSecretStore { & $script:RealUnlock -VaultPassword $VaultPassword }
                Mock Get-TestSecretStoreState {
                    if ($script:StoreFailure) { throw $script:StoreFailure }
                    [PSCustomObject]@{ Configured = $true; Authentication = 'Password'; Locked = $true }
                }
                Mock Unlock-SecretStore { throw 'The password is declined.' }
                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
                Mock Get-SecretInfo { throw 'A valid password is required to access the vault.' }

                $failure = { Get-ADTestPasswordFromVault -ListSecrets -VaultName 'Lab' } |
                    Should-Throw -ExceptionMessage '*could not be opened*'

                Should-Invoke Unlock-SecretStore -Times $Offered -Exactly
                $reason = if ($StateError) { 'The file is in use' } else { 'The password is declined' }
                $failure.Exception.Message | Should-BeLikeString (
                    "*could not be opened: $reason. If it is locked with a password of its own, pass it with*")
                $failure.Exception.Message | Should-NotBeLikeString '*default password*'
            }
        }

        It 'reads the secret when the store opens without the password it was given' {
            InModuleScope TestEnvironment {
                # A store without a password declines one, so it is not offered any.
                Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
                # The real function, because it decides whether a password is offered at all.
                $script:RealUnlock = Get-Command -Name Unlock-TestSecretStore -CommandType Function
                Mock Unlock-TestSecretStore { & $script:RealUnlock -VaultPassword $VaultPassword }
                Mock Get-TestSecretStoreState {
                    [PSCustomObject]@{ Configured = $true; Authentication = 'None'; Locked = $false }
                }
                Mock Unlock-SecretStore { throw 'The store takes no password.' }
                Mock Get-SecretInfo {
                    [PSCustomObject]@{ Name = 'svc-app1-20261210'; Metadata = @{ ServiceAccount = 'svc-app1' } }
                }
                $readArgs = @{
                    ServiceAccountName = 'svc-app1'
                    VaultName = 'Lab'
                    VaultPassword = ConvertTo-TestSecureString -PlainText 'mine'
                    ErrorAction = 'Stop'
                }

                $null = Get-ADTestPasswordFromVault @readArgs

                Should-Invoke Get-Secret -Times 1 -Exactly
                Should-NotInvoke Unlock-SecretStore
            }
        }

        It 'names only commands the module exports, with parameters they have' {
            # Read here and not in the module, where Get-Module is mocked.
            $exported = @((Get-Module TestEnvironment).ExportedFunctions.Keys)

            InModuleScope TestEnvironment -Parameters @{ Exported = $exported } {
                param($Exported)

                Mock Get-SecretVault { }

                $failure = { Get-ADTestPasswordFromVault -ListSecrets -VaultName 'Lab' } |
                    Should-Throw -ExceptionMessage '*New-ADTestServiceAccount*'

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

        It 'reads the secret that was stored last, whatever its name sorts as' {
            InModuleScope TestEnvironment {
                # A lab store holds the names of two versions. The old one has no prefix, sorts above
                # the new one, and cannot be decrypted since the store was set up again.
                Mock Get-SecretInfo {
                    foreach ($secret in @(
                            @{ Name = 'svc-app1-20250805-224318'; StoredDate = '2025-08-05 22:43:18' }
                            @{ Name = 'ADTestEnvironment-svc-app1-20261214'; StoredDate = '2026-12-14 12:00:00' }
                            @{ Name = 'ADTestEnvironment-svc-app1-20261101'; StoredDate = '2026-11-01 12:00:00' }
                            @{ Name = 'zz-no-date'; StoredDate = $null }
                        )) {
                        [PSCustomObject]@{
                            Name = $secret.Name
                            Metadata = @{ ServiceAccount = 'svc-app1'; StoredDate = $secret.StoredDate }
                        }
                    }
                }

                $null = Get-ADTestPasswordFromVault -ServiceAccountName 'svc-app1' -VaultName 'Lab'

                Should-Invoke Get-Secret -Times 1 -Exactly
                Should-Invoke Get-Secret -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'ADTestEnvironment-svc-app1-20261214'
                }
            }
        }

        It 'reads the expiry date as it was written under the culture th-TH' {
            InModuleScope TestEnvironment {
                # Parsed in that culture, the year 2099 of the text is the year 1556.
                Mock Get-SecretInfo {
                    [PSCustomObject]@{
                        Name = 'svc-app1-20261210'
                        Metadata = @{ ServiceAccount = 'svc-app1'; ExpirationDate = '2099-01-02 03:04:05' }
                    }
                }
                $thread = [System.Threading.Thread]::CurrentThread
                $sessionCulture = $thread.CurrentCulture
                try {
                    $thread.CurrentCulture = [System.Globalization.CultureInfo]::new('th-TH')
                    $null = Get-ADTestPasswordFromVault -ServiceAccountName 'svc-app1' -VaultName 'Lab'
                    $null = Get-ADTestPasswordFromVault -SecretName 'svc-app1-20261210' -VaultName 'Lab'
                    $listed = @(Get-ADTestPasswordFromVault -ListSecrets -VaultName 'Lab')
                } finally {
                    $thread.CurrentCulture = $sessionCulture
                }

                Should-Invoke Get-Secret -Times 2 -Exactly
                $listed | Should-BeCollection -Count 1
                $listed[0].IsExpired | Should-BeFalse
            }
        }

        It 'opens the store with the password it was given before it looks for a secret, for <Case>' -ForEach @(
            @{ Case = 'a service account'; Arguments = @{ ServiceAccountName = 'svc-app1' } }
            @{ Case = 'a secret name'; Arguments = @{ SecretName = 'svc-app1-20261210' } }
            @{ Case = 'the list'; Arguments = @{ ListSecrets = $true } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Arguments = $Arguments } {
                param($Arguments)
                $script:Opened = $false
                Mock Unlock-TestSecretStore { $script:Opened = $true }
                Mock Get-SecretInfo {
                    if (-not $script:Opened) { throw 'A valid password is required.' }
                    [PSCustomObject]@{ Name = 'svc-app1-20261210'; Metadata = @{ ServiceAccount = 'svc-app1' } }
                }
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'mine'
                $readArgs = $Arguments + @{ VaultName = 'Lab'; VaultPassword = $script:OwnPassword }

                $result = @(Get-ADTestPasswordFromVault @readArgs)

                $result | Should-BeCollection -Count 1
                Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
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
