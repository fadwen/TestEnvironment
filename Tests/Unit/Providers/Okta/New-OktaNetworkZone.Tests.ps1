#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    A network zone is a CSV row turned into a POST. Its one piece of logic is the gateway type,
    inferred from the shape of the value, and a wrong one would go unnoticed.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'New-OktaNetworkZone' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'nzo1'; name = $Body.name }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates both zones with their declared usage' {
            # POLICY and BLOCKLIST zones behave differently in evaluation, so the usage has to
            # survive from the CSV rather than defaulting.
            InModuleScope TestEnvironment {
                $r = New-OktaNetworkZone -PassThru -Confirm:$false

                $r.CreatedZones | Should-Be 2
                @($r.Zones.Usage | Sort-Object -Unique) | Should-BeCollection @('BLOCKLIST', 'POLICY')
            }
        }

        It 'infers CIDR from the value shape rather than being told' {
            # Okta rejects a CIDR sent as a RANGE and vice versa.
            InModuleScope TestEnvironment {
                $null = New-OktaNetworkZone -ZoneName Corporate-Egress -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and
                    @($Body.gateways | Where-Object { $_.type -ne 'CIDR' }).Count -eq 0 -and
                    @($Body.gateways).Count -eq 2
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaNetworkZone -WhatIf
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }
    }
}
