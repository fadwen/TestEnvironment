#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The FreeIPA snapshot reader behind Compare-TestEnvironment. It reads the users the way
    teardown finds them and reduces each to the identity every provider's reader returns, so the
    same person has the same key in each. The key is the uid. The values arrive as lists and are
    unwrapped, and the lock flag is the inverse of enabled.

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

Describe 'Get-FreeIPAIdentitySnapshot' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'FreeIPA reads the detail, unwraps the lists, and reads the lock flag as the inverse of enabled' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-' } }
                Mock Get-FreeIPASeededObject { @(
                        [PSCustomObject]@{ uid = @('jnino'); displayname = @('José Niño'); givenname = @('José'); sn = @('Niño'); nsaccountlock = $false }
                        [PSCustomObject]@{ uid = @('talvarez'); displayname = @('Tomás Álvarez'); givenname = @('Tomás'); sn = @('Álvarez'); nsaccountlock = $true }
                    ) }
                $snapshot = Get-FreeIPAIdentitySnapshot
                $snapshot | Should-HaveType 'FreeIPAIdentitySnapshot'
                @($snapshot.Identities | ForEach-Object { $_.Key }) | Should-BeCollection @('jnino', 'talvarez')
                @($snapshot.Identities | ForEach-Object { $_.Enabled }) | Should-BeCollection @($true, $false)
                $snapshot.Identities[0].DisplayName | Should-Be 'José Niño'
                Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Users' -and $Detail }
            }
        }
    }
}
