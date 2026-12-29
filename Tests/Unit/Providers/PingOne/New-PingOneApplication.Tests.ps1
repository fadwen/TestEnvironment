#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Application seeding. Two properties are pinned:

    - A public client (no secret) is never created without PKCE. That is not a test condition,
      it is the only safe way to run one, and seeding an unsafe public client would be seeding a
      live weakness rather than inert data.
    - A SAML application is granted no resource scopes, because it is issued no access tokens.

    Every call is mocked. This suite must never reach an environment.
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

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Grants', 'TestCreated'
        )
    }
}


Describe 'New-PingOneApplication' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-PingOneConnection {
                @{ EnvironmentId = '00000000-0000-4000-8000-000000000001'; Prefix = 'ZZ-TEST-'; EmailDomain = 'pingonelab.example.com' }
            }

            # Backstop: any call no test mocked fails loudly rather than reaching PingOne.
            Mock Invoke-PingOneRequest { throw "Escaped the mocks: $Method $Path" }
            # Every group and resource the data names exists, so failures here are about the
            # application itself and not about a missing dependency.
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'groups' } {
                foreach ($name in 'All Staff', 'Finance', 'Partners', 'Sales') {
                    [PSCustomObject]@{ id = "g-$name"; name = "ZZ-TEST-$name" }
                }
            }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'resources' } {
                [PSCustomObject]@{ id = 'r-orders'; name = 'ZZ-TEST-Orders API' }
                [PSCustomObject]@{ id = 'r-reports'; name = 'ZZ-TEST-Reports API' }
            }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -like 'resources/*/scopes' } {
                foreach ($scope in 'orders.read', 'orders.write', 'orders.admin', 'reports.read') {
                    [PSCustomObject]@{ id = "s-$scope"; name = $scope }
                }
            }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and ($Path -eq 'applications' -or $Path -like 'applications/*/grants') } { }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            $script:Grants = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'POST' -and $Path -eq 'applications' } {
                $script:TestCreated.Add($Body)
                [PSCustomObject]@{ id = "app-$($Body.name)" }
            }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'POST' -and $Path -like 'applications/*/grants' } {
                $script:Grants.Add($Path)
            }
        }
    }

    Context 'Parameter Validation' {

        It 'has no parameter that could create a public client without PKCE' {
            # A safety property with no switch, like a seeded population never being the default.
            InModuleScope TestEnvironment {
                $parameters = @((Get-Command New-PingOneApplication).Parameters.Keys)
                @($parameters | Where-Object { $_ -match 'Pkce' }) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Core Functionality' {

        It 'requires PKCE on every public client' {
            InModuleScope TestEnvironment {
                $null = New-PingOneApplication -Confirm:$false
                $public = @($script:TestCreated | Where-Object { $_.tokenEndpointAuthMethod -eq 'NONE' })
                $public.Count | Should-BeGreaterThan 0
                @($public | Where-Object { $_.pkceEnforcement -ne 'S256_REQUIRED' }) | Should-BeCollection -Count 0
            }
        }

        It 'grants no resource scopes to a SAML application' {
            InModuleScope TestEnvironment {
                $result = New-PingOneApplication -Key wiki-saml -PassThru -Confirm:$false
                $result | Should-HaveType 'PingOneApplicationResult'
                @($result.Applications) | Should-BeCollection -Count 1
                $result.Applications[0] | Should-HaveType 'PingOneApplication'
                $script:TestCreated.Count | Should-Be 1
                $script:TestCreated[0].protocol | Should-Be 'SAML'
                $script:Grants | Should-BeCollection -Count 0
            }
        }

        It 'lists a reused application with the properties of a created one' {
            InModuleScope TestEnvironment {
                # The listing holds one of the two applications asked for, so one is reused and
                # one is created in the same run.
                Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'applications' } {
                    [PSCustomObject]@{ id = 'app-existing'; name = 'ZZ-TEST-Wiki SAML'; protocol = 'SAML' }
                }

                $result = New-PingOneApplication -Key wiki-saml, payroll -PassThru -Confirm:$false

                $result.ReusedApplications | Should-Be 1
                $result.CreatedApplications | Should-Be 1
                @($result.Applications) | Should-BeCollection -Count 2
                $reused = @($result.Applications | Where-Object { $_.Key -eq 'wiki-saml' })
                $created = @($result.Applications | Where-Object { $_.Key -eq 'payroll' })
                $reused | Should-BeCollection -Count 1
                $created | Should-BeCollection -Count 1
                $reused[0] | Should-HaveType 'PingOneApplication'
                $created[0] | Should-HaveType 'PingOneApplication'
                $reused[0].Id | Should-Be 'app-existing'
                $reused[0].Protocol | Should-Be 'SAML'
                $created[0].Protocol | Should-Be 'OPENID_CONNECT'
                $expected = 'Key', 'Name', 'Id', 'Protocol'
                ($reused[0].PSObject.Properties.Name -join ',') | Should-Be ($expected -join ',')
                ($created[0].PSObject.Properties.Name -join ',') | Should-Be ($expected -join ',')
            }
        }

        It 'restricts access to groups through access control' {
            InModuleScope TestEnvironment {
                $null = New-PingOneApplication -Key payroll -Confirm:$false
                $script:TestCreated[0].accessControl.group.groups.id | Should-BeCollection @('g-Finance')
            }
        }

        It 'writes redirect URLs against the connection domain, never a real host' {
            InModuleScope TestEnvironment {
                $null = New-PingOneApplication -Confirm:$false
                $urls = @($script:TestCreated | ForEach-Object { $_.redirectUris; $_.acsUrls } | Where-Object { $_ -like 'http*' })
                $urls.Count | Should-BeGreaterThan 0
                @($urls | Where-Object { $_ -notlike '*pingonelab.example.com*' }) | Should-BeCollection -Count 0
            }
        }

        It 'grants an application nothing on a resource whose scopes it could not read' {
            InModuleScope TestEnvironment {
                Mock Invoke-PingOneRequest -ParameterFilter {
                    $Method -eq 'GET' -and $Path -eq 'resources/r-orders/scopes'
                } { throw 'PingOne refused the read.' }

                $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                $result = New-PingOneApplication -PassThru -Confirm:$false @quiet

                @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                # Without the word of the read, each scope would be reported as missing.
                $result.Errors | Should-All {
                    $_ -like 'Could not read the scopes of ZZ-TEST-Orders API*refused the read.'
                }
                $script:Grants.Count | Should-BeGreaterThan 0
                Should-NotInvoke Invoke-PingOneRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like 'applications/*/grants' -and
                    $Body.resource.id -eq 'r-orders'
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-PingOneApplication -WhatIf
                Should-NotInvoke Invoke-PingOneRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }
    }
}
