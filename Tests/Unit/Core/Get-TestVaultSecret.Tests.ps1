#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Get-TestVaultSecret is the read side of the SecretStore path: what Connect-TestEnvironment
    -UseSecretStore runs to get the service app's private key back. The store it reads is per
    USER and shared with everything that has ever configured it, and the three earlier modules
    each configured it with their own default password.

    Initialize-TestSecretVault has always tried each of those defaults in turn. This function
    tried only the current one, so on a machine whose store had been set up by
    OktaTestEnvironment the stored-credential connect failed with an instruction to unlock a
    store the caller had never been asked for a password to. Found against a real tenant
    teardown on 2026-09-09; the fix and this suite arrived together.
#>

# The passwords below are the module's own published defaults and one made-up string, typed
# into a test to prove which of them the helper offers the store and in what order. None is a
# credential.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'Published lab defaults and a placeholder, used to assert the unlock order.')]
param()

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Pester can only mock a command it can resolve, and the CI runner has neither SecretStore nor
    # SecretManagement. The stubs supply the commands there, and this file adds them itself so
    # that it does not depend on a file that ran before it. See Tests/Stubs/README.md.
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    if (Get-Module -ListAvailable -Name Microsoft.PowerShell.SecretStore) {
        if (-not (Get-Module -Name Microsoft.PowerShell.SecretManagement)) { Import-Module Microsoft.PowerShell.SecretManagement -ErrorAction SilentlyContinue }
        if (-not (Get-Module -Name Microsoft.PowerShell.SecretStore)) { Import-Module Microsoft.PowerShell.SecretStore -ErrorAction SilentlyContinue }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Attempts', 'Opens', 'OwnPassword'
        )
    }
}


Describe 'Get-TestVaultSecret' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-Module { [PSCustomObject]@{ Name = 'stub' } }
            Mock Import-Module { }
            Mock Test-TestSecretStoreFile { $true }
            Mock Get-Secret { 'c2VjcmV0' }
            Mock Get-TestSecretStoreConfiguration {
                throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.'
            }

            # Records every password offered, in order, and opens only for the one named by
            # $script:Opens. Marshalled back to plain text the same way the module does it.
            $script:Attempts = [System.Collections.Generic.List[string]]::new()
            $script:Opens = 'OktaTestEnvironmentPassword'
            Mock Unlock-SecretStore {
                $pointer = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
                try {
                    $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
                } finally {
                    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
                }
                $script:Attempts.Add($plain)
                if ($plain -ne $script:Opens) { throw 'A valid password is required to access the Microsoft.PowerShell.SecretStore vault.' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'opens a store configured by an earlier module, trying the current default first' {
            InModuleScope TestEnvironment {
                $result = Get-TestVaultSecret -VaultName 'EntraEnvironment' -SecretName 'key'

                $result | Should-Be 'c2VjcmV0'
                $script:Attempts | Should-BeCollection @('TestEnvironmentPassword', 'OktaTestEnvironmentPassword')
            }
        }

        It 'stops at the first password that opens the store' {
            InModuleScope TestEnvironment {
                $script:Opens = 'TestEnvironmentPassword'

                Get-TestVaultSecret -VaultName 'EntraEnvironment' -SecretName 'key' | Out-Null

                $script:Attempts | Should-BeCollection @('TestEnvironmentPassword')
            }
        }

        Context 'A store that is already open' {

            It 'reads the secret and offers the store no password' {
                InModuleScope TestEnvironment {
                    Mock Get-TestSecretStoreConfiguration { [PSCustomObject]@{ Authentication = 'Password' } }

                    $result = Get-TestVaultSecret -VaultName 'EntraEnvironment' -SecretName 'key'

                    $result | Should-Be 'c2VjcmV0'
                    $script:Attempts | Should-BeCollection -Count 0
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'keeps the vault''s own error as the inner exception of a read that failed, when its message <Case>' -ForEach @(
            @{ Case = 'ends with a period'; Inner = 'The vault is locked.' }
            @{ Case = 'has no period'; Inner = 'The vault is locked' }
        ) {
            # The message is a concatenation. Built by New-Object, the concatenation and the inner
            # exception were bound as one argument: the message ended with the type and text of the
            # inner exception after the advice, and InnerException was null. The vault's sentence
            # ends with one period whether or not the vault's own text brought one.
            InModuleScope TestEnvironment -Parameters @{ Inner = $Inner } {
                Mock Get-Secret { throw [System.InvalidOperationException]::new($Inner) }

                $thrown = $null
                try {
                    $null = Get-TestVaultSecret -VaultName 'EntraEnvironment' -SecretName 'key'
                } catch { $thrown = $_ }

                $thrown | Should-NotBeNull
                $thrown.Exception.InnerException | Should-HaveType ([System.InvalidOperationException])
                $thrown.Exception.InnerException.Message | Should-Be $Inner
                $expected = "Could not read secret 'key' from vault 'EntraEnvironment': The vault is locked."
                $thrown.Exception.Message | Should-Be $expected
            }
        }

        It 'tries every published default before giving up' {
            InModuleScope TestEnvironment {
                $script:Opens = 'none-of-them'

                { Get-TestVaultSecret -VaultName 'EntraEnvironment' -SecretName 'key' } |
                    Should-Throw -ExceptionMessage '*valid password is required*pass it with -VaultPassword.'
                # SecretStore would ask for the password of a store that is still locked.
                Should-NotInvoke Get-Secret

                $script:Attempts | Should-BeCollection @(
                    'TestEnvironmentPassword', 'OktaTestEnvironmentPassword',
                    'ADTestEnvironmentPassword', 'EntraTestEnvironmentPassword'
                )
            }
        }

        It 'hands the password it was given to the unlock' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                Mock Unlock-TestSecretStore { }

                $null = Get-TestVaultSecret -VaultName 'Lab' -SecretName 'key' -VaultPassword $script:OwnPassword

                Should-Invoke Unlock-TestSecretStore -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'offers only the caller''s password when one is supplied' {
            # The defaults are a fallback for the unattended case, never an override of an
            # explicit choice: a caller who names a password that does not open the store must
            # hear that, not have the store quietly opened with something else.
            InModuleScope TestEnvironment {
                $script:Opens = 'none-of-them'
                $own = ConvertTo-SecureString -String 'MyOwnPassword' -AsPlainText -Force

                { Get-TestVaultSecret -VaultName 'EntraEnvironment' -SecretName 'key' -VaultPassword $own } |
                    Should-Throw -ExceptionMessage (
                        "Could not read secret 'key' from vault 'EntraEnvironment': " +
                        '*with the password given as -VaultPassword*valid password is required*')

                $script:Attempts | Should-BeCollection @('MyOwnPassword')
                Should-NotInvoke Get-Secret
            }
        }
    }
}
