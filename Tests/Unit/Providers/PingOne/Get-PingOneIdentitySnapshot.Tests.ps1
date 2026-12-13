#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The PingOne snapshot reader behind Compare-TestEnvironment. It reads the users the way
    teardown finds them and reduces each to the identity every provider's reader returns, so the
    same person has the same key in each. The key is the username without the seed prefix, and the
    display name is left absent rather than composed, because PingOne stores the parts only.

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

Describe 'Get-PingOneIdentitySnapshot' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'PingOne strips the seed prefix from the username and keeps the name as parts only' {
            InModuleScope TestEnvironment {
                Mock Get-PingOneConnection { @{ EnvironmentId = 'env-1'; Prefix = 'ZZ-TEST-' } }
                Mock Get-PingOneSeededObject { @([PSCustomObject]@{ id = 'u1'; username = 'zz-test-jnino'; name = [PSCustomObject]@{ given = 'José'; family = 'Niño' }; enabled = $false }) }
                $snapshot = Get-PingOneIdentitySnapshot
                $snapshot | Should-HaveType 'PingOneIdentitySnapshot'
                $snapshot.Provider | Should-Be 'PingOne'
                $snapshot.Target | Should-Be 'env-1'
                $snapshot.Identities[0].Key | Should-Be 'jnino'
                $snapshot.Identities[0].Login | Should-Be 'zz-test-jnino'
                $snapshot.Identities[0].DisplayName | Should-BeNull
                $snapshot.Identities[0].GivenName | Should-Be 'José'
                $snapshot.Identities[0].Enabled | Should-BeFalse
                Should-Invoke Get-PingOneSeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Users' }
            }
        }
    }
}
