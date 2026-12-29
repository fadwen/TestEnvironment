#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A user whose lookup PingOne refused. The step looks each one up before it creates it, and a refused
    lookup is not an answer that there is none.

    Every call is mocked. This suite must never reach an environment.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-PingOneUser' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-PingOneConnection {
                @{
                    EnvironmentId = '00000000-0000-4000-8000-000000000001'
                    Prefix = 'ZZ-TEST-'
                    EmailDomain = 'pingonelab.example.com'
                }
            }
            Mock Invoke-PingOneRequest { throw "Escaped the mocks: $Method $Path" }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'populations' } {
                $file = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOnePopulations.csv'
                foreach ($row in Import-Csv -LiteralPath $file -Encoding UTF8) {
                    [PSCustomObject]@{ id = "p-$($row.Key)"; name = "ZZ-TEST-$($row.Name)" }
                }
            }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -eq 'groups' } {
                $file = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOneGroups.csv'
                foreach ($row in Import-Csv -LiteralPath $file -Encoding UTF8) {
                    [PSCustomObject]@{ id = "g-$($row.Key)"; name = "ZZ-TEST-$($row.Name)" }
                }
            }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'GET' -and $Path -like 'users*' } { }
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -ne 'GET' } { [PSCustomObject]@{ id = 'u-1' } }
        }
    }

    Context 'Error Handling' {

        It 'creates nobody it could not look up, says so, and goes on with the others' {
            InModuleScope TestEnvironment {
                Mock Invoke-PingOneRequest -ParameterFilter {
                    $Method -eq 'GET' -and $Path -eq 'users' -and $Query.filter -like '*awhitfield*'
                } { throw 'PingOne refused the read.' }
                $userArgs = @{
                    Username = 'awhitfield', 'jnino'
                    PassThru = $true
                    Confirm = $false
                    WarningVariable = 'warned'
                    WarningAction = 'SilentlyContinue'
                }

                $result = New-PingOneUser @userArgs

                $text = 'Could not look for user zz-test-awhitfield, so it was not created: *refused the read.'
                $result.CreatedUsers | Should-Be 1
                @($result.Errors) | Should-BeCollection -Count 1
                $result.Errors[0] | Should-BeLikeString $text
                @($warned) | Should-BeCollection -Count 1
                "$($warned[0])" | Should-BeLikeString $text
                Should-Invoke Invoke-PingOneRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq 'users'
                }
            }
        }
    }
}
