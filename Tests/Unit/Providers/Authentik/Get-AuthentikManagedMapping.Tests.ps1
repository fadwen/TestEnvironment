#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The instance's default mappings are found by managed identifier, which is stable across
    instances where the primary key is not. Pinned: the lookup returns pks in the order asked
    for, skips an identifier the instance lacks without failing, and reads each kind once per
    session.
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
            'TestConnection'
        )
    }
}


Describe 'Get-AuthentikManagedMapping' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestConnection = @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; Prefix = 'ZZ-TEST-' }
            Mock Invoke-AuthentikRequest {
                if ($Path -eq '/propertymappings/provider/scope/') {
                    return @(
                        [PSCustomObject]@{ pk = 'pk-openid'; managed = 'goauthentik.io/providers/oauth2/scope-openid'; scope_name = 'openid' }
                        [PSCustomObject]@{ pk = 'pk-email'; managed = 'goauthentik.io/providers/oauth2/scope-email'; scope_name = 'email' }
                        [PSCustomObject]@{ pk = 'pk-custom'; managed = $null; scope_name = 'custom' }
                    )
                }
                @([PSCustomObject]@{ pk = 'pk-upn'; managed = 'goauthentik.io/providers/saml/upn' })
            }
        }
    }

    Context 'Core Functionality' {

        It 'resolves managed identifiers to primary keys in the order asked for' {
            InModuleScope TestEnvironment {
                $pks = Get-AuthentikManagedMapping -Kind Scope -Managed 'goauthentik.io/providers/oauth2/scope-email', 'goauthentik.io/providers/oauth2/scope-openid' -Connection $script:TestConnection
                @($pks) | Should-BeCollection @('pk-email', 'pk-openid')
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Path -eq '/propertymappings/provider/scope/' -and $Query['managed__isnull'] -eq 'false' }
            }
        }

        It 'skips an identifier the instance lacks without failing' {
            InModuleScope TestEnvironment {
                $pks = Get-AuthentikManagedMapping -Kind Scope -Managed 'goauthentik.io/providers/oauth2/scope-openid', 'goauthentik.io/providers/oauth2/scope-profile' -Connection $script:TestConnection
                @($pks) | Should-BeCollection @('pk-openid')
            }
        }

        It 'reads each kind once per session' {
            InModuleScope TestEnvironment {
                $null = Get-AuthentikManagedMapping -Kind Scope -Managed 'goauthentik.io/providers/oauth2/scope-openid' -Connection $script:TestConnection
                $null = Get-AuthentikManagedMapping -Kind Scope -Managed 'goauthentik.io/providers/oauth2/scope-email' -Connection $script:TestConnection
                $null = Get-AuthentikManagedMapping -Kind Saml -Managed 'goauthentik.io/providers/saml/upn' -Connection $script:TestConnection
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Path -eq '/propertymappings/provider/scope/' }
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Path -eq '/propertymappings/provider/saml/' }
            }
        }
    }
}
