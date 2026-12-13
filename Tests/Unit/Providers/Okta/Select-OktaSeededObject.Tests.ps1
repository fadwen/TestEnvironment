#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Reusing an object makes it teardown's to delete. So a name that belongs to somebody else is an
    error here, and every seed step that asks leaves that object as it is and says so.
#>

BeforeAll {
    $testsRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        $moduleRoot = Split-Path -Path $testsRoot -Parent
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }

    function Get-TestOktaObject {
        # The trusted origin as Okta lists it after the seed made it.
        '{"id":"o1","name":"ZZ-TEST-Lab-Portal","origin":"https://portal.example.com"}' | ConvertFrom-Json
    }
}

Describe 'Select-OktaSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Tenant = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
        }
    }

    Context 'Core Functionality' {

        It 'returns the seeded object of that name, and nothing when the name is free' {
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject) } {
                param($Item)
                $selectArgs = @{ Type = 'TrustedOrigins'; Existing = @($Item); Connection = $script:Tenant }

                (Select-OktaSeededObject -Name 'ZZ-TEST-Lab-Portal' @selectArgs).id | Should-Be 'o1'
                @(Select-OktaSeededObject -Name 'ZZ-TEST-Lab-Widget-Host' @selectArgs) |
                    Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'fails when the name belongs to an object of somebody else' {
            InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject) } {
                param($Item)
                $Item.origin = 'https://portal.contoso.com'
                $selectArgs = @{ Type = 'TrustedOrigins'; Existing = @($Item); Connection = $script:Tenant }

                { Select-OktaSeededObject -Name 'ZZ-TEST-Lab-Portal' @selectArgs } |
                    Should-Throw -FullyQualifiedErrorId 'OktaObjectNotSeeded,*'
            }
        }

        Context 'In the seed steps that ask it' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-OktaConnection {
                        @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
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
                }
            }

            It '<Command> leaves an object of somebody else as it is and says so' -ForEach @(
                @{ Command = 'New-OktaEventHook'; Name = 'ZZ-TEST-Group-Watcher'
                    Argument = @{ HookName = 'Group-Watcher' }
                }
                @{ Command = 'New-OktaTrustedOrigin'; Name = 'ZZ-TEST-Lab-Portal'
                    Argument = @{ OriginName = 'Lab-Portal' }
                }
                @{ Command = 'New-OktaNetworkZone'; Name = 'ZZ-TEST-Suspect-Range'
                    Argument = @{ ZoneName = 'Suspect-Range' }
                }
                @{ Command = 'New-OktaPolicy'; Name = 'ZZ-TEST-Standard-Session'
                    Argument = @{ PolicyName = 'Standard-Session' }
                }
                @{ Command = 'New-OktaGroupRule'; Name = 'ZZ-TEST-Rule-Contractors'
                    Argument = @{ RuleName = 'Contractors' }
                }
                @{ Command = 'New-OktaUserType'; Name = 'zztestContractor'
                    Argument = @{ TypeName = 'Contractor' }
                }
            ) {
                # Reusing it would make it teardown's to delete, and a rule would be overwritten.
                $parameters = @{ Command = $Command; Name = $Name; Argument = $Argument }
                InModuleScope TestEnvironment -Parameters $parameters {
                    param($Command, $Name, $Argument)
                    $script:ForeignName = $Name
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET') { return [PSCustomObject]@{ id = 'x1'; name = $script:ForeignName } }
                    }

                    $output = @(& $Command @Argument -PassThru -Confirm:$false -ErrorAction Continue 2>&1)
                    $failures = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                    Should-NotInvoke Invoke-OktaPendingCleanupRequest
                    $failures | Should-BeCollection -Count 1
                    $failures[0].ToString() | Should-BeLikeString "*'$Name'*was not created by the seed*"
                    $result | Should-BeCollection -Count 1
                    @($result[0].Errors) | Should-BeCollection -Count 1
                }
            }
        }
    }
}
