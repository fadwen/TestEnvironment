#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The commands that every provider shares find the provider's own command and hand their work to it.
    These tests are about that hand-over: how each of them fails before there is anything to hand over,
    with an id a caller can read, and that nothing of the provider runs then. What a provider does with
    the work has its own suites.
#>

BeforeDiscovery {
    $script:Shared = @(
        @{ Command = 'Disconnect-TestEnvironment'; Target = 'Disconnect-{0}Environment' }
        @{ Command = 'Get-TestAccessToken'; Target = 'Get-{0}AccessToken' }
        @{ Command = 'Get-TestEnvironmentReport'; Target = 'Get-{0}EnvironmentReport' }
        @{ Command = 'Get-TestServiceApp'; Target = 'Get-{0}ServiceApp' }
        @{ Command = 'New-TestEnvironment'; Target = 'New-{0}Environment' }
        @{ Command = 'New-TestServiceApp'; Target = 'New-{0}ServiceApp' }
        @{ Command = 'Remove-TestEnvironment'; Target = 'Remove-{0}Environment' }
        @{ Command = 'Repair-TestEnvironment'; Target = 'Test-{0}Environment' }
        @{ Command = 'Test-TestEnvironment'; Target = 'Test-{0}Environment' }
        @{ Command = 'Update-TestContainment'; Target = 'Update-{0}Containment' }
    )
}

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite calls Connect-TestEnvironment in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
    $script:SavedProvider = InModuleScope TestEnvironment { $script:ActiveProvider }
}

AfterAll {
    InModuleScope TestEnvironment -Parameters @{ Saved = $script:SavedProvider } {
        param($Saved)
        $script:ActiveProvider = $Saved
    }
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'The commands every provider shares' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment { $script:ActiveProvider = $null }
    }

    Context 'Error Handling' {

        It '<Command> ends with an id of its own without a connection, under <Preference>' -ForEach (
            $script:Shared | ForEach-Object {
                foreach ($preference in 'Stop', 'Continue') { $_ + @{ Preference = $preference } }
            }
        ) {
            { & $Command -ErrorAction $Preference } |
                Should-Throw -FullyQualifiedErrorId "TestEnvironmentNotConnected,$Command"
        }

        It '<Command> names the command that the provider lacks, and runs nothing' -ForEach $script:Shared {
            InModuleScope TestEnvironment { $script:ActiveProvider = 'Nowhere' }

            $failure = { & $Command -ErrorAction Continue } |
                Should-Throw -FullyQualifiedErrorId "TestEnvironmentCommandNotImplemented,$Command"

            $failure.Exception.Message |
                Should-Be "The Nowhere provider does not implement $($Target -f 'Nowhere')."
        }

        It 'does not call it repaired when the provider names no step for its checks' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'Okta'
                Mock Get-Variable { } -ParameterFilter { $Name -eq 'OktaRepairStep' }
                Mock Test-OktaEnvironment { }

                { Repair-TestEnvironment -ErrorAction Continue } |
                    Should-Throw -FullyQualifiedErrorId 'RepairNotSupported,Repair-TestEnvironment'

                Should-NotInvoke Test-OktaEnvironment
            }
        }
    }

    Context 'A failed Connect-TestEnvironment' {

        It 'passes the error of the provider on, and leaves no provider active, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Connect-ADEnvironment {
                    $exception = [System.InvalidOperationException]::new('The token was refused.')
                    throw [System.Management.Automation.ErrorRecord]::new(
                        $exception, 'Refused', 'PermissionDenied', $null)
                }

                $connectArgs = @{ Provider = 'AD'; ErrorAction = $Preference }
                { Connect-TestEnvironment @connectArgs } |
                    Should-Throw -FullyQualifiedErrorId 'Refused,*' -ExceptionMessage 'The token was refused.'

                $script:ActiveProvider | Should-BeNull
            }
        }

        It 'says so when the provider returned no connection, and leaves none active' {
            InModuleScope TestEnvironment {
                Mock Connect-ADEnvironment { }

                { Connect-TestEnvironment -Provider AD -ErrorAction Continue } |
                    Should-Throw -FullyQualifiedErrorId 'TestEnvironmentNoConnection,Connect-TestEnvironment'

                $script:ActiveProvider | Should-BeNull
            }
        }

        It 'names the providers there are when the one asked for is not loaded' {
            InModuleScope TestEnvironment {
                $loaded = $script:TestEnvironmentProvider
                try {
                    $script:TestEnvironmentProvider = @{ Okta = $loaded['Okta'] }

                    $expected = @{
                        FullyQualifiedErrorId = 'TestEnvironmentProviderNotLoaded,*'
                        ExceptionMessage = "No provider called 'AD' is loaded. Available: Okta"
                    }
                    { Connect-TestEnvironment -Provider AD -ErrorAction Continue } | Should-Throw @expected
                } finally {
                    $script:TestEnvironmentProvider = $loaded
                }
            }
        }
    }
}
