#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OktaMissingReferenceReason' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'tells one that is not there from one that is not proved, for <Type>' -ForEach @(
            @{ Type = 'Groups'; Step = 'New-OktaGroup' }
            @{ Type = 'NetworkZones'; Step = 'New-OktaNetworkZone' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type; Step = $Step } {
                param($Type, $Step)
                $reference = [PSCustomObject]@{
                    PSTypeName = 'OktaSeedReference'
                    Type = $Type
                    Unproved = @{ Taken = 'ZZ-TEST-Taken Name' }
                }

                Get-OktaMissingReferenceReason -Reference $reference -Key 'Absent' |
                    Should-Be "which does not exist. Run $Step first"
                Get-OktaMissingReferenceReason -Reference $reference -Key 'Taken' |
                    Should-Be ("which is there as 'ZZ-TEST-Taken Name' but is not proved to be the seed's. " +
                        "Delete it by hand if it is, and run $Step")
            }
        }
    }
}
