#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The delegated scopes an interactive session asks for are derived from the service app's
    permission list rather than typed a second time, so the two cannot drift. Two names must
    differ, and both are the difference between an interactive session that can do the whole
    job and one that fails halfway: the device permission has no delegated form, and the
    OwnedBy grant that is right for the service app is wrong for a person who has to remove
    what the service app refuses.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:Csv = @(Import-Csv -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Entra\Data\EntraServiceAppPermissions.csv') -Encoding UTF8)
}


Describe 'Get-EntraDelegatedScope' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'carries every permission in the CSV, in its delegated form' {
            $expected = @($script:Csv | ForEach-Object {
                    switch ($_.Permission) {
                        'Device.ReadWrite.All' { 'Directory.AccessAsUser.All' }
                        'Application.ReadWrite.OwnedBy' { 'Application.ReadWrite.All' }
                        default { $_ }
                    }
                } | Sort-Object -Unique)
            InModuleScope TestEnvironment -Parameters @{ expected = $expected } {
                param($expected)
                $scopes = @(Get-EntraDelegatedScope)
                @($scopes | Where-Object { $_ -notin 'openid', 'offline_access' }) | Should-BeCollection $expected
            }
        }

        It 'asks for the broad application scope, never the OwnedBy one' {
            InModuleScope TestEnvironment {
                $scopes = @(Get-EntraDelegatedScope)
                $scopes | Should-ContainCollection @('Application.ReadWrite.All')
                $scopes | Should-NotContainCollection @('Application.ReadWrite.OwnedBy')
            }
        }

        It 'asks for the delegated device scope in place of the application-only one' {
            InModuleScope TestEnvironment {
                $scopes = @(Get-EntraDelegatedScope)
                $scopes | Should-ContainCollection @('Directory.AccessAsUser.All')
                $scopes | Should-NotContainCollection @('Device.ReadWrite.All')
            }
        }

        It 'ends with the OpenID scopes the device-code flow needs' {
            InModuleScope TestEnvironment {
                $scopes = @(Get-EntraDelegatedScope)
                $scopes[-2..-1] | Should-BeCollection @('openid', 'offline_access')
            }
        }
    }
}
