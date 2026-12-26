#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Revoking an Okta API token is permanent. There is no restore, and no way to recreate a token
    with the same value - a replacement is a new token made by hand in the admin console. So the
    resolve step has exactly two acceptable outcomes: one match, or an error.

    The danger is concrete rather than theoretical. The tenant this module was developed against
    held two tokens, one for this work and one named "postman testing". Anything that picked the
    first match, or matched on a prefix, would eventually revoke somebody's working credential.

    The design constraint behind all of it: the module cannot identify the token it is itself
    using. /api/v1/api-tokens/current returns 404 on a standard org, and the list endpoint
    returns ids and names but never token values, so an SSWS string cannot be matched to a row.
    That is why the caller has to name one.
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


Describe 'Resolve-OktaApiToken' -Tag 'Unit', 'Private', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(
                    [PSCustomObject]@{ id = '00T4cxwlhd2fCSwol697'; name = 'claude' }
                    [PSCustomObject]@{ id = '00T4cjt31qn3RQ0tr697'; name = 'postman testing' }
                    [PSCustomObject]@{ id = '00T4dupe1'; name = 'duplicate' }
                    [PSCustomObject]@{ id = '00T4dupe2'; name = 'duplicate' }
                )
            }
        }
    }

    Context 'Core Functionality' {

        It 'resolves an exact name' {
            InModuleScope TestEnvironment {
                (Resolve-OktaApiToken -NameOrId 'claude').id | Should-Be '00T4cxwlhd2fCSwol697'
            }
        }

        It 'resolves an exact id' {
            InModuleScope TestEnvironment {
                (Resolve-OktaApiToken -NameOrId '00T4cjt31qn3RQ0tr697').name | Should-Be 'postman testing'
            }
        }

        It 'matches a name case-insensitively' {
            InModuleScope TestEnvironment {
                (Resolve-OktaApiToken -NameOrId 'CLAUDE').id | Should-Be '00T4cxwlhd2fCSwol697'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses a name that matches more than one token' {
            # Never "pick the first". Two tokens can share a name, and the wrong one is unrecoverable.
            InModuleScope TestEnvironment {
                { Resolve-OktaApiToken -NameOrId 'duplicate' } | Should-Throw -ExceptionMessage '*matches 2*'
            }
        }

        It 'refuses a name that matches nothing, and says what does exist' {
            InModuleScope TestEnvironment {
                { Resolve-OktaApiToken -NameOrId 'nosuchtoken' } |
                    Should-Throw -ExceptionMessage '*postman testing*'
            }
        }

        It 'does not match on a prefix' {
            # 'claud' must not resolve to 'claude'. A near miss here deletes a credential.
            InModuleScope TestEnvironment {
                { Resolve-OktaApiToken -NameOrId 'claud' } | Should-Throw -ExceptionMessage "*No API token matches 'claud'*"
            }
        }

        It 'does not treat a wildcard as a wildcard' {
            InModuleScope TestEnvironment {
                { Resolve-OktaApiToken -NameOrId '*' } | Should-Throw -ExceptionMessage "*No API token matches '[*]'*"
            }
        }

        It 'reports plainly when the org has no tokens at all' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { @() }
                { Resolve-OktaApiToken -NameOrId 'anything' } | Should-Throw -ExceptionMessage '*no API tokens*'
            }
        }
    }
}
