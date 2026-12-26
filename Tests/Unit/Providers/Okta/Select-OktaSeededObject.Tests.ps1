#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Reusing an object makes it teardown's to delete. So a name that belongs to somebody else is an
    error here. What each seed step does with the error is in that step's own suite.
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

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Tenant'
        )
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
    }
}
