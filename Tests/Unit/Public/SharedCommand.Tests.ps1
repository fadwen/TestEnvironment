#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The commands that every provider shares find the provider's own command and hand their work to it.
    These tests are about that hand-over: how each of them fails before there is anything to hand over,
    with an id a caller can read, and that nothing of the provider runs then. What a provider does with
    the work has its own suites.
#>

BeforeDiscovery {
    $providerRoot = Join-Path -Path $PSScriptRoot -ChildPath '../../../Providers'
    $script:ProviderCase = @(Get-ChildItem -LiteralPath $providerRoot -Directory |
            ForEach-Object { @{ Provider = $_.Name } })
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

    Context 'A failed Connect-TestEnvironment after an earlier connection' {

        BeforeEach {
            InModuleScope TestEnvironment {
                # The provider's parameters are not what these tests are about, and a stand-in for its
                # command needs none.
                Mock Get-TestProviderParameter {
                    [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
                }
            }
        }

        It 'drops the earlier <Provider> connection when <Case>, and no other' -ForEach @(
            foreach ($row in $script:ProviderCase) {
                $row + @{ Case = 'the new one is refused'; IsRefused = $true; IsPreview = $false }
                $row + @{ Case = 'the provider returns none'; IsRefused = $false; IsPreview = $false }
                $row + @{ Case = 'one is refused in a preview'; IsRefused = $true; IsPreview = $true }
            }
        ) {
            $testArgs = @{ Provider = $Provider; IsRefused = $IsRefused; IsPreview = $IsPreview }
            InModuleScope TestEnvironment -Parameters $testArgs {
                param($Provider, $IsRefused, $IsPreview)
                if ($IsRefused) {
                    Mock Resolve-TestProviderCommand { { throw 'The token was refused.' } }
                    $message = 'The token was refused.'
                } else {
                    Mock Resolve-TestProviderCommand { { } }
                    $message = "The $Provider provider did not return a connection."
                }
                $other = if ($Provider -eq 'Okta') { 'Entra' } else { 'Okta' }
                Set-Variable -Name "${other}Connection" -Scope Script -Value @{ Name = 'other' }
                Set-Variable -Name "${Provider}Connection" -Scope Script -Value @{
                    Name = 'earlier'
                    Client = $null
                    ClientSecret = $null
                    AccessToken = 'example'
                }
                $script:ActiveProvider = $Provider

                {
                    # A connect runs for real under this preference, and so does what a failed one undoes.
                    $WhatIfPreference = $IsPreview
                    Connect-TestEnvironment -Provider $Provider -ErrorAction Continue
                } | Should-Throw -ExceptionMessage $message

                $script:ActiveProvider | Should-BeNull
                Get-Variable -Name "${Provider}Connection" -Scope Script -ValueOnly | Should-BeNull
                (Get-Variable -Name "${other}Connection" -Scope Script -ValueOnly).Name | Should-Be 'other'
            }
        }

        It 'releases what the connection holds through <Command>' -ForEach @(
            @{ Provider = 'AD'; Command = 'Clear-ADTestConnection' }
            @{ Provider = 'FreeIPA'; Command = 'Clear-FreeIPAConnection' }
            @{ Provider = 'OneLogin'; Command = 'Clear-OneLoginConnection' }
            @{ Provider = 'PingOne'; Command = 'Clear-PingOneConnection' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Provider = $Provider; Command = $Command } {
                param($Provider, $Command)
                Mock Resolve-TestProviderCommand { { throw 'The token was refused.' } }
                Mock -CommandName $Command { }

                $connectArgs = @{ Provider = $Provider; ErrorAction = 'Continue' }
                { Connect-TestEnvironment @connectArgs } | Should-Throw -ExceptionMessage 'The token was refused.'

                Should-Invoke -CommandName $Command -Times 1 -Exactly
            }
        }

        It 'keeps the connection that succeeds' {
            InModuleScope TestEnvironment {
                Mock Resolve-TestProviderCommand {
                    {
                        $script:OktaConnection = @{ Name = 'new' }
                        [PSCustomObject]@{ OrgUrl = 'https://example.test' }
                    }
                }

                Connect-TestEnvironment -Provider Okta

                $script:ActiveProvider | Should-Be 'Okta'
                $script:OktaConnection.Name | Should-Be 'new'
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
                    $script:ActiveProvider = 'Okta'
                    { Connect-TestEnvironment -Provider AD -ErrorAction Continue } | Should-Throw @expected

                    # The next command would otherwise run against the provider of the earlier connect.
                    $script:ActiveProvider | Should-BeNull
                } finally {
                    $script:TestEnvironmentProvider = $loaded
                }
            }
        }
    }
}
