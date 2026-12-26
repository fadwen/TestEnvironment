#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-TestCertificate' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Error Handling' {

        It 'names the replacement and does not search the store for a thumbprint on <Platform>' -ForEach @(
            @{ Platform = 'Linux' }
            @{ Platform = 'macOS' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Platform = $Platform } {
                param($Platform)
                $runtime = [PSCustomObject]@{ Platform = $Platform }
                Mock Get-TestRuntime { $runtime }
                Mock Get-ChildItem { }

                { Get-TestCertificate -Thumbprint ('AB' * 20) } |
                    Should-Throw -ExceptionMessage ('*on Windows only*-CertificatePath*' +
                        'New-TestServiceApp -Force -UseSecretStore*')

                Should-Invoke Get-ChildItem -Times 0 -Exactly
            }
        }

        It 'searches both stores on Windows and says that neither has it' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
                Mock Get-ChildItem { }

                { Get-TestCertificate -Thumbprint ('AB' * 20) } |
                    Should-Throw -ExceptionMessage 'No certificate with thumbprint*'

                Should-Invoke Get-ChildItem -Times 2 -Exactly
            }
        }
    }
}
