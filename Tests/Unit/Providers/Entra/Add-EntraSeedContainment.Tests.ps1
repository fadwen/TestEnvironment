#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $testRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $moduleRoot = Split-Path -Path $testRoot -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Add-EntraSeedContainment' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraSeedMarker { [PSCustomObject]@{ Prefix = 'ZZ-TEST-' } }
            Mock Get-EntraSeededObject {
                foreach ($type in 'Users', 'Groups') {
                    [PSCustomObject]@{ id = "au-$type"; displayName = "ZZ-TEST-$type" }
                }
            }
            Mock Add-EntraUnitMember { @($ObjectId).Count }
        }
    }

    Context 'Core Functionality' {

        It 'places the objects in the unit of their type and writes nothing' {
            InModuleScope TestEnvironment {
                $placeArgs = @{ Type = 'Groups'; ObjectId = 'g1', 'g2'; What = 'groups'; Connection = @{} }

                $output = @(Add-EntraSeedContainment @placeArgs *>&1)

                $output.Count | Should-Be 0
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ExclusiveFilter {
                    $UnitId -eq 'au-Groups' -and @($ObjectId) -join ',' -eq 'g1,g2'
                }
            }
        }

        It 'warns, and places nothing, when the unit does not exist' {
            InModuleScope TestEnvironment {
                $placeArgs = @{
                    Type = 'Devices'; ObjectId = 'd1'; What = 'devices'; Connection = @{}
                    WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }

                Add-EntraSeedContainment @placeArgs

                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString 'No ZZ-TEST-Devices administrative unit exists*devices*'
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with one error that names the unit and the reason when <Command> fails' -ForEach @(
            @{ Command = 'Get-EntraSeededObject' }
            @{ Command = 'Add-EntraUnitMember' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                param($Command)
                Mock -CommandName $Command -MockWith { throw 'HTTP 503' }
                $placeArgs = @{ Type = 'Users'; ObjectId = 'u1'; What = 'users'; Connection = @{} }
                $expected = @{
                    FullyQualifiedErrorId = 'EntraContainmentFailed,Add-EntraSeedContainment'
                    ExceptionMessage = "The seeded users were not placed in 'ZZ-TEST-Users': HTTP 503"
                }

                { Add-EntraSeedContainment @placeArgs } | Should-Throw @expected
            }
        }
    }
}
