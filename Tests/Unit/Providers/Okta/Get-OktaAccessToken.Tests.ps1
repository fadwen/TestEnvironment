#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The token request is short but every part of it is load-bearing, and every failure it can
    produce looks the same from the outside: Okta answers 401 invalid_client and says nothing
    about which part was wrong.

    Two of these are worth more than the rest:

    - The audience and the endpoint must be the ORG authorisation server. A token from
      /oauth2/default/v1/token is issued perfectly happily and then rejected by every
      management API call, which sends you looking at scopes and roles instead of the URL.
    - The request must carry NO Authorization header. The client assertion in the body is the
      credential; sending both makes Okta reject it.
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


Describe 'Get-OktaAccessToken' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Import-OktaAppCredential {
                [PSCustomObject]@{
                    orgUrl = 'https://trial-1.okta.com'
                    clientId = '0oaCLIENT'
                    appId = '0oaCLIENT'
                    label = 'Lab'
                    scopes = @('okta.users.manage', 'okta.groups.manage')
                    protection = 'DPAPI'
                    privateJwk = [PSCustomObject]@{ kid = 'k'; d = 'x' }
                }
            }
            Mock New-OktaClientAssertion { 'HEADER.PAYLOAD.SIGNATURE' }
            Mock Get-OktaCredentialPath { '/tmp/fake.serviceapp.json' }
            Mock Invoke-OktaRequest {
                [PSCustomObject]@{
                    access_token = 'eyJACCESS'
                    token_type = 'Bearer'
                    scope = 'okta.users.manage okta.groups.manage'
                    expires_in = 3600
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'locates the record from the connected org when -CredentialPath is only white space' {
            # A path of spaces is not a path: it once went to the import as it was given.
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-9.okta.com' } }

                $null = Get-OktaAccessToken -CredentialPath '   '

                Should-Invoke Get-OktaCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $OrgUrl -eq 'https://trial-9.okta.com'
                }
            }
        }

        It 'lets the path helper decide a padded -CredentialPath, and reads the path it returns' {
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath '  C:\elsewhere\x.json  '

                Should-Invoke Get-OktaCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '  C:\elsewhere\x.json  '
                }
                Should-Invoke Import-OktaAppCredential -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/tmp/fake.serviceapp.json'
                }
            }
        }

        It 'posts to the org authorisation server, not the default one' {
            # /oauth2/default/v1/token issues a token that every management call then rejects.
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath 'x'

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/oauth2/v1/token'
                }
            }
        }

        It 'signs the assertion for the token endpoint as audience' {
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath 'x'

                Should-Invoke New-OktaClientAssertion -Times 1 -Exactly -ParameterFilter {
                    $Audience -eq 'https://trial-1.okta.com/oauth2/v1/token' -and
                    $ClientId -eq '0oaCLIENT'
                }
            }
        }

        It 'sends no Authorization header' {
            # The assertion in the body IS the credential. Sending both makes Okta reject it, and
            # passing an explicit connection is also what stops this recursing through
            # Get-OktaConnection when that function renews an expiring token.
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath 'x'

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $null -eq $Connection.AuthorizationHeader
                }
            }
        }

        It 'sends a form-encoded client_credentials grant with the assertion' {
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath 'x'

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $ContentType -eq 'application/x-www-form-urlencoded' -and
                    $Body -match 'grant_type=client_credentials' -and
                    $Body -match 'client_assertion=HEADER\.PAYLOAD\.SIGNATURE' -and
                    $Body -match ('client_assertion_type=urn%3Aietf%3Aparams%3Aoauth%3A' +
                        'client-assertion-type%3Ajwt-bearer')
                }
            }
        }

        It 'requests the scopes recorded on the credential, space separated and encoded' {
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath 'x'

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Body -match 'scope=okta\.users\.manage%20okta\.groups\.manage'
                }
            }
        }

        It 'lets -Scope narrow the request below what the app holds' {
            InModuleScope TestEnvironment {
                $null = Get-OktaAccessToken -CredentialPath 'x' -Scope 'okta.users.read'

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Body -match 'scope=okta\.users\.read' -and $Body -notmatch 'groups'
                }
            }
        }

        It 'returns a typed result with the expiry computed from expires_in' {
            InModuleScope TestEnvironment {
                $before = [DateTime]::UtcNow
                $t = Get-OktaAccessToken -CredentialPath 'x'
                $t | Should-HaveType 'OktaAccessToken'

                $t.AccessToken | Should-Be 'eyJACCESS'
                $t.TokenType | Should-Be 'Bearer'
                @($t.Scopes) | Should-BeCollection @('okta.users.manage', 'okta.groups.manage')
                $t.ClientId | Should-Be '0oaCLIENT'
                $t.ExpiresUtc | Should-BeGreaterThan $before.AddSeconds(3500)
            }
        }

        It 'returns just the string with -AsPlainText' {
            # Deliberately not the default: the object carries context, the bare string is a live
            # bearer credential and nothing else.
            InModuleScope TestEnvironment {
                $t = Get-OktaAccessToken -CredentialPath 'x' -AsPlainText
                $t | Should-Be 'eyJACCESS'
                $t | Should-HaveType ([string])
            }
        }

        It 'falls back to the connected org when only a connection is available' {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-9.okta.com' } }

                $null = Get-OktaAccessToken

                Should-Invoke Get-OktaCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $OrgUrl -eq 'https://trial-9.okta.com'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'throws when the token endpoint returns no access_token' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { [PSCustomObject]@{ token_type = 'Bearer' } }

                { Get-OktaAccessToken -CredentialPath 'x' } |
                    Should-Throw -ExceptionMessage '*no access_token*'
            }
        }

        It 'throws when the credential records no scopes and none were passed' {
            # Asking for nothing yields a token that is authorised for nothing, which fails later
            # and further away.
            InModuleScope TestEnvironment {
                Mock Import-OktaAppCredential {
                    [PSCustomObject]@{
                        orgUrl = 'https://trial-1.okta.com'; clientId = '0oaX'; appId = '0oaX'
                        scopes = @(); privateJwk = [PSCustomObject]@{ kid = 'k'; d = 'x' }
                    }
                }

                { Get-OktaAccessToken -CredentialPath 'x' } |
                    Should-Throw -ExceptionMessage '*records no scopes*'
            }
        }

        It 'throws with guidance when there is nothing to locate the credential by' {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { $null }

                { Get-OktaAccessToken } | Should-Throw -ExceptionMessage '*connect first*'
            }
        }
    }
}
