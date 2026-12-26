#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The pin aims every ActiveDirectory and DNS call at the domain controller the connection chose, so
    discovery cannot hand back another one halfway through a run. It is a change to the module's own
    default parameter values, never to the caller's session.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite calls the real Disconnect-ADEnvironment, which drops the connection in the module
    # the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Set-ADTestServerPin' -Tag 'Unit', 'Private', 'Safety' {

    AfterEach {
        InModuleScope TestEnvironment { Set-ADTestServerPin -Clear }
    }

    Context 'Core Functionality' {

        It 'aims every AD and DNS call at one controller without touching the caller''s session' {
            $before = $PSDefaultParameterValues.Count

            InModuleScope TestEnvironment {
                Set-ADTestServerPin -Server 'dc01.contoso.com'
                $script:PSDefaultParameterValues['*-AD*:Server'] | Should-Be 'dc01.contoso.com'
                $script:PSDefaultParameterValues['*-DnsServer*:ComputerName'] | Should-Be 'dc01.contoso.com'
            }

            # Module scope, so nothing is written into the session that imported the module.
            $PSDefaultParameterValues.Count | Should-Be $before
        }

        It 'replaces a previous pin rather than stacking, and clears completely' {
            InModuleScope TestEnvironment {
                Set-ADTestServerPin -Server 'first.contoso.com'
                Set-ADTestServerPin -Server 'second.contoso.com'
                $script:PSDefaultParameterValues['*-AD*:Server'] | Should-Be 'second.contoso.com'

                Set-ADTestServerPin -Clear
                $script:PSDefaultParameterValues.ContainsKey('*-AD*:Server') | Should-BeFalse
                $script:PSDefaultParameterValues.ContainsKey('*-DnsServer*:ComputerName') | Should-BeFalse
            }
        }

        It 'is cleared by disconnecting, so the next connection is not aimed at the last one' {
            InModuleScope TestEnvironment {
                Mock Write-TestMessage { }
                Set-ADTestServerPin -Server 'dc01.contoso.com'
                Disconnect-ADEnvironment
                $script:PSDefaultParameterValues.ContainsKey('*-AD*:Server') | Should-BeFalse
            }
        }
    }
}
