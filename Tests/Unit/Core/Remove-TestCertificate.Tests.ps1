#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Remove-TestCertificate' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # Nothing here may reach the certificate store of the person who runs the tests.
            Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
            Mock Test-Path { $true }
            Mock Remove-Item { }
        }
    }

    Context 'Core Functionality' {

        It 'deletes the key with the certificate on Windows, by its thumbprint in the personal store' {
            InModuleScope TestEnvironment {
                Remove-TestCertificate -Thumbprint 'AB12' -Confirm:$false | Should-BeTrue

                Should-Invoke Remove-Item -Times 1 -Exactly -ExclusiveFilter {
                    $LiteralPath -eq 'Cert:\CurrentUser\My\AB12' -and $DeleteKey
                }
            }
        }

        It 'says false and removes nothing when no certificate has the thumbprint' {
            InModuleScope TestEnvironment {
                Mock Test-Path { $false }

                Remove-TestCertificate -Thumbprint 'AB12' -Confirm:$false | Should-BeFalse

                Should-Invoke Remove-Item -Times 0 -Exactly
            }
        }

        It 'removes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                Remove-TestCertificate -Thumbprint 'AB12' -WhatIf | Should-BeFalse

                Should-Invoke Remove-Item -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the error when the store refuses the removal' {
            InModuleScope TestEnvironment {
                Mock Remove-Item { throw 'Access is denied.' }

                { Remove-TestCertificate -Thumbprint 'AB12' -Confirm:$false } |
                    Should-Throw -ExceptionMessage 'Access is denied.'
            }
        }
    }
}
