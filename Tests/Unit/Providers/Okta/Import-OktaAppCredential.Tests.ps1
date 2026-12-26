#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What is done with a credential file that Export-OktaAppCredential would not write today. The
    version 1 file from before this module encrypted anything is still read, with a warning,
    because refusing it would strand an environment seeded with an earlier build. A file whose
    parts disagree is refused before it is used. That a good file comes back unchanged is proved
    by the round trips in Export-OktaAppCredential.Tests.ps1.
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

Describe 'Import-OktaAppCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Jwk = [ordered]@{
                kty = 'RSA'; kid = 'test-kid'; alg = 'RS256'
                e = 'AQAB'; n = 'bW9kdWx1cw'; d = 'U0VDUkVUS0VZTUFURVJJQUw'
                p = 'cA'; q = 'cQ'; dp = 'ZHA'; dq = 'ZHE'; qi = 'cWk'
            }
        }
    }

    Context 'Core Functionality' {

        It 'still reads a schema version 1 file, and says it should be replaced' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'legacy.json'
                $legacy = [ordered]@{
                    schemaVersion = 1
                    orgUrl = 'https://trial-1.okta.com'
                    clientId = '0oaLEGACY'
                    appId = '0oaLEGACY'
                    label = 'Lab'
                    scopes = @('okta.users.manage')
                    privateJwk = $script:Jwk
                }
                Set-Content -Path $path -Value ($legacy | ConvertTo-Json -Depth 10)

                $warnings = @()
                $read = Import-OktaAppCredential -Path $path -WarningVariable warnings -WarningAction SilentlyContinue
                $read | Should-HaveType 'OktaAppCredential'

                $read.privateJwk.d | Should-Be 'U0VDUkVUS0VZTUFURVJJQUw'
                $read.protection | Should-Be 'None'
                @($warnings).Count | Should-BeGreaterThan 0
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses a file whose protection method and payload disagree' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'mismatch.json'
                Set-Content -Path $path -Value (@{
                        schemaVersion = 2
                        orgUrl = 'https://trial-1.okta.com'
                        clientId = '0oaX'
                        appId = '0oaX'
                        protection = 'DPAPI'
                    } | ConvertTo-Json)

                { Import-OktaAppCredential -Path $path } | Should-Throw -ExceptionMessage '*no protected key*'
            }
        }

        It 'refuses a SecretStore pointer that names no vault' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'novault.json'
                Set-Content -Path $path -Value (@{
                        schemaVersion = 2
                        orgUrl = 'https://trial-1.okta.com'
                        clientId = '0oaX'
                        appId = '0oaX'
                        protection = 'SecretStore'
                    } | ConvertTo-Json)

                { Import-OktaAppCredential -Path $path } |
                    Should-Throw -ExceptionMessage '*does not name the vault*'
            }
        }
    }
}
