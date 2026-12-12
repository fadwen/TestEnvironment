#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    New-ADTestUser creates its users on background jobs, which a unit test cannot stand in for. The
    decisions it makes before any job starts are in Select-ADTestSeedUser and tested there. What the
    command itself is held to is that it asks that helper for the tier it was given.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:UsersCsv = Join-Path -Path $moduleRoot -ChildPath 'Providers\AD\Data\ADUsers.csv'
    $script:SharedNames = @(Import-Csv -LiteralPath (Join-Path -Path $moduleRoot -ChildPath 'Core\Data\SeedPeople.csv') -Encoding UTF8 | ForEach-Object { $_.DisplayName })
}

Describe 'New-ADTestUser' -Tag 'Unit', 'Public' {

    Context 'Core Functionality' {

        It 'asks for the tier it was given before any job starts' {
            InModuleScope TestEnvironment {
                Mock Write-TestMessage { }
                Mock Get-ADTestDomain { @{ DNSName = 'lab.local'; DomainDN = 'DC=lab,DC=local'; ForestDN = 'DC=lab,DC=local' } }
                Mock Select-ADTestSeedUser { [PSCustomObject]@{ Users = @(); ManagerAssignments = @() } }
                Mock Start-Job { throw 'a job escaped the mocks' }

                $null = New-ADTestUser -Tier Core -Confirm:$false 6>$null

                Should-Invoke Select-ADTestSeedUser -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' -and $Path -like '*ADUsers.csv' }
                Should-NotInvoke Start-Job
            }
        }
    }
}
