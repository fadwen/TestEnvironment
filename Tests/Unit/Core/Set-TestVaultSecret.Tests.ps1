#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Set-TestVaultSecret is the one place the module writes a secret to a SecretStore vault:
    every provider's credential record through Export-TestCredentialRecord, and the Entra
    service app's PFX and its password directly. Every other suite mocks it, so this is where
    the value that reaches Set-Secret is pinned: the same characters, as a SecureString, under
    the name and in the vault that were asked for.

    The secret is compared by ordinal after it is read back, and it carries a decomposed
    accent, a Han character and an astral pair, because -eq calls a decomposed and a
    precomposed string equal and a length check passes question marks.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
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
            'PlainSecret', 'Stored'
        )
    }
}


Describe 'Set-TestVaultSecret' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Stored = [System.Collections.Generic.List[object]]::new()
            Mock Set-Secret {
                $script:Stored.Add([PSCustomObject]@{
                        Name = $Name
                        Vault = $Vault
                        SecureStringSecret = $SecureStringSecret
                        Secret = $Secret
                        Metadata = $Metadata
                        HasMetadata = $PSBoundParameters.ContainsKey('Metadata')
                    })
            }

            # e + combining acute, U+4E2D, and U+1F511 as a surrogate pair, built from
            # codepoints so the source stays ASCII.
            $script:PlainSecret = 'cafe' + [char]0x0301 + '-' + [char]0x4E2D + '-' +
                [char]::ConvertFromUtf32(0x1F511) + '-key'
        }
    }

    Context 'Core Functionality' {

        It 'hands Set-Secret the same secret as a SecureString, under the name and in the vault given' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText $script:PlainSecret

                $result = Set-TestVaultSecret -VaultName 'Lab' -SecretName 'Record-1' -Secret $secret -Confirm:$false

                $result | Should-BeTrue
                Should-Invoke Set-Secret -Times 1 -Exactly
                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].Name | Should-Be 'Record-1'
                $script:Stored[0].Vault | Should-Be 'Lab'
                $script:Stored[0].SecureStringSecret | Should-HaveType ([System.Security.SecureString])
                $script:Stored[0].Secret | Should-BeNull
                $readBack = ConvertFrom-TestSecureString -SecureString $script:Stored[0].SecureStringSecret
                [string]::Equals($readBack, $script:PlainSecret, [System.StringComparison]::Ordinal) | Should-BeTrue
            }
        }

        It 'records the metadata it is given beside the secret' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText $script:PlainSecret
                $metadata = @{ ServiceAccount = 'svc-example'; Source = 'ADTestEnvironment' }
                $storeArgs = @{
                    VaultName = 'Lab'
                    SecretName = 'Record-1'
                    Secret = $secret
                    Metadata = $metadata
                    Confirm = $false
                }

                $result = Set-TestVaultSecret @storeArgs

                $result | Should-BeTrue
                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].Metadata.ServiceAccount | Should-Be 'svc-example'
                $script:Stored[0].Metadata.Source | Should-Be 'ADTestEnvironment'
                $script:Stored[0].SecureStringSecret | Should-HaveType ([System.Security.SecureString])
            }
        }

        It 'passes no metadata when <Case>, so a vault without metadata support still takes the secret' -ForEach @(
            @{ Case = 'none is given'; Extra = @{} }
            @{ Case = 'the table is empty'; Extra = @{ Metadata = @{} } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Extra = $Extra } {
                param($Extra)
                $secret = ConvertTo-TestSecureString -PlainText $script:PlainSecret

                $null = Set-TestVaultSecret -VaultName 'Lab' -SecretName 'Record-1' -Secret $secret @Extra -Confirm:$false

                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].HasMetadata | Should-BeFalse
            }
        }

        It 'stores nothing and returns false under -WhatIf' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText $script:PlainSecret

                $result = Set-TestVaultSecret -VaultName 'Lab' -SecretName 'Record-1' -Secret $secret -WhatIf

                $result | Should-BeFalse
                Should-NotInvoke Set-Secret
            }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses an empty SecureString at binding and stores nothing' {
            InModuleScope TestEnvironment {
                $empty = [System.Security.SecureString]::new()

                { Set-TestVaultSecret -VaultName 'Lab' -SecretName 'Record-1' -Secret $empty -Confirm:$false } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Set-TestVaultSecret'
                Should-NotInvoke Set-Secret
            }
        }

        It 'refuses text where the secret belongs' {
            InModuleScope TestEnvironment {
                (Get-Command Set-TestVaultSecret).Parameters['Secret'].ParameterType |
                    Should-Be ([System.Security.SecureString])
            }
        }
    }

    Context 'Error Handling' {

        It 'lets a vault that refuses the secret fail the call, and does not report it stored' {
            InModuleScope TestEnvironment {
                Mock Set-Secret { throw 'vault locked' }
                $secret = ConvertTo-TestSecureString -PlainText $script:PlainSecret

                { Set-TestVaultSecret -VaultName 'Lab' -SecretName 'Record-1' -Secret $secret -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*vault locked*'
            }
        }
    }
}
