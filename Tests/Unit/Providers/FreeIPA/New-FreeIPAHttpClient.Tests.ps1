#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    No request is made here: a client is built and looked at, and disposed.

    Only the client built without a pinned authority is covered. The pinned one is built by
    the compiled handler, which needs a certificate authority to pin.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'New-FreeIPAHttpClient' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'builds a client that follows no redirect, so the session cookie stays with the realm' {
            InModuleScope TestEnvironment {
                $http = New-FreeIPAHttpClient -BaseUrl 'https://ipa.example.com'
                $http | Should-HaveType 'FreeIPAHttpClient'
                try {
                    # The handler is a private field of the client, named differently by the
                    # two frameworks.
                    $flags = [System.Reflection.BindingFlags]'Instance, NonPublic'
                    $fields = @(
                        foreach ($name in '_handler', 'handler') {
                            [System.Net.Http.HttpMessageInvoker].GetField($name, $flags)
                        }
                    ) | Where-Object -FilterScript { $null -ne $_ }
                    @($fields).Count | Should-Be 1

                    $handler = @($fields)[0].GetValue($http.Client)
                    $handler | Should-HaveType ([System.Net.Http.HttpClientHandler])
                    $handler.AllowAutoRedirect | Should-BeFalse
                    $handler.UseCookies | Should-BeTrue
                } finally {
                    $http.Client.Dispose()
                }
            }
        }
    }
}
