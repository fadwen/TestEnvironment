#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one place the seed's zones are derived, which every command that creates, proves or
    removes one asks. Pinned: both names come from the prefix, the realm's domain and the seed
    subnet, and a connection with no domain is refused rather than given a zone at the root.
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


Describe 'Get-FreeIPASeedZone' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'derives both zones from the prefix, the domain and the seed subnet, and the contact from the forward zone' {
            InModuleScope TestEnvironment {
                $zone = Get-FreeIPASeedZone -Connection @{ Prefix = 'ZZ-TEST-'; Domain = 'ipa.example.com' }
                $zone.Forward | Should-Be 'zz-test-lab.ipa.example.com'
                $zone.Reverse | Should-Be '213.10.in-addr.arpa.'
                $zone.Subnet | Should-Be '10.213.0.0/16'
                $zone.Contact | Should-Be 'hostmaster.zz-test-lab.ipa.example.com.'
                (Get-FreeIPASeedZone -Connection @{ Prefix = 'AB-'; Domain = 'corp.example.org' }).Forward | Should-Be 'ab-lab.corp.example.org'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses a connection with no domain' {
            InModuleScope TestEnvironment {
                { Get-FreeIPASeedZone -Connection @{ Prefix = 'ZZ-TEST-'; Domain = '' } } | Should-Throw -ExceptionMessage '*no domain*'
            }
        }
    }
}
