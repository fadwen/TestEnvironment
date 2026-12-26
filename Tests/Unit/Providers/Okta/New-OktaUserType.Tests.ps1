#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The second user type. Creating one inside the window where a previous one of the same name is
    still being deleted fails with a bare "request body was not well-formed" that names nothing,
    so what is pinned includes the request it goes through. That its schema is independent of the
    default one is covered in New-OktaProfileAttribute.Tests.ps1.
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


Describe 'New-OktaUserType' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'; SeedMarker = '[OKTALAB-seed]'
                }
            }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/types/user') {
                    return @([PSCustomObject]@{ id = 't0'; name = 'user'; default = $true })
                }
                return $null
            }
            Mock Invoke-OktaPendingCleanupRequest {
                [PSCustomObject]@{
                    id = 'tNEW'
                    name = $Body.name
                    _links = @{ schema = @{ href = 'https://trial-1.okta.com/api/v1/meta/schemas/user/osc9' } }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the type with a bare identifier name and a prefixed display name' {
            # The API name must be an identifier, so the prefix cannot go there; it goes in the
            # display name instead, which is what teardown and the report key off.
            InModuleScope TestEnvironment {
                $r = New-OktaUserType -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaUserTypeResult'
                @($r.Types)[0] | Should-HaveType 'OktaUserType'

                $r.CreatedTypes | Should-Be 1
                $r.Types[0].Name | Should-Be 'oktalabContractor'
                $r.Types[0].DisplayName | Should-Be 'OKTALAB-Lab Contractor'
            }
        }

        It 'ends the description with the marker teardown proves the type by' {
            InModuleScope TestEnvironment {
                $null = New-OktaUserType -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaPendingCleanupRequest -Times 1 -Exactly -ParameterFilter {
                    $Body.description.EndsWith('. [OKTALAB-seed]')
                }
            }
        }

        It 'goes through the retrying request, because the name may still be held' {
            # Creating a type moments after deleting one of the same name returns a bare 400 that
            # names nothing. A plain request would surface that as a hard failure.
            InModuleScope TestEnvironment {
                $null = New-OktaUserType -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaPendingCleanupRequest -Times 1 -Exactly
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/meta/types/user'
                }
            }
        }

        It 'captures the schema path from the type, since it cannot be constructed' {
            InModuleScope TestEnvironment {
                $r = New-OktaUserType -PassThru -Confirm:$false
                $r.Types[0].SchemaPath | Should-Be '/api/v1/meta/schemas/user/osc9'
            }
        }

        It 'reuses an existing type rather than failing' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/types/user') {
                        return @(
                            [PSCustomObject]@{ id = 't0'; name = 'user'; default = $true }
                            [PSCustomObject]@{
                                id = 't1'; name = 'oktalabContractor'; default = $false
                                description = 'A second user type. [OKTALAB-seed]'
                                _links = @{ schema = @{
                                        href = 'https://trial-1.okta.com/api/v1/meta/schemas/user/osc1'
                                    }
                                }
                            }
                        )
                    }
                    return $null
                }

                $r = New-OktaUserType -PassThru -Confirm:$false
                $r.CreatedTypes | Should-Be 0
                $r.ExistingTypes | Should-Be 1
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaUserType -WhatIf
                Should-NotInvoke Invoke-OktaPendingCleanupRequest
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
                        return [PSCustomObject]@{ id = 'x1'; name = 'zztestContractor' }
                    }
                }
            }
        }

        It 'leaves an object of somebody else as it is and says so' {
            # Select-OktaSeededObject refuses the name. Reusing the object would make it
            # teardown's to delete, and its display name and description would be overwritten.
            InModuleScope TestEnvironment {
                $stepArgs = @{ TypeName = 'Contractor'; PassThru = $true; Confirm = $false }
                $output = @(New-OktaUserType @stepArgs -ErrorAction Continue 2>&1)
                $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                Should-NotInvoke Invoke-OktaPendingCleanupRequest
                $failures | Should-BeCollection -Count 1
                $failures[0].ToString() |
                    Should-BeLikeString "*'zztestContractor'*was not created by the seed*"
                $result | Should-BeCollection -Count 1
                @($result[0].Errors) | Should-BeCollection -Count 1
            }
        }
    }
}
