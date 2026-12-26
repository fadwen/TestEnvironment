#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The AD snapshot reader behind Compare-TestEnvironment. It reads the users the way
    teardown finds them and reduces each to the identity every provider's reader returns, so the
    same person has the same key in each. The key is the SAM account name. Only tagged users
    under the seed OU are read, and none when that OU is gone.

    Everything is mocked. No directory is reached.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-ADIdentitySnapshot' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'AD keys by the SAM account name, reads only the tagged users under the seed OU, and reads none when the OU is gone' {
            InModuleScope TestEnvironment {
                Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                Mock Get-ADTestSeedMarker { [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed' } }
                Mock Get-ADOrganizationalUnit { @([PSCustomObject]@{ Name = 'ZZ-TEST-TestData' }) }
                Mock Get-ADUser { @(
                        [PSCustomObject]@{ SamAccountName = 'JoseN'; DisplayName = 'José Niño'; GivenName = 'José'; Surname = 'Niño'; Enabled = $true; adminDescription = 'ZZ-TEST-seed' }
                        [PSCustomObject]@{ SamAccountName = 'intruder'; DisplayName = 'Not Ours'; Enabled = $true; adminDescription = $null }
                    ) }
                $snapshot = Get-ADIdentitySnapshot -WarningAction SilentlyContinue
                $snapshot | Should-HaveType 'ADIdentitySnapshot'
                @($snapshot.Identities | ForEach-Object { $_.Key }) | Should-BeCollection @('josen')
                $snapshot.Target | Should-Be 'contoso.com'
                Should-Invoke Get-ADUser -Times 1 -Exactly -ParameterFilter { $SearchBase -eq 'OU=Users,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }

                Mock Get-ADOrganizationalUnit { @() }
                @((Get-ADIdentitySnapshot).Identities) | Should-BeCollection -Count 0
            }
        }
    }
}
