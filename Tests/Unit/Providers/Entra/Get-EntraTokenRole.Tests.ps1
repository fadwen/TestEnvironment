#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Reading the permissions out of an access token. The token arrives as a SecureString and its
    claims segment is decoded here. What is pinned: the type at the boundary, the two claims the
    two grant types use, and that a token that cannot be read gives no permissions and no error.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'NewToken'
        )
    }
}


Describe 'Get-EntraTokenRole' -Tag 'Unit', 'Private' {

    BeforeAll {
        InModuleScope TestEnvironment {
            # A token shaped like a JWT: three segments, the second the claims as base64url.
            $script:NewToken = {
                param([string]$ClaimsJson)
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($ClaimsJson)
                $segment = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
                ConvertTo-TestSecureString -PlainText ('header.{0}.signature' -f $segment)
            }
        }
    }

    Context 'Core Functionality' {

        It 'takes the token as a SecureString' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                (Get-Command -Name Get-EntraTokenRole).Parameters['AccessToken'].ParameterType |
                    Should-Be ([System.Security.SecureString])
            }
        }

        It 'returns the application permissions of an app-only token, sorted' {
            InModuleScope TestEnvironment {
                $token = & $script:NewToken '{"roles":["User.ReadWrite.All","Directory.Read.All"]}'

                $roles = @(Get-EntraTokenRole -AccessToken $token)

                $roles | Should-BeCollection -Count 2
                $roles[0] | Should-Be 'Directory.Read.All'
                $roles[1] | Should-Be 'User.ReadWrite.All'
            }
        }

        It 'returns the scopes of a delegated token, which carries them as one string' {
            InModuleScope TestEnvironment {
                $token = & $script:NewToken '{"scp":"User.Read Group.Read.All"}'

                $roles = @(Get-EntraTokenRole -AccessToken $token)

                $roles | Should-BeCollection -Count 2
                $roles[0] | Should-Be 'Group.Read.All'
                $roles[1] | Should-Be 'User.Read'
            }
        }

        It 'returns nothing for <Case>' -ForEach @(
            @{ Case = 'a token that is not a JWT'; Text = 'opaque-token' }
            @{ Case = 'a claims segment that is not JSON'; Text = 'header.bm90LWpzb24.signature' }
            @{ Case = 'claims with neither roles nor scopes'; Text = 'header.eyJzdWIiOiJ4In0.signature' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Text = $Text } {
                $token = ConvertTo-TestSecureString -PlainText $Text

                $roles = @(Get-EntraTokenRole -AccessToken $token -ErrorAction Stop)

                $roles | Should-BeCollection -Count 0
            }
        }
    }
}
