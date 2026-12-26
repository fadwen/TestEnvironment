#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Connecting takes the account the way somebody copies it - a bare name, the host, or the portal
    URL - and keeps the name. It proves the credential before storing the connection, and writes the
    credential record only after that proof, through the shared record writer, so a mistyped secret
    is never saved.

    Everything is mocked. The account is never reached.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'OwnPassword', 'TestSecret'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Connect-OneLoginEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:OneLoginConnection = $null
            $script:TestSecret = ConvertTo-TestSecureString -PlainText 'not-a-real-secret'
            Mock Invoke-OneLoginRequest { , @() }
            Mock Export-OneLoginCredential { }
            Mock Get-TestCredentialRoot { 'TestDrive:/.testenvironment' }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:OneLoginConnection = $null }
    }

    Context 'Parameter Validation' {

        It 'refuses something that is not an account name' {
            InModuleScope TestEnvironment {
                { Connect-OneLoginEnvironment -Subdomain 'https://example.com/con toso' -ClientId 'abc' -ClientSecret $script:TestSecret } |
                    Should-Throw -ExceptionMessage '*does not name a OneLogin account*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'reads the account name from a bare name, a host or a portal URL' -ForEach @(
            @{ Given = 'contoso' }, @{ Given = 'Contoso.onelogin.com' }, @{ Given = 'https://contoso.onelogin.com/admin2' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Given = $Given } {
                param($Given)
                $connection = Connect-OneLoginEnvironment -Subdomain $Given -ClientId 'abc123' -ClientSecret $script:TestSecret -PassThru
                $connection.Subdomain | Should-Be 'contoso'
                $script:OneLoginConnection.ApiHost | Should-Be 'contoso.onelogin.com'
            }
        }

        It 'writes the record through the shared writer once the connection is proved' {
            InModuleScope TestEnvironment {
                $null = Connect-OneLoginEnvironment -Subdomain contoso -ClientId 'abc123' -ClientSecret $script:TestSecret -SaveSecret
                Should-Invoke Export-OneLoginCredential -Times 1 -Exactly -ParameterFilter {
                    $Subdomain -eq 'contoso' -and $ClientId -eq 'abc123' -and
                        (ConvertFrom-TestSecureString -SecureString $ClientSecret) -eq 'not-a-real-secret' -and $Path -like '*contoso.onelogin.json'
                }
            }
        }

        It 'passes -UseSecretStore and the vault password on to the record writer' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $connectArgs = @{
                    Subdomain = 'contoso'
                    ClientId = 'abc123'
                    ClientSecret = $script:TestSecret
                    SaveSecret = $true
                    UseSecretStore = $true
                    VaultPassword = $script:OwnPassword
                }

                Connect-OneLoginEnvironment @connectArgs

                Should-Invoke Export-OneLoginCredential -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'connects from the stored record with nothing but the account name' {
            InModuleScope TestEnvironment {
                Mock Import-OneLoginCredential { [PSCustomObject]@{ Subdomain = 'contoso'; ClientId = 'stored-id'; ClientSecret = $script:TestSecret } }
                $connection = Connect-OneLoginEnvironment -Subdomain contoso -UseStoredCredential -PassThru
                $connection.ClientId | Should-Be 'stored-id'
                Should-Invoke Import-OneLoginCredential -Times 1 -Exactly -ParameterFilter { $Path -like '*contoso.onelogin.json' }
            }
        }
    }

    Context 'Error Handling' {

        It 'stores nothing, not even the record, when the credential is refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-OneLoginRequest { throw 'Could not get a OneLogin access token: 401' }
                { Connect-OneLoginEnvironment -Subdomain contoso -ClientId 'abc' -ClientSecret $script:TestSecret -SaveSecret } |
                    Should-Throw -ExceptionMessage "*Could not connect to OneLogin account 'contoso'*"
                $script:OneLoginConnection | Should-BeNull
                Should-NotInvoke Export-OneLoginCredential
            }
        }
    }
}
