#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Reading the account's API credential record. The shared reader, Import-TestCredentialRecord,
    is mocked: it is the one place a record is read and is pinned by its own suite. This pins the
    shape the connect command receives, with the secret as a SecureString.

    Nothing reads the real credential folder.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Import-OneLoginCredential' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'returns the account, the client id and the secret as a SecureString' {
            InModuleScope TestEnvironment {
                Mock Import-TestCredentialRecord {
                    [PSCustomObject]@{
                        Record = [PSCustomObject]@{ subdomain = 'contoso'; clientId = 'client-1' }
                        Secret = 'not-a-real-secret'
                        Protection = 'DPAPI'
                    }
                }

                $credential = Import-OneLoginCredential -Path 'TestDrive:\contoso.onelogin.json'

                $credential | Should-HaveType 'OneLoginCredential'
                $credential.Subdomain | Should-Be 'contoso'
                $credential.ClientId | Should-Be 'client-1'
                $credential.Protection | Should-Be 'DPAPI'
                $credential.ClientSecret | Should-HaveType ([System.Security.SecureString])
                ConvertFrom-TestSecureString -SecureString $credential.ClientSecret | Should-Be 'not-a-real-secret'
                Should-Invoke Import-TestCredentialRecord -Times 1 -Exactly -ParameterFilter {
                    $SecretField -eq 'clientSecretProtected' -and @($Required) -contains 'clientId'
                }
            }
        }
    }
}
