#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    After an interactive sign-in the module tells the person whether to bootstrap, and with
    which command. That decision rests on two facts from two places - a tagged application in
    the tenant, and a credential record on this machine - and every combination of them is a
    different instruction. Each combination is pinned here, including the one where the
    delegated token cannot list applications at all, because sending someone to
    New-TestServiceApp when the app exists, or to Connect-TestEnvironment with a record whose
    application is gone, both cost a confused ten minutes at exactly the wrong moment.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'RecordPath', 'TenantApps'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Get-EntraBootstrapState' -Tag 'Unit' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
                AuthMode = 'DeviceCode'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ZZ-TEST-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            # The record lives under TestDrive so each test decides whether one exists.
            $script:RecordPath = Join-Path -Path $TestDrive -ChildPath 'tenant.serviceapp.json'
            Remove-Item -LiteralPath $script:RecordPath -Force -ErrorAction SilentlyContinue
            Mock Get-TestCredentialPath { $script:RecordPath }

            # The commands differ by platform, and the suite may run on any of them.
            Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }

            # What the tenant holds. The service app is recognised by its tag, not its name,
            # and an untagged app with the prefix is a seeded object, not a bootstrap.
            $script:TenantApps = @()
            Mock Invoke-EntraRequest {
                if ($Method -eq 'GET' -and $Path -eq '/applications') { return $script:TenantApps }
                throw "Unexpected request $Method $Path"
            }
        }
    }

    Context 'Core Functionality' {

        It 'says ReadyToConnect when the record names an app that is in the tenant' {
            InModuleScope TestEnvironment {
                $script:TenantApps = @([PSCustomObject]@{ id = 'obj'; appId = 'client-1'; displayName = 'ZZ-TEST-ServiceApp'; tags = @('ZZ-TEST-seed', 'EntraEnvironmentServiceApp') })
                @{ clientId = 'client-1'; keyProtection = 'SecretStore'; vaultName = 'EntraEnvironment'; certificateThumbprint = 'ABC' } |
                    ConvertTo-Json | Set-Content -LiteralPath $script:RecordPath

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'ReadyToConnect'
                $state.RecordMatchesApp | Should-BeTrue
                $state.Commands[0] | Should-Be 'Connect-TestEnvironment -Provider Entra -TenantId 00000000-0000-0000-0000-000000000001 -UseSecretStore'
                $state.Commands | Should-ContainCollection @('Get-TestServiceApp -TestCredential')
            }
        }

        It 'names the client id and thumbprint when the key is in the certificate store' {
            InModuleScope TestEnvironment {
                $script:TenantApps = @([PSCustomObject]@{ id = 'obj'; appId = 'client-1'; displayName = 'ZZ-TEST-ServiceApp'; tags = @('EntraEnvironmentServiceApp') })
                @{ clientId = 'client-1'; certificateThumbprint = 'ABC123' } |
                    ConvertTo-Json | Set-Content -LiteralPath $script:RecordPath

                $state = Get-EntraBootstrapState

                $state.KeyProtection | Should-Be 'CertificateStore'
                $state.Commands[0] | Should-Be 'Connect-TestEnvironment -Provider Entra -TenantId 00000000-0000-0000-0000-000000000001 -ClientId client-1 -CertificateThumbprint ABC123'
            }
        }

        It 'says AppWithoutCredential when the app exists and this machine has no record' {
            InModuleScope TestEnvironment {
                $script:TenantApps = @([PSCustomObject]@{ id = 'obj'; appId = 'client-1'; displayName = 'ZZ-TEST-ServiceApp'; tags = @('EntraEnvironmentServiceApp') })

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'AppWithoutCredential'
                $state.RecordExists | Should-BeFalse
                $state.Commands | Should-BeCollection @('New-TestServiceApp -Force')
            }
        }

        It 'says AppWithoutCredential when the record names a different app than the tenant holds' {
            # A record copied from another machine, or left from a bootstrap that was since
            # replaced elsewhere. Connecting with it fails at token time; -Force is the answer.
            InModuleScope TestEnvironment {
                $script:TenantApps = @([PSCustomObject]@{ id = 'obj'; appId = 'client-2'; displayName = 'ZZ-TEST-ServiceApp'; tags = @('EntraEnvironmentServiceApp') })
                @{ clientId = 'client-1'; keyProtection = 'SecretStore' } | ConvertTo-Json | Set-Content -LiteralPath $script:RecordPath

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'AppWithoutCredential'
                $state.RecordMatchesApp | Should-BeFalse
                $state.Commands | Should-BeCollection @('New-TestServiceApp -Force')
            }
        }

        It 'says StaleRecord when the record names an app the tenant no longer has' {
            InModuleScope TestEnvironment {
                @{ clientId = 'client-1'; keyProtection = 'SecretStore' } | ConvertTo-Json | Set-Content -LiteralPath $script:RecordPath

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'StaleRecord'
                $state.Commands | Should-BeCollection @('New-TestServiceApp')
            }
        }

        It 'says NothingYet on a tenant that has never been bootstrapped from anywhere' {
            InModuleScope TestEnvironment {
                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'NothingYet'
                $state.Commands[0] | Should-Be 'New-TestServiceApp'
            }
        }

        It 'names -UseSecretStore in every bootstrap command off Windows, where it is required: <Case>' -ForEach @(
            @{ Case = 'nothing yet'; HasApp = $false; HasRecord = $false
                Expected = @('New-TestServiceApp -UseSecretStore')
            }
            @{ Case = 'an app without a record'; HasApp = $true; HasRecord = $false
                Expected = @('New-TestServiceApp -UseSecretStore -Force')
            }
            @{ Case = 'a stale record'; HasApp = $false; HasRecord = $true
                Expected = @('New-TestServiceApp -UseSecretStore')
            }
        ) {
            $case = @{ HasApp = $HasApp; HasRecord = $HasRecord; Expected = $Expected }
            InModuleScope TestEnvironment -Parameters $case {
                param($HasApp, $HasRecord, $Expected)
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Linux' } }
                if ($HasApp) {
                    $script:TenantApps = @([PSCustomObject]@{
                            id = 'obj'; appId = 'client-1'; displayName = 'ZZ-TEST-ServiceApp'
                            tags = @('EntraEnvironmentServiceApp')
                        })
                }
                if ($HasRecord) {
                    @{ clientId = 'gone'; keyProtection = 'SecretStore' } | ConvertTo-Json |
                        Set-Content -LiteralPath $script:RecordPath
                }

                $state = Get-EntraBootstrapState

                $state.Commands | Should-BeCollection $Expected
            }
        }

        It 'suggests only the replacement off Windows for a key in the certificate store: <Case>' -ForEach @(
            @{ Case = 'the app is in the tenant'; Readable = $true; Scenario = 'AppWithoutCredential'
                Expected = @('New-TestServiceApp -UseSecretStore -Force')
            }
            @{ Case = 'the tenant cannot be read'; Readable = $false; Scenario = 'Unknown'
                Expected = @('New-TestServiceApp -UseSecretStore', 'New-TestServiceApp -UseSecretStore -Force')
            }
        ) {
            $case = @{ Readable = $Readable; Scenario = $Scenario; Expected = $Expected }
            InModuleScope TestEnvironment -Parameters $case {
                param($Readable, $Scenario, $Expected)
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Linux' } }
                $script:TenantApps = @([PSCustomObject]@{
                        id = 'obj'; appId = 'client-1'; displayName = 'ZZ-TEST-ServiceApp'
                        tags = @('EntraEnvironmentServiceApp')
                    })
                if (-not $Readable) { Mock Invoke-EntraRequest { throw 'accessDenied' } }
                @{ clientId = 'client-1'; certificateThumbprint = 'ABC123' } | ConvertTo-Json |
                    Set-Content -LiteralPath $script:RecordPath

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be $Scenario
                $state.Commands | Should-BeCollection $Expected
            }
        }

        It 'names -UseSecretStore in both bootstrap commands off Windows when the tenant cannot be read' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Linux' } }
                Mock Invoke-EntraRequest { throw 'accessDenied' }

                $state = Get-EntraBootstrapState

                $state.Commands | Should-BeCollection @(
                    'New-TestServiceApp -UseSecretStore', 'New-TestServiceApp -UseSecretStore -Force'
                )
            }
        }

        It 'does not mistake a seeded application for the service app' {
            # Same prefix, no tag. It is one of the applications New-EntraApplication creates, and
            # treating it as the bootstrap would send the person to connect as something that has
            # no credential at all.
            InModuleScope TestEnvironment {
                $script:TenantApps = @([PSCustomObject]@{ id = 'obj'; appId = 'seeded'; displayName = 'ZZ-TEST-Expense Portal'; tags = @('ZZ-TEST-seed') })

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'NothingYet'
                $state.Applications.Count | Should-Be 0
            }
        }
    }

    Context 'Error Handling' {

        It 'says Unknown, with both options, when the sign-in cannot list applications' {
            # A delegated token without Application.Read.All. Not knowing is reported as such
            # rather than as "nothing yet", which would send the person to create a duplicate.
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest { throw "HTTP 403: Insufficient privileges to complete the operation.`r`n" }
                @{ clientId = 'client-1'; keyProtection = 'SecretStore' } | ConvertTo-Json | Set-Content -LiteralPath $script:RecordPath

                $state = Get-EntraBootstrapState

                $state.Scenario | Should-Be 'Unknown'
                $state.TenantChecked | Should-BeFalse
                # The advice adds a sentence to it.
                $state.CheckError | Should-Be 'HTTP 403: Insufficient privileges to complete the operation'
                $state.Commands[0] | Should-MatchString '^Connect-TestEnvironment -Provider Entra'
                $state.Commands[1] | Should-Be 'New-TestServiceApp -Force'
            }
        }
    }
}
