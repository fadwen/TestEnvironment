#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The UPN suffix is compared with the tenant's verified domains and becomes part of every
    seeded user's name, so it is checked before anything is sent: padding around a verified
    domain is ignored, and a value of only whitespace is refused rather than failing the
    verified-domain check with a message that names a domain which looks verified. Every
    call that would leave the machine is mocked.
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
}


Describe 'Connect-EntraEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:SavedEntraConnection = $script:EntraConnection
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
            Mock Get-EntraCapability { [PSCustomObject]@{ Known = $false; EntraP1 = $false; EntraP2 = $false } }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = $script:SavedEntraConnection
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
    }
}
