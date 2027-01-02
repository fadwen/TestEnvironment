#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Remove-OktaObject' -Tag 'Unit', 'Private', 'Destructive' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest { }
        }
    }

    Context 'Core Functionality' {

        It 'deactivates an active object, deletes it and returns nothing' {
            InModuleScope TestEnvironment {
                $item = [PSCustomObject]@{ id = 'a1'; status = 'ACTIVE' }
                $output = @(Remove-OktaObject -Path '/api/v1/apps/a1' -InputObject $item)

                $output | Should-BeCollection -Count 0
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/apps/a1/lifecycle/deactivate'
                }
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'DELETE' -and $Path -eq '/api/v1/apps/a1' -and $IgnoreStatus -contains 404
                }
            }
        }

        It 'still deletes when the deactivation is refused, because its reply may have been lost' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw 'Okta POST failed with HTTP 400' } -ParameterFilter {
                    $Method -eq 'POST'
                }

                $item = [PSCustomObject]@{ id = 'a1'; status = 'ACTIVE' }
                Remove-OktaObject -Path '/api/v1/apps/a1' -InputObject $item -ErrorAction Stop

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' }
            }
        }
    }

    Context 'Error Handling' {

        It 'names both requests when both are refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw "Okta $Method failed" }

                $item = [PSCustomObject]@{ id = 'a1'; status = 'ACTIVE' }
                { Remove-OktaObject -Path '/api/v1/apps/a1' -InputObject $item } |
                    Should-Throw -FullyQualifiedErrorId 'OktaObjectNotDeleted,*' -ExceptionMessage (
                        'Okta DELETE failed. It could not be deactivated before that: Okta POST failed')
            }
        }

        It 'says that the object is inactive now when only the deletion is refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw 'Okta DELETE failed.' } -ParameterFilter { $Method -eq 'DELETE' }

                $item = [PSCustomObject]@{ id = 'a1'; status = 'ACTIVE' }
                { Remove-OktaObject -Path '/api/v1/apps/a1' -InputObject $item } |
                    Should-Throw -FullyQualifiedErrorId 'OktaObjectNotDeleted,*' -ExceptionMessage (
                        'Okta DELETE failed. It was deactivated before that and is inactive now.')
            }
        }

        It 'passes the refused deletion on as it is when the object is inactive' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw "Okta $Method failed" }

                $item = [PSCustomObject]@{ id = 'a1'; status = 'INACTIVE' }
                { Remove-OktaObject -Path '/api/v1/apps/a1' -InputObject $item } |
                    Should-Throw -ExceptionMessage 'Okta DELETE failed'
            }
        }
    }
}
