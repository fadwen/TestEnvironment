#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the helper that tells a Graph lookup that found nothing from one that failed. A step that
    takes the second for the first leaves the object out and says that it does not exist.
#>

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Test-EntraNotFoundError' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'gives <Expected> for <Case>' -ForEach @(
            @{ Case = 'an object that does not exist'; Status = 404; Expected = $true }
            @{ Case = 'a read that is refused'; Status = 403; Expected = $false }
            @{ Case = 'a request that is throttled'; Status = 429; Expected = $false }
            @{ Case = 'a server error'; Status = 503; Expected = $false }
            @{ Case = 'a connection that dropped'; Status = 0; Expected = $false }
            @{ Case = 'an error without a status, whatever its text says'; Status = $null; Expected = $false }
        ) {
            $exception = [System.Exception]::new('Graph GET failed with HTTP 404')
            if ($null -ne $Status) { $exception.Data['EntraStatusCode'] = $Status }
            $record = [System.Management.Automation.ErrorRecord]::new(
                $exception, 'GraphFailed', 'NotSpecified', $null)

            InModuleScope TestEnvironment -Parameters @{ Record = $record; Expected = $Expected } {
                param($Record, $Expected)
                Test-EntraNotFoundError -ErrorRecord $Record | Should-Be $Expected
            }
        }
    }
}
