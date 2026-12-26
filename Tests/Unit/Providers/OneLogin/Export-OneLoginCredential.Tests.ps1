#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Writing the account's API credential record. It goes through the shared record writer, so what
    this suite pins is what the wrapper names: the public fields, the field the client secret goes
    into, its name in a vault, and the vault and password of the caller. Import-OneLoginCredential
    reads each record back, so the two cannot drift apart. The records are written for real, into
    TestDrive; the vault is mocked.
#>

BeforeAll {
    $providerTests = Split-Path -Path $PSScriptRoot -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $providerTests -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ExportArgs', 'OwnPassword', 'RecordPath', 'TestVault'
        )
    }
}


Describe 'Export-OneLoginCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $folder = Join-Path -Path $TestDrive -ChildPath ([Guid]::NewGuid().ToString('N'))
            $script:RecordPath = Join-Path -Path $folder -ChildPath 'contoso.onelogin.json'
            $script:ExportArgs = @{
                Path = $script:RecordPath
                Subdomain = 'contoso'
                ClientId = 'client-1'
                ClientSecret = ConvertTo-TestSecureString -PlainText 'example-api-value'
                WarningAction = 'SilentlyContinue'
            }
            $script:TestVault = @{}
            Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
            Mock Set-TestVaultSecret {
                $script:TestVault["$VaultName/$SecretName"] = ConvertFrom-TestSecureString -SecureString $Secret
            }
            Mock Get-TestVaultSecret { $script:TestVault["$VaultName/$SecretName"] }
        }
    }

    Context 'Core Functionality' {

        It 'writes a record that names the account and the client and does not hold the secret as text' {
            InModuleScope TestEnvironment {
                $written = Export-OneLoginCredential @script:ExportArgs -Confirm:$false

                $written | Should-HaveType 'TestCredentialRecordFile'
                $written.Path | Should-Be $script:RecordPath
                $text = [System.IO.File]::ReadAllText($script:RecordPath)
                $record = $text | ConvertFrom-Json
                $record.schemaVersion | Should-Be 1
                $record.subdomain | Should-Be 'contoso'
                $record.clientId | Should-Be 'client-1'
                # The fields by name, so that a secret added among the public ones is seen where the
                # platform protects nothing as well.
                $fields = @($record.PSObject.Properties.Name | Sort-Object) -join ','
                $fields | Should-Be 'clientId,clientSecretProtected,createdUtc,protection,schemaVersion,subdomain'
                if ($written.Protection -ne 'None') {
                    $text.Contains('example-api-value') | Should-BeFalse
                }
                Should-NotInvoke Set-TestVaultSecret
            }
        }

        It 'reads back unchanged through Import-OneLoginCredential' {
            InModuleScope TestEnvironment {
                $written = Export-OneLoginCredential @script:ExportArgs -Confirm:$false

                $back = Import-OneLoginCredential -Path $script:RecordPath -WarningAction SilentlyContinue

                $back.Subdomain | Should-Be 'contoso'
                $back.ClientId | Should-Be 'client-1'
                $back.Protection | Should-Be $written.Protection
                ConvertFrom-TestSecureString -SecureString $back.ClientSecret | Should-Be 'example-api-value'
            }
        }

        It 'writes only a vault pointer under -UseSecretStore, and the secret comes back from the vault' {
            InModuleScope TestEnvironment {
                $written = Export-OneLoginCredential @script:ExportArgs -UseSecretStore -Confirm:$false

                $written.Protection | Should-Be 'SecretStore'
                $written.VaultName | Should-Be 'OneLoginEnvironment'
                $written.SecretName | Should-Be 'OneLoginEnvironment-contoso'
                $text = [System.IO.File]::ReadAllText($script:RecordPath)
                $text.Contains('example-api-value') | Should-BeFalse
                $record = $text | ConvertFrom-Json
                $record.PSObject.Properties['clientSecretProtected'] | Should-BeNull
                $record.secretName | Should-Be 'OneLoginEnvironment-contoso'

                $back = Import-OneLoginCredential -Path $script:RecordPath
                ConvertFrom-TestSecureString -SecureString $back.ClientSecret | Should-Be 'example-api-value'
            }
        }

        It 'hands the vault and the password the caller names to the writer and to the reader' {
            # Dropped, the password leaves only the defaults to try, and a store with a password of
            # its own cannot be opened.
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $vaultArgs = @{
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    VaultPassword = $script:OwnPassword
                }

                $written = Export-OneLoginCredential @script:ExportArgs @vaultArgs -Confirm:$false

                $written.VaultName | Should-Be 'LabVault'
                Should-Invoke Initialize-TestSecretVault -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'LabVault' -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }

                $back = Import-OneLoginCredential -Path $script:RecordPath -VaultPassword $script:OwnPassword

                ConvertFrom-TestSecureString -SecureString $back.ClientSecret | Should-Be 'example-api-value'
                Should-Invoke Get-TestVaultSecret -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'LabVault' -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $written = Export-OneLoginCredential @script:ExportArgs -UseSecretStore -WhatIf

                $null -eq $written | Should-BeTrue
                Test-Path -LiteralPath (Split-Path -Path $script:RecordPath -Parent) | Should-BeFalse
                Should-NotInvoke Initialize-TestSecretVault
                Should-NotInvoke Set-TestVaultSecret
            }
        }
    }

    Context 'Error Handling' {

        It 'writes no record when the vault is not usable' {
            InModuleScope TestEnvironment {
                Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }

                { Export-OneLoginCredential @script:ExportArgs -UseSecretStore -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*not usable*'

                Test-Path -LiteralPath $script:RecordPath | Should-BeFalse
                Should-NotInvoke Set-TestVaultSecret
            }
        }
    }
}
