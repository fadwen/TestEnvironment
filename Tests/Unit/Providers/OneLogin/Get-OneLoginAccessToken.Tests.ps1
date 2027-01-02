#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The token is the client credentials grant against the account's own host, with the id and the
    secret as Basic. It is reused until a minute before it expires.

    Everything is mocked. The account is never reached.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OneLoginAccessToken' -Tag 'Unit', 'Public', 'Safety' {

    Context 'Core Functionality' {

        It 'asks the account''s own token endpoint for client credentials, with the id and secret as Basic' {
            InModuleScope TestEnvironment {
                $connection = @{ Subdomain = 'contoso'; ApiHost = 'contoso.onelogin.com'; ClientId = 'abc'; ClientSecret = (ConvertTo-TestSecureString -PlainText 's3cret') }
                Mock Invoke-TestWebRequest { [PSCustomObject]@{ StatusCode = 200; Content = '{"access_token":"tok","expires_in":36000,"account_id":123456,"token_type":"bearer"}' } }

                Get-OneLoginAccessToken -Connection $connection -AsPlainText | Should-Be 'tok'
                $connection.AccountId | Should-Be '123456'
                Should-Invoke Invoke-TestWebRequest -Times 1 -Exactly -ParameterFilter {
                    $Uri -eq 'https://contoso.onelogin.com/auth/oauth2/v2/token' -and $Method -eq 'POST' -and $Body.grant_type -eq 'client_credentials' -and
                    $Headers.Authorization -eq ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('abc:s3cret')))
                }

                # Reused until a minute before it expires.
                $null = Get-OneLoginAccessToken -Connection $connection -AsPlainText
                Should-Invoke Invoke-TestWebRequest -Times 1 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'quotes the refusal with one period, and says what it can mean' {
            InModuleScope TestEnvironment {
                $connection = @{
                    Subdomain = 'contoso'; ApiHost = 'contoso.onelogin.com'; ClientId = 'abc'
                    ClientSecret = ConvertTo-TestSecureString -PlainText 'example'
                }
                Mock Get-OneLoginErrorDetail { [PSCustomObject]@{ Summary = "Invalid client credentials.`r`n" } }
                Mock Invoke-TestWebRequest { throw 'HTTP 401' }

                { Get-OneLoginAccessToken -Connection $connection } | Should-Throw -ExceptionMessage (
                    'Could not get a OneLogin access token from https://contoso.onelogin.com/auth/oauth2/v2/token: ' +
                    'Invalid client credentials. A 401 here means*')
            }
        }
    }
}
