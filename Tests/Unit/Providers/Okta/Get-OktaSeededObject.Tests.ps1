#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What teardown and the report read of the types that had only a name. Pinned: an object that is
    proved comes back, one that only has the name is left out and named in a warning when asked.
#>

BeforeAll {
    $testsRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        $moduleRoot = Split-Path -Path $testsRoot -Parent
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }

    function Get-TestOktaObject {
        # The event hook as Okta lists it after the seed made it.
        $json = ('{"id":"h1","name":"ZZ-TEST-Group-Watcher",' +
            '"channel":{"config":{"uri":"https://example.com/oktalab/groups"}}}')
        $json | ConvertFrom-Json
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'DataFolder', 'Listed', 'Tenant'
        )
    }
}

Describe 'Get-OktaSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Seeded = (Get-TestOktaObject) } {
            param($Seeded)
            $script:Tenant = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }
            $script:Listed = @(
                $Seeded
                [PSCustomObject]@{ id = 'h2'; name = 'ZZ-TEST-Lifecycle-Watcher'
                    channel = @{ config = @{ uri = 'https://siem.contoso.com' } }
                }
                [PSCustomObject]@{ id = 'h3'; name = 'Production SIEM Feed' }
            )
            Mock Invoke-OktaRequest { $script:Listed }
        }
    }

    Context 'Core Functionality' {

        It 'emits what is proved, and warns about the one that only has the name' {
            InModuleScope TestEnvironment {
                $output = @(Get-OktaSeededObject -Type EventHooks -Connection $script:Tenant -WarnUnproven 3>&1)
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $found = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })

                $found | Should-BeCollection -Count 1
                $found[0].id | Should-Be 'h1'
                $warnings | Should-BeCollection -Count 1
                $warnings[0].Message | Should-BeLikeString "*event hook 'ZZ-TEST-Lifecycle-Watcher'*left alone*"
            }
        }

        It 'warns about no unproved object unless asked, and gives its name to a caller with a list' {
            InModuleScope TestEnvironment {
                $unproven = [System.Collections.Generic.List[string]]::new()
                $listArgs = @{ Type = 'EventHooks'; Connection = $script:Tenant; UnprovenName = $unproven }
                $output = @(Get-OktaSeededObject @listArgs 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].id | Should-Be 'h1'
                $unproven | Should-BeCollection @('ZZ-TEST-Lifecycle-Watcher')
            }
        }

        It 'asks for both kinds of policy, since there is no listing of all of them' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    [PSCustomObject]@{ name = "ZZ-TEST-$($Query.type)"; description = 'x [ZZ-TEST-seed]' }
                }

                $found = @(Get-OktaSeededObject -Type Policies -Connection $script:Tenant)

                $found.name | Should-BeCollection @('ZZ-TEST-OKTA_SIGN_ON', 'ZZ-TEST-PASSWORD')
            }
        }

        It 'asks for every policy type the seed data creates' {
            InModuleScope TestEnvironment {
                $dataFolder = Join-Path -Path $TestDrive -ChildPath 'data'
                $null = New-Item -ItemType Directory -Path $dataFolder -Force
                $rows = '"Name","Type"', '"A","OKTA_SIGN_ON"', '"B","MFA_ENROLL"', '"C","MFA_ENROLL"'
                Set-Content -LiteralPath (Join-Path -Path $dataFolder -ChildPath 'OktaPolicies.csv') -Value $rows
                $script:DataFolder = $dataFolder
                Mock Get-OktaDataPath { $script:DataFolder }
                Mock Invoke-OktaRequest { }

                $null = @(Get-OktaSeededObject -Type Policies -Connection $script:Tenant)

                Should-Invoke Invoke-OktaRequest -Times 2 -Exactly
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Query.type -eq 'MFA_ENROLL'
                }
            }
        }

        It 'lists the seeded groups once for all the group rules it proves' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    foreach ($ruleName in 'ZZ-TEST-Rule-Contractors', 'ZZ-TEST-Rule-Engineering') {
                        $targets = [PSCustomObject]@{ groupIds = @('g1') }
                        [PSCustomObject]@{ id = $ruleName; name = $ruleName
                            actions = [PSCustomObject]@{ assignUserToGroups = $targets }
                        }
                    }
                }
                Mock Get-OktaSeededGroup { @([PSCustomObject]@{ id = 'g1' }) }

                $found = @(Get-OktaSeededObject -Type GroupRules -Connection $script:Tenant)

                $found | Should-BeCollection -Count 2
                Should-Invoke Get-OktaSeededGroup -Times 1 -Exactly
            }
        }
    }
}
