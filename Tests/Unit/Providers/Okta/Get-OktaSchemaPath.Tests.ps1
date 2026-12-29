#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The attribute step writes to the schema this names, and teardown deletes from it, so a user
    type that only has the name must not lend it.
#>

BeforeAll {
    $testsRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        $moduleRoot = Split-Path -Path $testsRoot -Parent
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }

    function Get-TestOktaObject {
        # The user type as Okta lists it after the seed made it.
        $json = ('{"id":"t1","name":"zztestContractor","displayName":"ZZ-TEST-Lab Contractor","default":false,' +
            '"description":"A second user type. [ZZ-TEST-seed]"}')
        $json | ConvertFrom-Json
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'LiveType'
        )
    }
}

Describe 'Get-OktaSchemaPath' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Item = (Get-TestOktaObject) } {
            param($Item)
            $href = 'https://trial-1.okta.com/api/v1/meta/schemas/user/osc1'
            $links = [PSCustomObject]@{ schema = [PSCustomObject]@{ href = $href } }
            $Item | Add-Member -NotePropertyName _links -NotePropertyValue $links
            $script:LiveType = $Item
            Mock Get-OktaConnection { @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' } }
            Mock Invoke-OktaRequest { $script:LiveType }
        }
    }

    Context 'Core Functionality' {

        It 'gives the schema of the seeded type' {
            InModuleScope TestEnvironment {
                Get-OktaSchemaPath -UserTypeKey Contractor |
                    Should-Be '/api/v1/meta/schemas/user/osc1'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses the schema of a type that only has the name' {
            # The caller adds attributes to the schema, and teardown deletes them from it.
            InModuleScope TestEnvironment {
                $script:LiveType.description = 'Our contractors'
                { Get-OktaSchemaPath -UserTypeKey Contractor } |
                    Should-Throw -FullyQualifiedErrorId 'OktaUserTypeNotSeeded*' -ExceptionMessage (
                    "*No user type 'zztestContractor' is proved*")
            }
        }
    }
}
