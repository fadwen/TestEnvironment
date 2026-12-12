#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Tests for the helper that tells a lookup that found nothing from one that failed. A teardown
    that mistakes the second for the first reports a clean result with seeded objects still there.

    The categories and codes below were read from the real cmdlets on a domain controller.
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


Describe 'Test-ADTestNotFoundError' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'gives <Expected> for <Case>' -ForEach @(
            @{ Case = 'a missing search base, policy, zone or record'; Category = 'ObjectNotFound'; Code = 0; Expected = $true }
            @{ Case = 'a missing Group Policy link target'; Category = 'NotSpecified'; Code = -2147016656; Expected = $true }
            @{ Case = 'a controller that does not answer'; Category = 'ResourceUnavailable'; Code = 0; Expected = $false }
            @{ Case = 'a DNS server that does not answer'; Category = 'NotSpecified'; Code = 0; Expected = $false }
            @{ Case = 'an RPC server that is unavailable'; Category = 'NotSpecified'; Code = -2147023174; Expected = $false }
            @{ Case = 'an invalid property'; Category = 'InvalidArgument'; Code = 0; Expected = $false }
            @{ Case = 'a lookup that is refused'; Category = 'PermissionDenied'; Code = 0; Expected = $false }
        ) {
            $exception = if ($Code) {
                [System.Runtime.InteropServices.COMException]::new('Lookup failed', $Code)
            } else {
                [System.InvalidOperationException]::new('Directory object not found')
            }
            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'LookupFailed', $Category, $null)

            InModuleScope TestEnvironment -Parameters @{ Record = $record; Expected = $Expected } {
                param($Record, $Expected)
                Test-ADTestNotFoundError -ErrorRecord $Record | Should-Be $Expected
            }
        }

        It 'does not take a cmdlet that is not installed for an object that is not there' {
            $record = try { Get-NoSuchCommandAtAll } catch { $_ }
            $record.CategoryInfo.Category | Should-Be 'ObjectNotFound'

            InModuleScope TestEnvironment -Parameters @{ Record = $record } {
                param($Record)
                Test-ADTestNotFoundError -ErrorRecord $Record | Should-BeFalse
            }
        }
    }
}
