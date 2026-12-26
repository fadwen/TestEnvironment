#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one place both DNS zones are derived. Teardown and verification look for the zones by the
    names it gives, so a name that changed here would leave the seed's zones behind.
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


Describe 'Get-ADTestSeedZone' -Tag 'Unit', 'Private' {

    Context 'Parameter Validation' {

        It 'refuses a domain with no DNS name rather than building a zone called nothing' {
            InModuleScope TestEnvironment {
                { Get-ADTestSeedZone -Marker (Get-TestSeedMarker -Prefix 'ZZ-TEST-') -Domain @{ DNSName = ''; DomainDN = 'DC=x' } } |
                    Should-Throw -ExceptionMessage '*no DNS name*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'derives both zones from the prefix, the domain and the seed range' {
            InModuleScope TestEnvironment {
                $zone = Get-ADTestSeedZone -Marker (Get-TestSeedMarker -Prefix 'ZZ-TEST-') -Domain @{ DNSName = 'ad.contoso.com'; DomainDN = 'DC=ad,DC=contoso,DC=com' }
                $zone.Forward | Should-Be 'zz-test-lab.ad.contoso.com'
                $zone.Reverse | Should-Be '214.10.in-addr.arpa'
                $zone.NetworkId | Should-Be '10.214.0.0/16'
                # The FreeIPA provider owns 10.213, so a hybrid estate can seed both.
                $zone.Subnet | Should-NotBe '10.213'
            }
        }
    }
}
