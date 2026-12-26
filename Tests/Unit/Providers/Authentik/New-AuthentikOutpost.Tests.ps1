#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    An outpost is a record of where providers are served from, and the seed creates it with
    no service connection so nothing is ever deployed. What is pinned: the providers are
    resolved from the seeded applications, a provider of the wrong kind for the outpost is
    reported rather than sent, no service connection is ever set, and a re-run updates the
    outpost by name rather than creating a second.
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
            'TestCreated'
        )
    }
}


Describe 'New-AuthentikOutpost' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Applications') {
                    return @(
                        [PSCustomObject]@{ slug = 'zz-test-intranet'; provider = 11; provider_obj = [PSCustomObject]@{ component = 'ak-provider-proxy-form'; name = 'ZZ-TEST-Intranet Portal Provider' } }
                        [PSCustomObject]@{ slug = 'zz-test-directory'; provider = 12; provider_obj = [PSCustomObject]@{ component = 'ak-provider-ldap-form'; name = 'ZZ-TEST-Directory Gateway Provider' } }
                        [PSCustomObject]@{ slug = 'zz-test-network'; provider = 13; provider_obj = [PSCustomObject]@{ component = 'ak-provider-radius-form'; name = 'ZZ-TEST-Network Access Provider' } }
                        [PSCustomObject]@{ slug = 'zz-test-expenses'; provider = 14; provider_obj = [PSCustomObject]@{ component = 'ak-provider-oauth2-form'; name = 'x' } }
                    )
                }
                @()
            }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST' -and $Path -eq '/outposts/instances/') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ pk = "op-$($script:TestCreated.Count)"; name = $Body.name }
                }
                return [PSCustomObject]@{ pk = 'op-existing'; name = $Body.name }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every outpost with the prefix, its type and the providers of the applications it names' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikOutpost -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikOutpostResult'
                @($r.Outposts) | Should-All { $_ | Should-HaveType 'AuthentikOutpost' }

                $r.TotalOutposts | Should-Be 3
                $r.CreatedOutposts | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { -not $_.name.StartsWith('ZZ-TEST-') }) | Should-BeCollection -Count 0
                ($script:TestCreated | Where-Object { $_.type -eq 'ldap' }).providers | Should-BeCollection @(12)
                ($script:TestCreated | Where-Object { $_.type -eq 'radius' }).providers | Should-BeCollection @(13)
                ($script:TestCreated | Where-Object { $_.type -eq 'proxy' }).providers | Should-BeCollection @(11)
            }
        }

        It 'never sets a service connection, so nothing is deployed' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikOutpost -Confirm:$false
                @($script:TestCreated | Where-Object { $_.ContainsKey('service_connection') }) | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { $_.config.authentik_host -ne 'https://auth.example.com' }) | Should-BeCollection -Count 0
            }
        }

        It 'updates an outpost that already exists rather than creating a second' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Outposts') { return @([PSCustomObject]@{ pk = 'op-existing'; name = 'ZZ-TEST-Edge Proxy' }) }
                    if ($Type -eq 'Applications') { return @([PSCustomObject]@{ slug = 'zz-test-intranet'; provider = 11; provider_obj = [PSCustomObject]@{ component = 'ak-provider-proxy-form'; name = 'x' } }) }
                    @()
                }

                $r = New-AuthentikOutpost -OutpostName 'Edge Proxy' -PassThru -Confirm:$false

                $r.UpdatedOutposts | Should-Be 1
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Path -eq '/outposts/instances/op-existing/' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikOutpost -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to put a provider of the wrong kind on an outpost and says so' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Applications') {
                        return @([PSCustomObject]@{ slug = 'zz-test-intranet'; provider = 14; provider_obj = [PSCustomObject]@{ component = 'ak-provider-oauth2-form'; name = 'x' } })
                    }
                    @()
                }

                $r = New-AuthentikOutpost -OutpostName 'Edge Proxy' -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedOutposts | Should-Be 1
                @($r.Errors).Count | Should-Be 1
                $script:TestCreated[0].providers | Should-BeCollection -Count 0
            }
        }
    }
}
