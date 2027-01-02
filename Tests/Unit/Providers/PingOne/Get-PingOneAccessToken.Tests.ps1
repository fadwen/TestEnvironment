#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The token is the client credentials grant against the environment that the worker lives in, with the
    id and the secret as Basic. It is reused until a minute before it expires.

    Everything is mocked. The environment is never reached.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-PingOneAccessToken' -Tag 'Unit', 'Public', 'Safety' {

    Context 'Core Functionality' {

        It 'asks the home environment of the worker, with the id and secret as Basic, once' {
            InModuleScope TestEnvironment {
                $connection = @{
                    AuthHost = 'auth.pingone.example'; AuthEnvironmentId = 'environment-1'; ClientId = 'abc'
                    ClientSecret = ConvertTo-TestSecureString -PlainText 'example'
                    AccessToken = $null; TokenExpiresUtc = $null
                }
                Mock Invoke-TestWebRequest {
                    [PSCustomObject]@{ StatusCode = 200; Content = '{"access_token":"tok","expires_in":3600}' }
                }

                Get-PingOneAccessToken -Connection $connection -AsPlainText | Should-Be 'tok'
                # Reused until a minute before it expires.
                Get-PingOneAccessToken -Connection $connection -AsPlainText | Should-Be 'tok'

                Should-Invoke Invoke-TestWebRequest -Times 1 -Exactly -ExclusiveFilter {
                    $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('abc:example'))
                    $Uri -eq 'https://auth.pingone.example/environment-1/as/token' -and $Method -eq 'POST' -and
                    $Body -eq 'grant_type=client_credentials' -and $Headers.Authorization -eq "Basic $basic"
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'quotes the refusal with one period, and says what it can mean' {
            InModuleScope TestEnvironment {
                $connection = @{
                    AuthHost = 'auth.pingone.example'; AuthEnvironmentId = 'environment-1'; ClientId = 'abc'
                    ClientSecret = ConvertTo-TestSecureString -PlainText 'example'
                    AccessToken = $null; TokenExpiresUtc = $null
                }
                Mock Get-PingOneErrorDetail { [PSCustomObject]@{ Summary = "Invalid client credentials.`r`n" } }
                Mock Invoke-TestWebRequest { throw 'HTTP 401' }

                { Get-PingOneAccessToken -Connection $connection } | Should-Throw -ExceptionMessage (
                    'Could not get a PingOne access token from https://auth.pingone.example/environment-1/as/token: ' +
                    'Invalid client credentials. An invalid_client here*')
            }
        }
    }
}
