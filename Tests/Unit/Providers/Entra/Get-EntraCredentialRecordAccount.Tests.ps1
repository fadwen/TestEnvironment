#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The lookup New-EntraServiceApp gives Assert-TestCredentialRecordFree: whether the app a
    credential record names is another one that still exists.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'AskedPath'
        )
    }
}

Describe 'Get-EntraCredentialRecordAccount' -Tag 'Unit', 'Private', 'Safety' {

    BeforeAll {
        $script:Find = {
            param([string]$Json, [string[]]$Skip)
            InModuleScope TestEnvironment -Parameters @{ Json = $Json; Skip = $Skip } {
                param($Json, $Skip)
                $record = ConvertFrom-Json -InputObject $Json
                $connection = @{ TenantId = 'tenant-1' }
                Get-EntraCredentialRecordAccount -Record $record -Connection $connection -SkipClientId @($Skip)
            }
        }
    }

    Context 'Core Functionality' {

        BeforeEach {
            InModuleScope TestEnvironment {
                $script:AskedPath = $null
                Mock Invoke-EntraRequest {
                    $script:AskedPath = $Path
                    [PSCustomObject]@{ id = 'object-1'; appId = 'client-1'; displayName = 'ENTRALAB-ServiceApp' }
                }
            }
        }

        It 'returns the display name of an app that still exists, asked for by its client id' {
            $name = & $script:Find '{"tenantId":"tenant-1","clientId":"client-1"}' @()

            $name | Should-Be 'ENTRALAB-ServiceApp'
            InModuleScope TestEnvironment { $script:AskedPath | Should-Be "/applications(appId='client-1')" }
        }

        It 'asks nothing for the app a bootstrap is replacing' {
            $name = & $script:Find '{"tenantId":"tenant-1","clientId":"client-1"}' @('client-1')

            $name | Should-BeNull
            Should-Invoke -CommandName Invoke-EntraRequest -ModuleName TestEnvironment -Times 0 -Exactly
        }

        It 'returns nothing when Graph answers 404' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    $failure = [System.Exception]::new('Graph GET failed with HTTP 404: not found')
                    $failure.Data['EntraStatusCode'] = 404
                    throw $failure
                }
            }

            & $script:Find '{"tenantId":"tenant-1","clientId":"client-1"}' @() | Should-BeNull
        }
    }

    Context 'Error Handling' {

        It 'ends with an error for a record that names no app' {
            { & $script:Find '{"tenantId":"tenant-1"}' @() } |
                Should-Throw -FullyQualifiedErrorId 'EntraCredentialRecordNamesNoApp,*'
        }

        It 'passes on a lookup that failed for another reason, because the app may still exist' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    $failure = [System.Exception]::new('Graph GET failed with HTTP 503: unavailable')
                    $failure.Data['EntraStatusCode'] = 503
                    throw $failure
                }
            }

            { & $script:Find '{"tenantId":"tenant-1","clientId":"client-1"}' @() } |
                Should-Throw -ExceptionMessage '*HTTP 503*'
        }
    }
}
