#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Whether the chosen domain controller still answers. The seed asks after a step fails, and stops
    the run on a controller that went away rather than reporting the same failure once per object.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Test-ADTestDirectoryReachable' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'is true when the directory answers and false when it does not, without throwing' {
            InModuleScope TestEnvironment {
                Mock Get-ADDomain { [PSCustomObject]@{ DNSRoot = 'contoso.com' } }
                Test-ADTestDirectoryReachable | Should-BeTrue

                Mock Get-ADDomain { throw 'Unable to find a default server with Active Directory Web Services running.' }
                Test-ADTestDirectoryReachable | Should-BeFalse
            }
        }
    }
}
