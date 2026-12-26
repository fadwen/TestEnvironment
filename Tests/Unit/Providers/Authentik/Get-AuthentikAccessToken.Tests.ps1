#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The token is the one secret the session holds. It comes back as a SecureString unless plain
    text is asked for by name, and is read from the record when the session runs as the service
    account or is not connected.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-AuthentikAccessToken' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Import-AuthentikCredential {
                [PSCustomObject]@{ BaseUrl = 'https://auth.example.com'; Username = 'zz-test-automation'; UserPk = 42; Token = 'RECORD-TOKEN'; Protection = 'DPAPI'; VaultName = $null; SecretName = $null; CreatedUtc = $null; Path = $Path }
            }
            Mock Get-AuthentikCredentialPath { 'C:\record.json' }
        }
    }

    Context 'Core Functionality' {

        It 'takes a -CredentialPath of only white space as not given, and returns the session token' {
            # A blank path once forced the record to be read, from the path derived from the URL.
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer SESSION-TOKEN'; AuthType = 'ApiToken'; Identity = 'akadmin'; CredentialPath = $null } }

                Get-AuthentikAccessToken -CredentialPath '   ' -AsPlainText | Should-Be 'SESSION-TOKEN'
                Should-NotInvoke Import-AuthentikCredential
            }
        }

        It 'keeps the record path the connection was made with when -CredentialPath is only white space' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer SESSION-TOKEN'; AuthType = 'ServiceAccount'; Identity = 'zz-test-automation'; CredentialPath = 'C:\custom.json' } }

                $null = Get-AuthentikAccessToken -CredentialPath '   '

                Should-Invoke Get-AuthentikCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq 'C:\custom.json'
                }
            }
        }

        It 'lets the path helper decide a padded -CredentialPath' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { $null }

                $null = Get-AuthentikAccessToken -BaseUrl 'https://auth.example.com' -CredentialPath '  C:\x.json  '

                Should-Invoke Get-AuthentikCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '  C:\x.json  '
                }
            }
        }

        It 'returns the session token as a SecureString, and as text only when asked by name' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer SESSION-TOKEN'; AuthType = 'ApiToken'; Identity = 'akadmin'; CredentialPath = $null } }

                $t = Get-AuthentikAccessToken
                ($t.Token -is [System.Security.SecureString]) | Should-BeTrue
                $t.Identity | Should-Be 'akadmin'
                ($t | ConvertTo-Json -Depth 3) | Should-NotMatchString 'SESSION-TOKEN'

                Get-AuthentikAccessToken -AsPlainText | Should-Be 'SESSION-TOKEN'
                Should-NotInvoke Import-AuthentikCredential
            }
        }

        It 'reads the record when the session runs as the service account' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer SESSION-TOKEN'; AuthType = 'ServiceAccount'; Identity = 'zz-test-automation'; CredentialPath = $null } }

                $t = Get-AuthentikAccessToken
                $t.AuthType | Should-Be 'ServiceAccount'
                $t.CredentialPath | Should-Be 'C:\record.json'
                Get-AuthentikAccessToken -AsPlainText | Should-Be 'RECORD-TOKEN'
            }
        }

        It 'reads the record for a named instance when not connected' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { $null }

                Get-AuthentikAccessToken -BaseUrl 'https://auth.example.com' -AsPlainText | Should-Be 'RECORD-TOKEN'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses with no connection and no instance named' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { $null }

                { Get-AuthentikAccessToken } | Should-Throw -ExceptionMessage '*Not connected*'
            }
        }
    }
}
