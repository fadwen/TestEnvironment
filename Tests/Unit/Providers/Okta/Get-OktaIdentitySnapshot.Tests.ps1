#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The Okta snapshot reader behind Compare-TestEnvironment. It reads the users the way
    teardown finds them and reduces each to the identity every provider's reader returns, so the
    same person has the same key in each. The key is the local part of the login, and only an ACTIVE
    user counts as enabled.

    Everything is mocked. No directory is reached.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OktaIdentitySnapshot' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'Okta keys by the local part of the login and calls only ACTIVE enabled' {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB'; EmailDomain = 'oktalab.example.com' } }
                Mock Get-OktaSeededUser { @(
                        [PSCustomObject]@{ id = 'u1'; status = 'ACTIVE'; profile = [PSCustomObject]@{ login = 'jnino@oktalab.example.com'; displayName = 'José Niño'; firstName = 'José'; lastName = 'Niño' } }
                        [PSCustomObject]@{ id = 'u2'; status = 'SUSPENDED'; profile = [PSCustomObject]@{ login = 'mbell@oktalab.example.com'; displayName = 'Marcus Bell'; firstName = 'Marcus'; lastName = 'Bell' } }
                    ) }
                $snapshot = Get-OktaIdentitySnapshot
                $snapshot | Should-HaveType 'OktaIdentitySnapshot'
                @($snapshot.Identities | ForEach-Object { $_.Key }) | Should-BeCollection @('jnino', 'mbell')
                @($snapshot.Identities | ForEach-Object { $_.Enabled }) | Should-BeCollection @($true, $false)
                $snapshot.Identities[0].Surname | Should-Be 'Niño'
            }
        }
    }
}
