#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The UPN suffix is compared with the tenant's verified domains and becomes part of every
    seeded user's name, so it is checked before anything is sent: padding around a verified
    domain is ignored, and a value of only whitespace is refused rather than failing the
    verified-domain check with a message that names a domain which looks verified. An
    interactive sign-in asks for as little as a bootstrap needs unless it is told otherwise.
    Every call that would leave the machine is mocked.
#>

BeforeAll {
    $testsRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $moduleRoot = Split-Path -Path $testsRoot -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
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
            'AskedScope'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Connect-EntraEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = $null

            Mock Write-Verbose { }
            Mock Get-TestCertificate {
                [PSCustomObject]@{ Thumbprint = 'AB12'; NotAfter = [datetime]'2030-01-01' }
            }
            Mock Get-EntraAccessToken { 'token' }
            Mock Invoke-EntraRequest {
                @{
                    value = @(
                        [PSCustomObject]@{
                            id = '00000000-0000-0000-0000-000000000001'
                            displayName = 'Contoso'
                            verifiedDomains = @(
                                [PSCustomObject]@{ name = 'contoso.onmicrosoft.com'; isInitial = $true }
                                [PSCustomObject]@{ name = 'contoso.com'; isInitial = $false }
                            )
                        }
                    )
                }
            }
            $script:AskedScope = $null
            Mock New-EntraDeviceCodeToken {
                $script:AskedScope = $Scope
                @{ AccessToken = 't'; RefreshToken = 'r'; ExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1) }
            }
            Mock Get-EntraTokenRole { @() }
            Mock Get-EntraBootstrapState { throw 'not under test' }
            Mock Get-EntraCapability { [PSCustomObject]@{ Known = $false; EntraP1 = $false; EntraP2 = $false } }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses a UPN suffix of only whitespace before anything is sent' {
            InModuleScope TestEnvironment {
                $connect = @{
                    TenantId = 'contoso.onmicrosoft.com'
                    ClientId = '11111111-1111-1111-1111-111111111111'
                    CertificateThumbprint = 'AB12'
                    UpnSuffix = '   '
                }
                { Connect-EntraEnvironment @connect } |
                    Should-Throw -FullyQualifiedErrorId 'UpnSuffixIsWhitespace,Connect-EntraEnvironment'
                Should-Invoke Get-EntraAccessToken -Times 0 -Exactly
                Should-Invoke Invoke-EntraRequest -Times 0 -Exactly
                $script:EntraConnection | Should-BeNull
            }
        }
    }

    Context 'Core Functionality' {

        It 'accepts a verified domain with whitespace around it and stores it without' {
            InModuleScope TestEnvironment {
                $connect = @{
                    TenantId = 'contoso.onmicrosoft.com'
                    ClientId = '11111111-1111-1111-1111-111111111111'
                    CertificateThumbprint = 'AB12'
                    UpnSuffix = ' contoso.com  '
                }
                Connect-EntraEnvironment @connect -ErrorAction Stop
                $script:EntraConnection.UpnSuffix | Should-BeString 'contoso.com' -CaseSensitive
            }
        }

        It '<Outcome> <Case>' -ForEach @(
            @{ Outcome = 'warns off Windows about'; Case = 'a key that the record says is in the certificate store'
                Platform = 'Linux'; Record = '{"certificateThumbprint":"ab12","keyProtection":"CertificateStore"}'; Warnings = 1
            }
            @{ Outcome = 'warns off Windows about'; Case = 'the key of a record from before the vault existed'
                Platform = 'macOS'; Record = '{"certificateThumbprint":"AB12"}'; Warnings = 1
            }
            @{ Outcome = 'says nothing on Windows about'; Case = 'a key in the certificate store'
                Platform = 'Windows'; Record = '{"certificateThumbprint":"AB12"}'; Warnings = 0
            }
            @{ Outcome = 'says nothing off Windows about'; Case = 'a certificate the record does not name'
                Platform = 'Linux'; Record = '{"certificateThumbprint":"CD34"}'; Warnings = 0
            }
            @{ Outcome = 'says nothing off Windows about'; Case = 'a key in a vault'
                Platform = 'Linux'; Record = '{"certificateThumbprint":"AB12","keyProtection":"SecretStore"}'; Warnings = 0
            }
            @{ Outcome = 'connects off Windows without a word about'; Case = 'a record that cannot be read'
                Platform = 'Linux'; Record = 'not json'; Warnings = 0
            }
        ) {
            $recordPath = Join-Path -Path $TestDrive -ChildPath 'tenant.serviceapp.json'
            [System.IO.File]::WriteAllText($recordPath, $Record)
            $case = @{ Platform = $Platform; RecordPath = $recordPath; Warnings = $Warnings }
            InModuleScope TestEnvironment -Parameters $case {
                param($Platform, $RecordPath, $Warnings)
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = $Platform } }
                # By the id that Graph gave: a domain name is a legal -TenantId.
                Mock Get-TestCredentialPath { $RecordPath } -ParameterFilter {
                    $TenantId -eq '00000000-0000-0000-0000-000000000001'
                }
                $connect = @{
                    TenantId = 'contoso.onmicrosoft.com'
                    ClientId = '11111111-1111-1111-1111-111111111111'
                    CertificateThumbprint = 'AB12'
                    ErrorAction = 'Stop'
                    WarningAction = 'SilentlyContinue'
                    WarningVariable = 'connectWarning'
                }
                Connect-EntraEnvironment @connect

                $script:EntraConnection.TenantName | Should-Be 'Contoso'
                @($connectWarning) | Should-BeCollection -Count $Warnings
                if ($Warnings) {
                    "$($connectWarning[0])" | Should-BeLikeString '*New-TestServiceApp -Force -UseSecretStore.'
                }
            }
        }

        It 'defaults to the routing domain when no suffix is given' {
            InModuleScope TestEnvironment {
                $connect = @{
                    TenantId = 'contoso.onmicrosoft.com'
                    ClientId = '11111111-1111-1111-1111-111111111111'
                    CertificateThumbprint = 'AB12'
                }
                Connect-EntraEnvironment @connect -ErrorAction Stop
                $script:EntraConnection.UpnSuffix | Should-BeString 'contoso.onmicrosoft.com' -CaseSensitive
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

    Context 'Error Handling' {

        It 'still refuses a suffix the tenant has not verified' {
            InModuleScope TestEnvironment {
                $connect = @{
                    TenantId = 'contoso.onmicrosoft.com'
                    ClientId = '11111111-1111-1111-1111-111111111111'
                    CertificateThumbprint = 'AB12'
                    UpnSuffix = 'fabrikam.com'
                }
                { Connect-EntraEnvironment @connect -ErrorAction Stop } |
                    Should-Throw -ExceptionMessage '*fabrikam.com is not a verified domain*'
                $script:EntraConnection | Should-BeNull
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

        It 'never breaks the connect that just succeeded' {
            # Whatever goes wrong in the lookup, the connection was already proven against
            # /organization and must stay usable. The banner is advice, not a gate.
            InModuleScope TestEnvironment {
                Mock Get-EntraBootstrapState { throw 'unexpected' }
                Mock Write-TestInformation { }
                Mock New-EntraDeviceCodeToken { @{ AccessToken = 't'; RefreshToken = 'r'; ExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1) } }
                Mock Get-EntraTokenRole { @() }
                Mock Invoke-EntraRequest {
                    [PSCustomObject]@{ value = @([PSCustomObject]@{
                                id = '00000000-0000-0000-0000-000000000001'; displayName = 'Contoso'
                                verifiedDomains = @([PSCustomObject]@{ name = 'contoso.onmicrosoft.com'; isInitial = $true })
                            })
                    }
                }

                $result = Connect-EntraEnvironment -TenantId '00000000-0000-0000-0000-000000000001' -Interactive -PassThru

                $result.TenantName | Should-Be 'Contoso'
                $script:EntraConnection.AuthMode | Should-Be 'DeviceCode'
            }
        }
    }
}
