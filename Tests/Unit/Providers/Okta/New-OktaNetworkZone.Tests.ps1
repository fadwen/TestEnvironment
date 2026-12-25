#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A network zone is a CSV row turned into a POST. Its one piece of logic is the gateway type,
    inferred from the shape of the value, and a wrong one would go unnoticed.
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
                $r | Should-HaveType 'OktaNetworkZoneResult'
                @($r.Zones)[0] | Should-HaveType 'OktaNetworkZone'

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

    Context 'Error Handling' {

        BeforeEach {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection {
                    @{
                        OrgUrl = 'https://trial-1.okta.com'; Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]'
                    }
                }
                Mock Get-OktaSeededGroup {
                    $groupFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv'
                    foreach ($row in (Import-Csv -LiteralPath $groupFile -Encoding UTF8)) {
                        [PSCustomObject]@{
                            id = "g-$($row.Name)"
                            profile = [PSCustomObject]@{ name = "ZZ-TEST-$($row.DisplayName)" }
                        }
                    }
                }
                Mock Invoke-OktaPendingCleanupRequest { }
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return [PSCustomObject]@{ id = 'x1'; name = 'ZZ-TEST-Suspect-Range' }
                    }
                }
            }
        }

        It 'leaves an object of somebody else as it is and says so' {
            # Select-OktaSeededObject refuses the name. Reusing the object would make it
            # teardown's to delete, and its gateways would be overwritten.
            InModuleScope TestEnvironment {
                $stepArgs = @{ ZoneName = 'Suspect-Range'; PassThru = $true; Confirm = $false }
                $output = @(New-OktaNetworkZone @stepArgs -ErrorAction Continue 2>&1)
                $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                Should-NotInvoke Invoke-OktaPendingCleanupRequest
                $failures | Should-BeCollection -Count 1
                $failures[0].ToString() |
                    Should-BeLikeString "*'ZZ-TEST-Suspect-Range'*was not created by the seed*"
                $result | Should-BeCollection -Count 1
                @($result[0].Errors) | Should-BeCollection -Count 1
            }
        }
    }
}
