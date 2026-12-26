#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The service app credential file: no readable key material on disk by default, the protection
    method recorded as used, an exact round trip through Import-OktaAppCredential, and a key that
    still signs afterwards. What Import does with a file it cannot trust is in its own suite.
#>

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
}

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')

    $script:Scratch = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "okta-cred-$([Guid]::NewGuid())"
    New-Item -ItemType Directory -Path $script:Scratch -Force | Out-Null

    # Inside InModuleScope, $script: resolves to the MODULE's scope rather than this file's, so
    # the path has to be pushed across explicitly. Reading $script:Scratch in there without this
    # silently yields $null, which surfaces as "cannot bind argument to parameter 'Path'".
    InModuleScope TestEnvironment -Parameters @{ ScratchPath = $script:Scratch } {
        param($ScratchPath)
        $script:Scratch = $ScratchPath
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Jwk', 'Scratch'
        )
    }

    Remove-Item -Path $script:Scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Export-OktaAppCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:Jwk = [ordered]@{
                kty = 'RSA'; kid = 'test-kid'; alg = 'RS256'
                e = 'AQAB'; n = 'bW9kdWx1cw'; d = 'U0VDUkVUS0VZTUFURVJJQUw'
                p = 'cA'; q = 'cQ'; dp = 'ZHA'; dq = 'ZHE'; qi = 'cWk'
            }
        }
    }

    Context 'Core Functionality' {

        It 'writes no readable key material to disk by default' {
            # The whole point of the change. Anyone who can read the file must not be able to read
            # the key out of it.
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'default.json'
                $credentialArgs = @{
                    Path = $path
                    OrgUrl = 'https://trial-1.okta.com'
                    ClientId = '0oaTEST'
                    AppId = '0oaTEST'
                    Label = 'Lab'
                    Scopes = @('okta.users.manage')
                    PrivateJwk = $script:Jwk
                    Confirm = $false
                }
                $null = Export-OktaAppCredential @credentialArgs

                $raw = Get-Content -Path $path -Raw
                $raw.Contains('U0VDUkVUS0VZTUFURVJJQUw') | Should-BeFalse
                $raw.Contains('"d"') | Should-BeFalse
            }
        }

        It 'records the protection method it actually used' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'method.json'
                $credentialArgs = @{
                    Path = $path
                    OrgUrl = 'https://trial-1.okta.com'
                    ClientId = '0oaTEST'
                    AppId = '0oaTEST'
                    Label = 'Lab'
                    Scopes = @('okta.users.manage')
                    PrivateJwk = $script:Jwk
                    Confirm = $false
                }
                $result = Export-OktaAppCredential @credentialArgs
                $result | Should-HaveType 'OktaAppCredentialFile'

                $stored = Get-Content -Path $path -Raw | ConvertFrom-Json
                $stored.schemaVersion | Should-Be 2
                $stored.protection | Should-Be $result.Protection
            }
        }

        It 'round-trips the key through the file unchanged' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'roundtrip.json'
                $credentialArgs = @{
                    Path = $path
                    OrgUrl = 'https://trial-1.okta.com'
                    ClientId = '0oaTEST'
                    AppId = '0oaTEST'
                    Label = 'Lab'
                    Scopes = @('okta.users.manage')
                    PrivateJwk = $script:Jwk
                    Confirm = $false
                }
                $null = Export-OktaAppCredential @credentialArgs

                $read = Import-OktaAppCredential -Path $path

                $read.privateJwk.d | Should-Be 'U0VDUkVUS0VZTUFURVJJQUw'
                $read.privateJwk.kid | Should-Be 'test-kid'
                $read.clientId | Should-Be '0oaTEST'
                @($read.scopes) | Should-BeCollection @('okta.users.manage')
            }
        }

        It 'produces a key that can still sign an assertion after the round trip' {
            # The end-to-end property. Encryption that corrupts the key by a byte would pass every
            # test above and fail only against Okta, with a 401 that explains nothing.
            InModuleScope TestEnvironment {
                $keyPair = New-OktaRsaKeyPair -KeySize 2048
                $path = Join-Path -Path $script:Scratch -ChildPath 'signing.json'

                $credentialArgs = @{
                    Path = $path
                    OrgUrl = 'https://trial-1.okta.com'
                    ClientId = '0oaTEST'
                    AppId = '0oaTEST'
                    Label = 'Lab'
                    Scopes = @('okta.users.manage')
                    PrivateJwk = $keyPair.PrivateJwk
                    Confirm = $false
                }
                $null = Export-OktaAppCredential @credentialArgs

                $read = Import-OktaAppCredential -Path $path
                $assertionArgs = @{
                    PrivateJwk = $read.privateJwk
                    ClientId = '0oaTEST'
                    Audience = 'https://trial-1.okta.com/oauth2/v1/token'
                }
                $assertion = New-OktaClientAssertion @assertionArgs

                @($assertion -split '\.').Count | Should-Be 3
            }
        }

        It 'restricts the credential file to the current user' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'acl.json'
                $credentialArgs = @{
                    Path = $path
                    OrgUrl = 'https://trial-1.okta.com'
                    ClientId = '0oaTEST'
                    AppId = '0oaTEST'
                    Label = 'Lab'
                    Scopes = @('okta.users.manage')
                    PrivateJwk = $script:Jwk
                    Confirm = $false
                }
                $null = Export-OktaAppCredential @credentialArgs

                $acl = Get-Acl -Path $path
                $acl.AreAccessRulesProtected | Should-BeTrue
                @($acl.Access).Count | Should-Be 1
            }
        }
    }
}
