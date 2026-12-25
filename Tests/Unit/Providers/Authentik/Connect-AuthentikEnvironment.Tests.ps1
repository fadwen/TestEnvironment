#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Connecting is the one step every other command depends on, and its two failure modes are
    both quiet: a connection stored before it was proven leaves every later command failing
    with an unrelated message, and a -PassThru that carried the bearer token would put it in
    every transcript. Both are pinned here, along with the service-account route reading the
    record rather than asking for a token.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'Test tokens, typed into a test file.')]
param()

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestToken'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Connect-AuthentikEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:AuthentikConnection = $null
            $script:TestToken = ConvertTo-SecureString -String 'ak-token' -AsPlainText -Force
            Mock Invoke-AuthentikRequest {
                [PSCustomObject]@{ user = [PSCustomObject]@{ username = 'akadmin'; pk = 1 } }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'rejects a prefix with no trailing separator' {
            InModuleScope TestEnvironment {
                { Connect-AuthentikEnvironment -BaseUrl https://auth.example.com -ApiToken $script:TestToken -Prefix 'LAB' } | Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Connect-AuthentikEnvironment'
            }
        }
    }

    Context 'Core Functionality' {

        It 'stores the connection with the identity the token belongs to' {
            InModuleScope TestEnvironment {
                Connect-AuthentikEnvironment -BaseUrl 'https://auth.example.com/' -ApiToken $script:TestToken

                $script:AuthentikConnection.BaseUrl | Should-Be 'https://auth.example.com'
                $script:AuthentikConnection.AuthorizationHeader | Should-Be 'Bearer ak-token'
                $script:AuthentikConnection.Identity | Should-Be 'akadmin'
                $script:AuthentikConnection.AuthType | Should-Be 'ApiToken'
                $script:AuthentikConnection.Prefix | Should-Be 'ZZ-TEST-'
                $script:AuthentikConnection.SeedTag | Should-Be 'ZZ-TEST-seed'
            }
        }

        It 'never returns the Authorization header' {
            InModuleScope TestEnvironment {
                $result = Connect-AuthentikEnvironment -BaseUrl https://auth.example.com -ApiToken $script:TestToken -PassThru

                $result.PSObject.Properties.Name | Should-NotContainCollection @('AuthorizationHeader')
                ($result | ConvertTo-Json -Depth 3) | Should-NotMatchString 'ak-token'
                $result.Identity | Should-Be 'akadmin'
            }
        }

        It 'reads the record rather than asking for a token under -ServiceAccount' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikCredentialPath { 'C:\record.json' }
                Mock Import-AuthentikCredential {
                    [PSCustomObject]@{ BaseUrl = 'https://auth.example.com'; Username = 'zz-test-automation'; UserPk = 9; Token = 'svc-token'; Protection = 'DPAPI' }
                }
                Mock Invoke-AuthentikRequest { [PSCustomObject]@{ user = [PSCustomObject]@{ username = 'zz-test-automation' } } }

                Connect-AuthentikEnvironment -BaseUrl https://auth.example.com -ServiceAccount

                $script:AuthentikConnection.AuthType | Should-Be 'ServiceAccount'
                $script:AuthentikConnection.AuthorizationHeader | Should-Be 'Bearer svc-token'
                $script:AuthentikConnection.CredentialPath | Should-Be 'C:\record.json'
                Should-Invoke Import-AuthentikCredential -Times 1 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'proves the token against the current-user endpoint before storing anything' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest { throw 'Authentik GET /core/users/me/ failed with HTTP 403: Invalid token.' }

                { Connect-AuthentikEnvironment -BaseUrl https://auth.example.com -ApiToken $script:TestToken } |
                    Should-Throw -ExceptionMessage '*Could not authenticate*'

                $script:AuthentikConnection | Should-BeNull
            }
        }
    }
}
