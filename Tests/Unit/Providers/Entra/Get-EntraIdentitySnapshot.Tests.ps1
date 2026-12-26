#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The Entra snapshot reader behind Compare-TestEnvironment. It reads the users the way
    teardown finds them and reduces each to the identity every provider's reader returns, so the
    same person has the same key in each. The key is the UPN without the seed prefix and the domain,
    and guests are left out, because Entra makes their login up and it
    matches nobody elsewhere.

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

Describe 'Get-EntraIdentitySnapshot' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'Entra strips the prefix and suffix from the UPN and leaves every external identity out' {
            InModuleScope TestEnvironment {
                Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; UpnSuffix = 'lab.example.com' } }
                Mock Get-EntraSeedMarker { [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; UpnSuffix = 'lab.example.com' } }
                Mock Get-EntraSeededObject { @(
                        [PSCustomObject]@{ id = 'u1'; userPrincipalName = 'ZZ-TEST-JNino@lab.example.com'; displayName = 'José Niño'; givenName = 'José'; surname = 'Niño'; accountEnabled = $true; userType = 'Member' }
                        [PSCustomObject]@{ id = 'g1'; userPrincipalName = 'guest_example.com#EXT#@lab.example.com'; displayName = 'Guest'; accountEnabled = $true; userType = 'Guest' }
                        [PSCustomObject]@{
                            id = 'g2'; userPrincipalName = 'zz-test-gconverted_example.com#EXT#@lab.example.com'
                            displayName = 'Converted'; accountEnabled = $true; userType = 'Member'
                        }
                        [PSCustomObject]@{
                            id = 'g3'; userPrincipalName = 'ZZ-TEST-glocal@lab.example.com'
                            displayName = 'Local'; accountEnabled = $true; userType = 'Guest'
                        }
                    ) }
                $snapshot = Get-EntraIdentitySnapshot
                $snapshot | Should-HaveType 'EntraIdentitySnapshot'
                @($snapshot.Identities).Count | Should-Be 1
                $snapshot.Identities[0].Key | Should-Be 'jnino'
                $snapshot.Identities[0].DisplayName | Should-Be 'José Niño'
                $snapshot.Identities[0].Surname | Should-Be 'Niño'
                $snapshot.Target | Should-Be 'tenant-1'
            }
        }
    }
}
