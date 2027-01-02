#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @('Listed', 'Tenant')
    }
}

Describe 'Get-OktaSeedReference' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Tenant = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
            Mock Invoke-OktaRequest { $script:Listed }
        }
    }

    Context 'Core Functionality' {

        It 'maps a group key to the proved group, and keeps the name of one that is not proved' {
            InModuleScope TestEnvironment {
                $rows = @(
                    @{ Id = 'g1'; Name = 'zz-test-Application Administrators'; Text = 'x [ZZ-TEST-seed]' }
                    @{ Id = 'g2'; Name = 'zz-test-automatic contractors'; Text = 'Edited by somebody' }
                    @{ Id = 'g3'; Name = 'ZZ-TEST-Not In The Data'; Text = 'x [ZZ-TEST-seed]' }
                )
                $script:Listed = foreach ($row in $rows) {
                    [PSCustomObject]@{
                        id = $row.Id
                        type = 'OKTA_GROUP'
                        profile = [PSCustomObject]@{ name = $row.Name; description = $row.Text }
                    }
                }

                $reference = Get-OktaSeedReference -Type Groups -Connection $script:Tenant

                $reference | Should-HaveType 'OktaSeedReference'
                $reference.Type | Should-Be 'Groups'
                @($reference.Object.id) | Should-BeCollection @('g1', 'g3')
                @($reference.ByKey.Keys) | Should-BeCollection @('App-Admins')
                $reference.ByKey['App-Admins'].id | Should-Be 'g1'
                $reference.KeyById['g1'] | Should-Be 'App-Admins'
                @($reference.Unproved.Keys) | Should-BeCollection @('Auto-Contractors')
                # As the seed spells it, whatever case Okta has.
                [string]::Equals($reference.Unproved['Auto-Contractors'], 'ZZ-TEST-Automatic Contractors',
                    [System.StringComparison]::Ordinal) | Should-BeTrue
                $reference.RowByKey['Auto-Contractors'].DisplayName | Should-Be 'Automatic Contractors'
                $reference.SeedMarker | Should-Be '[ZZ-TEST-seed]'
            }
        }

        It 'takes the proved group where an imported one has the same name' {
            InModuleScope TestEnvironment {
                $script:Listed = foreach ($type in 'OKTA_GROUP', 'APP_GROUP') {
                    [PSCustomObject]@{
                        id = $type
                        type = $type
                        profile = [PSCustomObject]@{
                            name = 'ZZ-TEST-Application Administrators'
                            description = 'x [ZZ-TEST-seed]'
                        }
                    }
                }

                $reference = Get-OktaSeedReference -Type Groups -Connection $script:Tenant

                $reference.ByKey['App-Admins'].id | Should-Be 'OKTA_GROUP'
                $reference.Unproved.Count | Should-Be 0
            }
        }

        It 'does the same for a network zone' {
            InModuleScope TestEnvironment {
                $script:Listed = @(
                    [PSCustomObject]@{
                        id = 'z1'; name = 'ZZ-TEST-Corporate-Egress'; usage = 'POLICY'
                        gateways = @(@{ value = '198.51.100.0/24' }, @{ value = '203.0.113.0/24' })
                    }
                    [PSCustomObject]@{
                        id = 'z2'; name = 'ZZ-TEST-Suspect-Range'; usage = 'BLOCKLIST'
                        gateways = @(@{ value = '10.0.0.0/8' })
                    }
                )

                $reference = Get-OktaSeedReference -Type NetworkZones -Connection $script:Tenant

                $reference.ByKey['Corporate-Egress'].id | Should-Be 'z1'
                $reference.Unproved['Suspect-Range'] | Should-Be 'ZZ-TEST-Suspect-Range'
            }
        }
    }

    Context 'Error Handling' {

        It 'passes a refused listing on, so that it is not read as an org without groups' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw 'HTTP 403' }

                { Get-OktaSeedReference -Type Groups -Connection $script:Tenant -ErrorAction Continue } |
                    Should-Throw -ExceptionMessage 'HTTP 403'
            }
        }
    }
}
