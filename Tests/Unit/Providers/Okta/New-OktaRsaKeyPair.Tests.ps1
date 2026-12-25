#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The key pair behind the service app. Pinned: the private members never reach the public JWK,
    which is what is sent to Okta, and both halves carry the same key id.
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

Describe 'New-OktaRsaKeyPair' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'keeps the private members out of the public JWK' {
            # The public JWK is sent to Okta. A private member leaking into it would publish the
            # signing key, and the request would still succeed, so nothing else would notice.
            InModuleScope TestEnvironment {
                $keyPair = New-OktaRsaKeyPair -KeySize 2048
                $keyPair | Should-HaveType 'OktaRsaKeyPair'

                foreach ($secret in @('d', 'p', 'q', 'dp', 'dq', 'qi')) {
                    $keyPair.PublicJwk.Contains($secret) | Should-BeFalse
                }
            }
        }

        It 'produces a key of the size that was asked for' {
            InModuleScope TestEnvironment {
                (New-OktaRsaKeyPair -KeySize 2048).KeySize | Should-Be 2048
            }
        }

        It 'gives both halves the same key id' {
            InModuleScope TestEnvironment {
                $keyPair = New-OktaRsaKeyPair -KeySize 2048
                $keyPair.PrivateJwk.kid | Should-Be $keyPair.PublicJwk.kid
            }
        }
    }
}
