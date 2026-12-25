#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The licence gate. It has to count the slots this module's own users already hold as free, or
    a tenant the seed filled could never be seeded again, and still refuse a tenant that is full
    of other people's users.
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

Describe 'Test-OktaPrerequisite' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'permits a re-seed of a tenant that is full of this module`s own users' {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-000000.okta.com' } }
                Mock Get-OktaUserHeadroom {
                    [PSCustomObject]@{
                        Limit = 10; InUse = 10; Available = 0; SeededInUse = 8; AvailableForSeed = 8
                    }
                }

                Test-OktaPrerequisite -RequiredUserSlots 8 | Should-BeTrue
            }
        }
    }

    Context 'Error Handling' {

        It 'still refuses when the tenant is genuinely full of other people`s users' {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-000000.okta.com' } }
                Mock Get-OktaUserHeadroom {
                    [PSCustomObject]@{
                        Limit = 10; InUse = 10; Available = 0; SeededInUse = 0; AvailableForSeed = 0
                    }
                }

                Test-OktaPrerequisite -RequiredUserSlots 8 -ErrorAction SilentlyContinue | Should-BeFalse
            }
        }
    }
}
