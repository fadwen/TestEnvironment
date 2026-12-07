#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Regression tests for the licence check, which is the gate the whole module is shaped
    around.

    The defect these exist for was found by running the module against a real tenant twice.
    The check compared the required slots against Available, which counts every non-deprovisioned
    user including the eight this module had just created. So once a seed succeeded, the
    tenant sat at 10/10 and a second run was refused - even though re-running creates nothing
    new, because New-OktaUser updates an existing login rather than duplicating it.

    That made the module unable to re-run against the environment it had itself built, which
    is precisely the situation you are in when a seed fails halfway and you want to fix the
    cause and try again.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-OktaUserHeadroom' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-000000.okta.com'
                    AuthorizationHeader = 'SSWS test'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    ActiveUserLimit = 10
                }
            }
        }
    }

    It 'counts every listed user against the limit' {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(1..4 | ForEach-Object {
                        [PSCustomObject]@{ id = "u$_"; profile = [PSCustomObject]@{ login = "real$_@contoso.com" } }
                    })
            }

            $headroom = Get-OktaUserHeadroom -ActiveUserLimit 10
            $headroom.InUse | Should-Be 4
            $headroom.Available | Should-Be 6
        }
    }

    It 'treats already-seeded users as reusable rather than as consumed headroom' {
        # The regression. Eight seeded users plus two real ones is a full tenant, but re-seeding
        # those same eight needs no new slot at all.
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(
                    @(1..8 | ForEach-Object {
                            [PSCustomObject]@{
                                id = "s$_"
                                profile = [PSCustomObject]@{
                                    login = "seed$_@oktalab.example.com"
                                    labSeedTag = 'OKTALAB-seed'
                                }
                            }
                        })
                    [PSCustomObject]@{ id = 'a1'; profile = [PSCustomObject]@{ login = 'admin@contoso.com' } }
                    [PSCustomObject]@{ id = 'a2'; profile = [PSCustomObject]@{ login = 'other@contoso.com' } }
                )
            }

            $headroom = Get-OktaUserHeadroom -ActiveUserLimit 10

            $headroom.InUse | Should-Be 10
            $headroom.Available | Should-Be 0
            $headroom.SeededInUse | Should-Be 8
            $headroom.AvailableForSeed | Should-Be 8
        }
    }

    It 'counts a user by the seed tag alone, whatever its login' {
        # A seeded user whose login was changed afterwards is still this module's.
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(
                    [PSCustomObject]@{
                        id = 's1'
                        profile = [PSCustomObject]@{ login = 'renamed@contoso.com'; labSeedTag = 'OKTALAB-seed' }
                    }
                    [PSCustomObject]@{ id = 'a1'; profile = [PSCustomObject]@{ login = 'admin@contoso.com' } }
                )
            }

            $headroom = Get-OktaUserHeadroom -ActiveUserLimit 10

            $headroom.InUse | Should-Be 2
            $headroom.SeededInUse | Should-Be 1
            $headroom.AvailableForSeed | Should-Be 9
        }
    }

    It 'counts a user by the seed email domain alone, in any letter case, when it has no tag' {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(
                    [PSCustomObject]@{
                        id = 's1'
                        profile = [PSCustomObject]@{ login = 'Seed1@OktaLab.Example.com' }
                    }
                    [PSCustomObject]@{ id = 'a1'; profile = [PSCustomObject]@{ login = 'admin@contoso.com' } }
                )
            }

            $headroom = Get-OktaUserHeadroom -ActiveUserLimit 10

            $headroom.InUse | Should-Be 2
            $headroom.SeededInUse | Should-Be 1
            $headroom.AvailableForSeed | Should-Be 9
        }
    }

    It 'does not credit somebody else`s users as reusable' {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(
                    [PSCustomObject]@{ id = 'a1'; profile = [PSCustomObject]@{ login = 'admin@contoso.com' } }
                    [PSCustomObject]@{
                        id = 'o1'
                        profile = [PSCustomObject]@{ login = 'x@otherlab.example.com'; labSeedTag = 'CONTOSO-seed' }
                    }
                )
            }

            $headroom = Get-OktaUserHeadroom -ActiveUserLimit 10
            $headroom.SeededInUse | Should-Be 0
            $headroom.AvailableForSeed | Should-Be 8
        }
    }

    It 'never reports negative headroom on an over-subscribed tenant' {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(1..15 | ForEach-Object {
                        [PSCustomObject]@{ id = "u$_"; profile = [PSCustomObject]@{ login = "real$_@contoso.com" } }
                    })
            }

            (Get-OktaUserHeadroom -ActiveUserLimit 10).Available | Should-Be 0
        }
    }
}

Describe 'Test-OktaPrerequisite licence gate' -Tag 'Unit', 'Private' {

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
