#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The Authentik snapshot reader behind Compare-TestEnvironment. It reads the users the way
    teardown finds them and reduces each to the identity every provider's reader returns, so the
    same person has the same key in each. The key is the username, and the one name field is the
    display name, because Authentik stores no parts.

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

Describe 'Get-AuthentikIdentitySnapshot' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'Authentik keys by the username and keeps the one name field as the display name' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; Prefix = 'ZZ-TEST-' } }
                Mock Get-AuthentikSeededObject { @([PSCustomObject]@{ pk = 1; username = 'jnino'; name = 'José Niño'; is_active = $true }) }
                $snapshot = Get-AuthentikIdentitySnapshot
                $snapshot | Should-HaveType 'AuthentikIdentitySnapshot'
                $snapshot.Identities[0].Key | Should-Be 'jnino'
                $snapshot.Identities[0].DisplayName | Should-Be 'José Niño'
                $snapshot.Identities[0].GivenName | Should-BeNull
                $snapshot.Target | Should-Be 'https://auth.example.com'
            }
        }
    }
}
