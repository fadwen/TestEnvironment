#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The device-code request has to carry the scopes correctly: Graph scopes prefixed with the
    resource, OpenID scopes bare, offline_access always.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestBody'
        )
    }
}


Describe 'New-EntraDeviceCodeToken' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestBody = $null
            # The first request is the device-code request; capturing its body and then
            # throwing keeps the test from ever polling for a token.
            Mock Invoke-WebRequest {
                $script:TestBody = [System.Text.Encoding]::UTF8.GetString($Body)
                throw 'stop after the device-code request'
            }
            Mock Write-TestInformation { }
        }
    }

    Context 'Core Functionality' {

        It 'prefixes Graph scopes with the resource, leaves OpenID scopes bare, and always adds offline_access' {
            InModuleScope TestEnvironment {
                try { $null = New-EntraDeviceCodeToken -TenantId t -Scope @('User.ReadWrite.All', 'openid') -ErrorAction SilentlyContinue } catch { $null = $_ }

                $pair = @(($script:TestBody -split '&') | Where-Object { $_ -like 'scope=*' })[0]
                $scope = [uri]::UnescapeDataString($pair.Substring(6))
                $scope | Should-Be 'https://graph.microsoft.com/User.ReadWrite.All openid offline_access'
            }
        }

        It 'sends .default as the resource default' {
            InModuleScope TestEnvironment {
                try { $null = New-EntraDeviceCodeToken -TenantId t -Scope '.default' -ErrorAction SilentlyContinue } catch { $null = $_ }

                $pair = @(($script:TestBody -split '&') | Where-Object { $_ -like 'scope=*' })[0]
                $scope = [uri]::UnescapeDataString($pair.Substring(6))
                $scope | Should-Be 'https://graph.microsoft.com/.default offline_access'
            }
        }

        It 'defaults to .default when no scope is given' {
            InModuleScope TestEnvironment {
                try { $null = New-EntraDeviceCodeToken -TenantId t -ErrorAction SilentlyContinue } catch { $null = $_ }

                $script:TestBody | Should-MatchString '\.default'
            }
        }
    }
}
