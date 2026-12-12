#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The delegated scopes an interactive session asks for are derived from the service app's
    permission list rather than typed a second time, so the two cannot drift. Two names must
    differ, and both are the difference between an interactive session that can do the whole
    job and one that fails halfway: the device permission has no delegated form, and the
    OwnedBy grant that is right for the service app is wrong for a person who has to remove
    what the service app refuses. The device-code request has to carry the result correctly:
    Graph scopes prefixed with the resource, OpenID scopes bare, offline_access always.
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

Describe 'New-EntraDeviceCodeToken scope request' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestBody = $null
            # The first request is the device-code request; capturing its body and then
            # throwing keeps the test from ever polling for a token.
            Mock Invoke-WebRequest {
                $script:TestBody = [System.Text.Encoding]::UTF8.GetString($Body)
                throw 'stop after the device-code request'
            }
            Mock Write-Host { }
        }
    }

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

Describe 'Connect-EntraEnvironment -Interactive' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:AskedScope = $null
            Mock New-EntraDeviceCodeToken {
                $script:AskedScope = $Scope
                @{ AccessToken = 't'; RefreshToken = 'r'; ExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1) }
            }
            Mock Get-EntraTokenRole { @() }
            Mock Get-EntraBootstrapState { throw 'not under test' }
            Mock Invoke-EntraRequest {
                [PSCustomObject]@{ value = @([PSCustomObject]@{
                            id = '00000000-0000-0000-0000-000000000001'; displayName = 'Contoso'
                            verifiedDomains = @([PSCustomObject]@{ name = 'contoso.onmicrosoft.com'; isInitial = $true })
                        })
                }
            }
        }
    }

    It 'keeps the request''s error as the inner exception when the organisation cannot be read' {
        # The message is a concatenation. Built by New-Object, the concatenation and the inner
        # exception were bound as one argument, so InnerException was null and the message
        # ended with the inner exception's text a second time.
        InModuleScope TestEnvironment {
            Mock Invoke-EntraRequest { throw [System.InvalidOperationException]::new('Graph GET /organization failed with HTTP 403') }

            $thrown = $null
            try {
                Connect-EntraEnvironment -TenantId '00000000-0000-0000-0000-000000000001' -Interactive
            } catch { $thrown = $_ }

            $thrown | Should-NotBeNull
            $thrown.Exception.InnerException | Should-HaveType ([System.InvalidOperationException])
            $thrown.Exception.Message |
                Should-BeLikeString '*could not read /organization.*Directory.Read.All: Graph GET /organization failed with HTTP 403'
        }
    }

    It 'asks for nothing beyond .default by default, which is all a bootstrap needs' {
        # The person bootstrapping should not be asked to consent to eleven scopes they will
        # use for one command. The full list is opt-in.
        InModuleScope TestEnvironment {
            Connect-EntraEnvironment -TenantId '00000000-0000-0000-0000-000000000001' -Interactive

            @($script:AskedScope) | Should-BeCollection @('.default')
        }
    }

    It 'asks for the full delegated scope list under -FullAccess' {
        InModuleScope TestEnvironment {
            Connect-EntraEnvironment -TenantId '00000000-0000-0000-0000-000000000001' -Interactive -FullAccess

            @($script:AskedScope) | Should-BeCollection @(Get-EntraDelegatedScope)
        }
    }

    It 'lets an explicit -Scope win over both defaults' {
        InModuleScope TestEnvironment {
            Connect-EntraEnvironment -TenantId '00000000-0000-0000-0000-000000000001' -Interactive -FullAccess -Scope 'User.Read'

            @($script:AskedScope) | Should-BeCollection @('User.Read')
        }
    }
}
