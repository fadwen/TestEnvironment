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
            @{ Type = 'Groups'; Owner = 'New-OktaGroup'; Proof = "put '[seed]' back at the end of its description" }
            @{
                Type = 'NetworkZones'; Owner = 'New-OktaNetworkZone'
                Proof = 'give it back the usage POLICY, the gateways 198.51.100.0/24 and 203.0.113.0/24 and no proxies'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type; Owner = $Owner; Proof = $Proof } {
                param($Type, $Owner, $Proof)
                $reference = [PSCustomObject]@{
                    PSTypeName = 'OktaSeedReference'
                    Type = $Type
                    Unproved = @{ Taken = 'ZZ-TEST-Taken Name' }
                    RowByKey = @{
                        Taken = [PSCustomObject]@{ Usage = 'POLICY'; Gateways = '198.51.100.0/24;203.0.113.0/24' }
                    }
                    SeedMarker = '[seed]'
                }

                Get-OktaMissingReferenceReason -Reference $reference -Key 'Absent' -Step 'New-OktaPolicy' |
                    Should-Be "which does not exist. Run $Owner and then New-OktaPolicy"
                Get-OktaMissingReferenceReason -Reference $reference -Key 'Taken' -Step 'New-OktaPolicy' |
                    Should-Be ("which is there as 'ZZ-TEST-Taken Name' but is not proved to be the seed's. " +
                        "If it is, $Proof. If it is somebody else's, rename it. Then run $Owner and New-OktaPolicy")
            }
        }
    }
}
