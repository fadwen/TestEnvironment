#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Attaching a scope mapping to a provider is a PATCH of the provider's whole mapping list,
    and the list it was created with holds the standard OpenID scopes. Replace rather than
    merge and every token from that provider loses its email and profile claims, which is a
    failure nothing in the seed would notice. The merge is pinned, along with the skip for a
    provider that is not OAuth2 and the promise not to re-attach what is already there.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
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
            'ProviderPatches', 'TestCreated'
        )
    }
}


Describe 'New-AuthentikScopeMapping' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Applications') {
                    return @(
                        [PSCustomObject]@{ slug = 'zz-test-expenses'; provider = 21 }
                        [PSCustomObject]@{ slug = 'zz-test-payroll'; provider = 22 }
                        [PSCustomObject]@{ slug = 'zz-test-intranet'; provider = 23 }
                    )
                }
                @()
            }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            $script:ProviderPatches = @{}
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST' -and $Path -eq '/propertymappings/provider/scope/') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ pk = "map-$($script:TestCreated.Count)"; name = $Body.name }
                }
                if ($Method -eq 'GET' -and $Path -like '/providers/oauth2/2[12]/') {
                    return [PSCustomObject]@{ pk = 21; property_mappings = @('std-openid', 'std-email') }
                }
                if ($Method -eq 'GET' -and $Path -eq '/providers/oauth2/23/') {
                    if ($IgnoreStatus -contains 404) { return }
                    throw 'Authentik GET failed with HTTP 404: not found'
                }
                if ($Method -eq 'PATCH') { $script:ProviderPatches[$Path] = $Body; return $null }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every mapping with the prefix and the scope name as written' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikScopeMapping -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikScopeMappingResult'
                @($r.Mappings) | Should-All { $_ | Should-HaveType 'AuthentikScopeMapping' }

                $r.TotalMappings | Should-Be 3
                $r.CreatedMappings | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0
                $script:TestCreated[0].name | Should-Be 'ZZ-TEST-Lab Profile'
                $script:TestCreated[0].scope_name | Should-Be 'lab_profile'
                $script:TestCreated[0].expression | Should-MatchString 'labClearanceLevel'
            }
        }

        It 'attaches to the provider by merging with the mappings it already carries' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikScopeMapping -MappingName Lab-Profile -PassThru -Confirm:$false

                $r.ProvidersUpdated | Should-Be 2
                @($script:ProviderPatches['/providers/oauth2/21/'].property_mappings) | Should-BeCollection @('std-openid', 'std-email', 'map-1')
                @($script:ProviderPatches['/providers/oauth2/22/'].property_mappings) | Should-BeCollection @('std-openid', 'std-email', 'map-1')
            }
        }

        It 'does not re-attach a mapping the provider already has' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Method -eq 'POST') { return [PSCustomObject]@{ pk = 'map-1' } }
                    if ($Method -eq 'GET') { return [PSCustomObject]@{ property_mappings = @('std-openid', 'map-1') } }
                    if ($Method -eq 'PATCH') { $script:ProviderPatches[$Path] = $Body }
                    return $null
                }

                $r = New-AuthentikScopeMapping -MappingName Lab-Entitlements -PassThru -Confirm:$false

                $r.ProvidersUpdated | Should-Be 0
                $script:ProviderPatches.Count | Should-Be 0
                $r.Mappings[0].Applications | Should-BeCollection @('zz-test-expenses')
            }
        }

        It 'attaches nothing under -SkipProvider' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikScopeMapping -SkipProvider -Confirm:$false
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'PATCH' -or $Path -like '/providers/*' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikScopeMapping -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }

    Context 'Error Handling' {

        It 'does not take a provider that could not be read for one that is not OAuth2' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest { throw 'HTTP 503 from Authentik' } -ParameterFilter {
                    $Method -eq 'GET' -and $Path -like '/providers/oauth2/*'
                }

                $output = @(New-AuthentikScopeMapping -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output[0].Mappings | Should-BeCollection -Count $output[0].TotalMappings
                $output[0].Errors.Count | Should-BeGreaterThan 0
                $said = "Scope mapping '*' was created, but could not be attached to *: HTTP 503 from Authentik"
                $output[0].Errors | Should-All { $_ -like $said }
                @($output | Select-Object -Skip 1) | Should-All {
                    $_.FullyQualifiedErrorId -eq 'AuthentikScopeMappingNotAttached,New-AuthentikScopeMapping'
                }
            }
        }

        It 'skips a provider that is not OAuth2 and says so' {
            InModuleScope TestEnvironment {
                # A mapping row that names the proxy-fronted intranet does not exist in the CSV, so
                # the case is exercised by pointing the expenses application at the proxy provider.
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Applications') { return @([PSCustomObject]@{ slug = 'zz-test-expenses'; provider = 23 }) }
                    @()
                }

                $r = New-AuthentikScopeMapping -MappingName Lab-Entitlements -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedMappings | Should-Be 1
                $r.ProvidersUpdated | Should-Be 0
                @($r.Errors).Count | Should-Be 1
                $r.Errors[0] | Should-MatchString 'not OAuth2'
            }
        }
    }
}
