#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:SavedProvider = InModuleScope TestEnvironment { $script:ActiveProvider }
}

AfterAll {
    InModuleScope TestEnvironment -Parameters @{ Saved = $script:SavedProvider } {
        param($Saved)
        $script:ActiveProvider = $Saved
    }
}

Describe 'Resolve-TestProviderCommand' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'takes <Case>' -ForEach @(
            @{
                Case = 'the provider the session is connected to'
                Active = 'Okta'; ResolveArgs = @{}; Expected = 'New-OktaEnvironment'
            }
            @{
                Case = 'the provider it is given, also when another one is connected'
                Active = 'Okta'; ResolveArgs = @{ Provider = 'Entra' }; Expected = 'New-EntraEnvironment'
            }
            @{
                Case = 'the provider it is given when none is connected'
                Active = $null; ResolveArgs = @{ Provider = 'AD' }; Expected = 'New-ADEnvironment'
            }
        ) {
            $values = @{ Active = $Active; ResolveArgs = $ResolveArgs; Expected = $Expected }
            InModuleScope TestEnvironment -Parameters $values {
                param($Active, $ResolveArgs, $Expected)
                $script:ActiveProvider = $Active

                Resolve-TestProviderCommand -NameFormat 'New-{0}Environment' @ResolveArgs | Should-Be $Expected
            }
        }
    }

    Context 'Error Handling' {

        It 'fails without a connection, and without the command' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = $null
                { Resolve-TestProviderCommand -NameFormat 'New-{0}Environment' } |
                    Should-Throw -FullyQualifiedErrorId 'TestEnvironmentNotConnected,*'

                $expected = @{
                    FullyQualifiedErrorId = 'TestEnvironmentCommandNotImplemented,*'
                    ExceptionMessage = 'The Okta provider does not implement Measure-OktaEnvironment.'
                }
                { Resolve-TestProviderCommand -NameFormat 'Measure-{0}Environment' -Provider 'Okta' } |
                    Should-Throw @expected
            }
        }
    }
}
