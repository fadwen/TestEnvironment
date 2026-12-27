#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $testRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $moduleRoot = Split-Path -Path $testRoot -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Test-EntraExternalUser' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'answers <Expected> for <Case>' -ForEach @(
            @{ Case = 'an employee'; Type = 'Member'; Upn = 'ZZ-TEST-jnino@lab.example.com'; Expected = $false }
            @{ Case = 'an invited guest'; Type = 'Guest'; Upn = 'zz-test-g_example.com#EXT#@lab.example.com'
                Expected = $true
            }
            @{ Case = 'a guest converted to a member'; Type = 'Member'
                Upn = 'zz-test-g_example.com#ext#@lab.example.com'; Expected = $true
            }
            @{ Case = 'a guest created in the tenant'; Type = 'Guest'; Upn = 'ZZ-TEST-g@lab.example.com'
                Expected = $true
            }
            @{ Case = 'a user without a type'; Type = $null; Upn = 'ZZ-TEST-g@lab.example.com'; Expected = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type; Upn = $Upn; Expected = $Expected } {
                param($Type, $Upn, $Expected)
                $user = [PSCustomObject]@{ userType = $Type; userPrincipalName = $Upn }
                Test-EntraExternalUser -User $user | Should-Be $Expected
            }
        }
    }
}
