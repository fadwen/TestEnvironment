#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the function that reads the key of a seed row out of a UPN. The seed makes the UPN of most
    users, and Entra makes the one of an invited guest out of the address, so there are two forms.
#>

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'ConvertFrom-EntraSeedUpn' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'gives <Expected> for <Case>' -ForEach @(
            @{ Case = 'a user the seed named'; Upn = 'ZZ-TEST-jnino@contoso.com'; Expected = 'jnino' }
            @{ Case = 'a UPN that Graph gives in lower case'; Upn = 'zz-test-jnino@contoso.com'; Expected = 'jnino' }
            @{ Case = 'an invited guest'; Upn = 'zz-test-gmember_example.com#EXT#@contoso.com'; Expected = 'gmember' }
            @{ Case = 'a key with an underscore'; Upn = 'ZZ-TEST-a_b@contoso.com'; Expected = 'a_b' }
            @{ Case = 'an invited key with one'; Upn = 'zz-test-a_b_example.com#ext#@contoso.com'; Expected = 'a_b' }
            @{ Case = 'a user without the prefix'; Upn = 'admin@contoso.com'; Expected = 'admin' }
            @{ Case = 'no UPN at all'; Upn = $null; Expected = '' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Upn = $Upn; Expected = $Expected } {
                param($Upn, $Expected)
                ConvertFrom-EntraSeedUpn -UserPrincipalName $Upn -Prefix 'ZZ-TEST-' | Should-BeString $Expected
            }
        }
    }
}
