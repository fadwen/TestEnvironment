#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Revoking an Okta API token is permanent. Pinned: the request names the one token it was given,
    and -WhatIf sends none.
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

Describe 'Revoke-OktaApiToken' -Tag 'Unit', 'Private', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest { $null }
        }
    }

    Context 'Core Functionality' {

        It 'deletes the token it was given' {
            InModuleScope TestEnvironment {
                $revoked = Revoke-OktaApiToken -TokenId '00T4abc' -TokenName 'bootstrap' -Confirm:$false

                $revoked | Should-BeTrue
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'DELETE' -and $Path -eq '/api/v1/api-tokens/00T4abc' -and
                    $IgnoreStatus -contains 404
                }
            }
        }

        It 'revokes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $revoked = Revoke-OktaApiToken -TokenId '00T4abc' -TokenName 'bootstrap' -WhatIf

                $revoked | Should-BeFalse
                Should-NotInvoke Invoke-OktaRequest
            }
        }
    }
}
