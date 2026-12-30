#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A realm that was installed without DNS refuses every request about zones, where one that has no
    zone answers an empty list. FreeIPA words the refusal as NotFound, 'DNS is not configured'. These
    tests answer that at the HTTP call, because a mock of a function above it hides what the request
    function makes of the answer, and run the commands that list the zones of the seed.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # A variable these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'DnsError'
    }
}


Describe 'A FreeIPA realm without DNS' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:DnsError = '{"code": 4001, "name": "NotFound", "message": "DNS is not configured"}'
            Mock Send-FreeIPAHttpRequest {
                $request = $Json | ConvertFrom-Json
                $answer = if ($request.method -like 'dns*') {
                    '{"result": null, "error": ' + $script:DnsError + '}'
                } elseif ($request.method -eq 'batch') {
                    '{"result": {"count": 1, "results": [{"result": {}, "error": null}]}, "error": null}'
                } else {
                    '{"result": {"result": [], "count": 0, "truncated": false}, "error": null}'
                }
                [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = $answer }
            }
            Mock Get-FreeIPAConnection {
                @{
                    BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; Domain = 'ipa.example.com'
                    Realm = 'IPA.EXAMPLE.COM'; Version = '4.13.1'; ServerVersion = '4.13.1'
                }
            }
            Mock Write-TestInformation { }
        }
    }

    Context 'Core Functionality' {

        It 'has no <Type> of the seed' -ForEach @(@{ Type = 'DnsZones' }, @{ Type = 'DnsRecords' }) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type } {
                param($Type)
                @(Get-FreeIPASeededObject -Type $Type -ErrorAction Stop) | Should-BeCollection -Count 0
            }
        }

        It 'gets the hosts without addresses, and one warning' {
            InModuleScope TestEnvironment {
                $hostArgs = @{ HostName = 'web01'; SkipHostgroups = $true; PassThru = $true; Confirm = $false }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $r = New-FreeIPAHost @hostArgs @quiet -ErrorAction Stop

                $r.CreatedHosts | Should-Be 1
                $r.Errors | Should-BeCollection -Count 0
                @($warnings | Where-Object { $_ -like '*without addresses*' }) | Should-BeCollection -Count 1
                Should-NotInvoke Send-FreeIPAHttpRequest -ParameterFilter { $Json -like '*ip_address*' }
            }
        }

        It 'has a report with no zone in it' {
            InModuleScope TestEnvironment {
                $report = Get-FreeIPAEnvironmentReport -PassThru -ErrorAction Stop

                $report.DnsZones | Should-BeCollection -Count 0
            }
        }

        It 'has a teardown without an error for its zones' {
            InModuleScope TestEnvironment {
                $r = Remove-FreeIPAEnvironment -Force -PassThru -Confirm:$false -ErrorAction Stop

                $r.Dns.Errors | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'is not what any other refusal of that search means' {
            InModuleScope TestEnvironment {
                $script:DnsError = '{"code": 2100, "name": "ACIError", "message": "Insufficient access"}'

                { Get-FreeIPASeededObject -Type DnsZones -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage '*ACIError*'
            }
        }
    }
}
