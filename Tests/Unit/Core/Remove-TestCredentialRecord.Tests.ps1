#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Remove-TestCredentialRecord is what the Okta, Authentik, FreeIPA and OneLogin teardowns call
    to delete a credential record and the vault secret it points to. The record is the only
    pointer to the secret, so the order is the point: the secret goes first, and a secret that
    could not be removed, or a record that does not say whether there is one, keeps the record.
    The records are written to TestDrive and deleted for real; the vault is mocked.
#>

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Asked', 'RecordPath', 'RemoveVaultSecret'
        )
    }
}


Describe 'Remove-TestCredentialRecord' -Tag 'Unit', 'Destructive', 'Safety' {

    BeforeEach {
        $script:recordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText(
            $script:recordPath, '{"protection":"SecretStore","vaultName":"Lab","secretName":"key"}')
        InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:recordPath } {
            param($RecordPath)
            $script:RecordPath = $RecordPath
            Mock Remove-TestVaultSecret { $true }
            # Reading the secret is not needed to remove it, and a locked store refuses it.
            Mock Get-TestVaultSecret { throw 'The store is locked.' }
        }
    }

    Context 'Core Functionality' {

        It 'removes the secret the record names and then the record, and says what it removed' {
            InModuleScope TestEnvironment {
                $removal = Remove-TestCredentialRecord -Path $script:RecordPath -Confirm:$false

                $removal | Should-HaveType 'TestEnvironment.CredentialRecordRemoval'
                $removal.Path | Should-Be $script:RecordPath
                $removal.RecordRemoved | Should-BeTrue
                $removal.SecretRemoved | Should-BeTrue
                @($removal.Removed) | Should-BeCollection -Count 2
                $removal.Removed[0] | Should-Be 'Lab\key'
                $removal.Removed[1] | Should-Be $script:RecordPath
                [System.IO.File]::Exists($script:RecordPath) | Should-BeFalse
                Should-Invoke Remove-TestVaultSecret -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'Lab' -and $SecretName -eq 'key'
                }
                Should-NotInvoke Get-TestVaultSecret
            }
        }

        It 'reads a record that starts with a byte order mark' {
            InModuleScope TestEnvironment {
                $text = '{"protection":"SecretStore","vaultName":"Lab","secretName":"key"}'
                [System.IO.File]::WriteAllText($script:RecordPath, $text, [System.Text.UTF8Encoding]::new($true))

                $removal = Remove-TestCredentialRecord -Path $script:RecordPath -Confirm:$false

                $removal.SecretRemoved | Should-BeTrue
            }
        }

        It 'removes the record when the secret is already gone' {
            InModuleScope TestEnvironment {
                # Remove-TestVaultSecret answers a secret that is not in its vault with $false.
                Mock Remove-TestVaultSecret { $false }

                $removal = Remove-TestCredentialRecord -Path $script:RecordPath -Confirm:$false

                $removal.SecretRemoved | Should-BeFalse
                @($removal.Removed) | Should-BeCollection -Count 1
                $removal.Removed[0] | Should-Be $script:RecordPath
                [System.IO.File]::Exists($script:RecordPath) | Should-BeFalse
            }
        }

        It 'removes only the record when it keeps its own secret: <Case>' -ForEach @(
            @{ Case = 'DPAPI'; Text = '{"protection":"DPAPI","tokenProtected":"x"}' }
            @{ Case = 'unprotected'; Text = '{"protection":"None","tokenProtected":"x"}' }
            @{ Case = 'Okta version 1'; Text = '{"orgUrl":"https://x","privateJwk":{"kty":"RSA"}}' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Text = $Text } {
                param($Text)
                [System.IO.File]::WriteAllText($script:RecordPath, $Text)

                $removal = Remove-TestCredentialRecord -Path $script:RecordPath -Confirm:$false

                $removal.RecordRemoved | Should-BeTrue
                $removal.SecretRemoved | Should-BeFalse
                [System.IO.File]::Exists($script:RecordPath) | Should-BeFalse
                Should-NotInvoke Remove-TestVaultSecret
            }
        }

        It 'hands the record to -FindAccount, and removes it when that finds no account' {
            InModuleScope TestEnvironment {
                $text = '{"username":"lab","protection":"DPAPI","tokenProtected":"x"}'
                [System.IO.File]::WriteAllText($script:RecordPath, $text)
                $script:Asked = $null
                $find = { param($found) $script:Asked = $found.username }

                $removal = Remove-TestCredentialRecord -Path $script:RecordPath -FindAccount $find -Confirm:$false

                $script:Asked | Should-Be 'lab'
                $removal.RecordRemoved | Should-BeTrue
            }
        }

        It 'gives -FindAccount the -FindAccountParameter as named arguments after the record' {
            InModuleScope TestEnvironment {
                $text = '{"username":"lab","protection":"DPAPI","tokenProtected":"x"}'
                [System.IO.File]::WriteAllText($script:RecordPath, $text)
                $script:Asked = $null
                $removeArgs = @{
                    Path = $script:RecordPath
                    FindAccount = { param($found, $Skip) $script:Asked = '{0}/{1}' -f $found.username, ($Skip -join ',') }
                    FindAccountParameter = @{ Skip = @('a', 'b') }
                    Confirm = $false
                }

                $removal = Remove-TestCredentialRecord @removeArgs

                $script:Asked | Should-Be 'lab/a,b'
                $removal.RecordRemoved | Should-BeTrue
            }
        }

        It 'removes nothing and looks for no account under -WhatIf' {
            InModuleScope TestEnvironment {
                $find = { throw 'asked' }
                $removal = Remove-TestCredentialRecord -Path $script:RecordPath -FindAccount $find -WhatIf

                $removal | Should-BeNull
                [System.IO.File]::Exists($script:RecordPath) | Should-BeTrue
                Should-NotInvoke Remove-TestVaultSecret
            }
        }
    }

    Context 'Error Handling' {

        It 'keeps the record, names it and says what to do when the secret could not be removed' {
            InModuleScope TestEnvironment {
                Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                $caught = $null
                try {
                    $removeArgs = @{ Path = $script:RecordPath; Confirm = $false; ErrorAction = 'Continue' }
                    $null = Remove-TestCredentialRecord @removeArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialSecretNotRemoved*'
                $message = $caught.Exception.Message
                $message | Should-BeLikeString "*'key' in 'Lab'*was kept*could not be read*"
                $message.Contains($script:RecordPath) | Should-BeTrue
                $message | Should-BeLikeString '*Put that right*same switches*Remove-Secret*'
                $caught.Exception.InnerException.Message | Should-Be 'The SecretStore vault could not be read.'
                $caught.TargetObject | Should-HaveType 'TestEnvironment.CredentialRecordRemoval'
                @($caught.TargetObject.Removed) | Should-BeCollection -Count 0
                [System.IO.File]::Exists($script:RecordPath) | Should-BeTrue
            }
        }

        It 'keeps the record of a secret whose vault is not registered, and says how to reach it' {
            InModuleScope TestEnvironment {
                # The real function, with a lookup that finds no vault.
                $script:RemoveVaultSecret = Get-Command -Name Remove-TestVaultSecret -CommandType Function
                Mock Remove-TestVaultSecret { & $script:RemoveVaultSecret @PesterBoundParameters }
                Mock Get-Module { 'installed' } -ParameterFilter { $ListAvailable }
                Mock Import-Module { }
                Mock Get-TestSecretVault { }

                $removeArgs = @{ Path = $script:RecordPath; Confirm = $false; ErrorAction = 'Continue' }
                { Remove-TestCredentialRecord @removeArgs } |
                    Should-Throw -FullyQualifiedErrorId 'TestCredentialSecretNotRemoved,*' -ExceptionMessage (
                        "*'key' in 'Lab'*was kept*not registered*Register-SecretVault -Name 'Lab'*" +
                        'module it had before*store was reset*only thing that says where the secret is*')

                [System.IO.File]::Exists($script:RecordPath) | Should-BeTrue
            }
        }

        It 'removes neither the secret nor the record when the account <Case>' -ForEach @(
            @{
                Case = 'still exists'
                Find = { 'zz-account' }
                Id = 'TestCredentialAccountNotDeleted*'
                Expected = "*was kept*'zz-account', which still exists*same switches*"
            }
            @{
                Case = 'cannot be looked up'
                Find = { throw 'HTTP 502' }
                Id = 'TestCredentialAccountUnknown*'
                Expected = '*was kept*not known whether its account still exists: HTTP 502*'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Find = $Find; Id = $Id; Expected = $Expected } {
                param($Find, $Id, $Expected)
                $caught = $null
                try {
                    $removeArgs = @{
                        Path = $script:RecordPath
                        FindAccount = $Find
                        Confirm = $false
                        ErrorAction = 'Continue'
                    }
                    $null = Remove-TestCredentialRecord @removeArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString $Id
                $message = $caught.Exception.Message
                $message.Contains($script:RecordPath) | Should-BeTrue
                $message | Should-BeLikeString $Expected
                @($caught.TargetObject.Removed) | Should-BeCollection -Count 0
                [System.IO.File]::Exists($script:RecordPath) | Should-BeTrue
                Should-NotInvoke Remove-TestVaultSecret
            }
        }

        It 'keeps a record that does not say where its secret is: <Case>' -ForEach @(
            @{ Case = 'cut short'; Text = '{"protection":"SecretStore","vaultName":"Lab","secretName":"key"' }
            @{ Case = 'empty'; Text = '' }
            @{ Case = 'not an object'; Text = '[1]' }
            @{ Case = 'no vault'; Text = '{"protection":"SecretStore","secretName":"key"}' }
            @{ Case = 'no secret'; Text = '{"protection":"SecretStore","vaultName":"Lab"}' }
            @{ Case = 'neither'; Text = '{"protection":"SecretStore"}' }
            @{ Case = 'half a pointer and no protection'; Text = '{"secretName":"key"}' }
            @{ Case = 'unknown protection'; Text = '{"protection":"KeyVault"}' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Text = $Text } {
                param($Text)
                [System.IO.File]::WriteAllText($script:RecordPath, $Text)

                $caught = $null
                try {
                    $removeArgs = @{ Path = $script:RecordPath; Confirm = $false; ErrorAction = 'Continue' }
                    $null = Remove-TestCredentialRecord @removeArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordUnreadable*'
                $caught.Exception.Message.Contains($script:RecordPath) | Should-BeTrue
                [System.IO.File]::Exists($script:RecordPath) | Should-BeTrue
                Should-NotInvoke Remove-TestVaultSecret
            }
        }

        It 'says the secret is gone when the file then could not be deleted' {
            InModuleScope TestEnvironment {
                Mock Remove-Item { throw [System.IO.IOException]::new('The file is in use.') }

                $caught = $null
                try {
                    $removeArgs = @{ Path = $script:RecordPath; Confirm = $false; ErrorAction = 'Continue' }
                    $null = Remove-TestCredentialRecord @removeArgs
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordNotDeleted*'
                $caught.Exception.Message | Should-BeLikeString "*The file is in use.*'key' in 'Lab'*was removed*"
                $caught.TargetObject.SecretRemoved | Should-BeTrue
                $caught.TargetObject.RecordRemoved | Should-BeFalse
                @($caught.TargetObject.Removed) | Should-BeCollection -Count 1
                $caught.TargetObject.Removed[0] | Should-Be 'Lab\key'
            }
        }

        It 'ends with an error for a record that is not there' {
            InModuleScope TestEnvironment {
                $missing = Join-Path -Path $TestDrive -ChildPath 'absent.json'

                $caught = $null
                try {
                    $null = Remove-TestCredentialRecord -Path $missing -Confirm:$false -ErrorAction Continue
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialRecordNotFound*'
            }
        }
    }
}
