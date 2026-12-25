#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one piece of logic is the scope list. One that did not split would be a single scope Okta
    does not know. Every origin stays under a reserved domain.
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

Describe 'New-OktaTrustedOrigin' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'tos1'; name = $Body.name }
            }
        }
    }

    Context 'Core Functionality' {

        It 'splits the scope list into separate scope objects' {
            # One origin has both scopes and one has only CORS, so a split that silently produced
            # one scope for both would still look plausible.
            InModuleScope TestEnvironment {
                $null = New-OktaTrustedOrigin -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and @($Body.scopes).Count -eq 2 -and
                    @($Body.scopes | ForEach-Object { $_.type }) -contains 'REDIRECT'
                }
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and @($Body.scopes).Count -eq 1
                }
            }
        }

        It 'keeps origins under a reserved domain' -Tag 'Safety' {
            # A trusted origin naming a domain somebody else controls is a real security finding.
            InModuleScope TestEnvironment {
                $r = New-OktaTrustedOrigin -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaTrustedOriginResult'
                @($r.Origins)[0] | Should-HaveType 'OktaTrustedOrigin'
                $bad = @($r.Origins | Where-Object { ([uri]$_.Origin).Host -notlike '*example.com' })
                @($bad).Count | Should-Be 0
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
                        return [PSCustomObject]@{ id = 'x1'; name = 'ZZ-TEST-Lab-Portal' }
                    }
                }
            }
        }

        It 'leaves an object of somebody else as it is and says so' {
            # Select-OktaSeededObject refuses the name. Reusing the object would make it
            # teardown's to delete, and its scopes would be overwritten.
            InModuleScope TestEnvironment {
                $stepArgs = @{ OriginName = 'Lab-Portal'; PassThru = $true; Confirm = $false }
                $output = @(New-OktaTrustedOrigin @stepArgs -ErrorAction Continue 2>&1)
                $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                Should-NotInvoke Invoke-OktaPendingCleanupRequest
                $failures | Should-BeCollection -Count 1
                $failures[0].ToString() |
                    Should-BeLikeString "*'ZZ-TEST-Lab-Portal'*was not created by the seed*"
                $result | Should-BeCollection -Count 1
                @($result[0].Errors) | Should-BeCollection -Count 1
            }
        }
    }
}
