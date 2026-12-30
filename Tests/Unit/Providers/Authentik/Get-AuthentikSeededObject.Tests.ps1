#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Ownership is the property teardown rests on. Every object type has a name that carries
    the prefix, and a name alone is not evidence: an administrator can name a group anything.
    These tests give the discovery helper objects that carry the prefix and lack the proof,
    and objects that carry the proof under a different name, and assert that neither is
    claimed. The service account is the one seeded user that must be excluded by default. Each object
    that is refused breaks one rule and no other, so a rule that is taken out has a test that fails.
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
            'OtherSeed', 'Tagged', 'Untagged'
        )
    }
}


Describe 'Get-AuthentikSeededObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            $script:Tagged = [PSCustomObject]@{ labSeedTag = 'ZZ-TEST-seed' }
            $script:Untagged = [PSCustomObject]@{ other = 'x' }
            $script:OtherSeed = [PSCustomObject]@{ labSeedTag = 'CONTOSO-seed' }
        }
    }

    Context 'Core Functionality' {

        It 'claims a user only when it is under the seed path and carries the tag' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ pk = 1; username = 'awhitfield'; path = 'zz-test'; attributes = $script:Tagged }
                        [PSCustomObject]@{ pk = 2; username = 'stranger'; path = 'zz-test'; attributes = $script:Untagged }
                        [PSCustomObject]@{ pk = 3; username = 'zz-test-automation'; path = 'zz-test'; attributes = $script:Tagged }
                        [PSCustomObject]@{
                            pk = 4
                            username = 'other-seed'
                            path = 'zz-test'
                            attributes = $script:OtherSeed
                        }
                        [PSCustomObject]@{ pk = 5; username = 'no-attributes'; path = 'zz-test' }
                    )
                }

                $users = @(Get-AuthentikSeededObject -Type Users)

                $users.username | Should-BeCollection @('awhitfield')
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Path -eq '/core/users/' -and $Query['path'] -eq 'zz-test' }
            }
        }

        It 'includes the service account only when asked' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @([PSCustomObject]@{ pk = 3; username = 'zz-test-automation'; path = 'zz-test'; attributes = $script:Tagged })
                }

                @(Get-AuthentikSeededObject -Type Users).Count | Should-Be 0
                @(Get-AuthentikSeededObject -Type Users -IncludeServiceAccount).username | Should-BeCollection @('zz-test-automation')
            }
        }

        It 'claims a group only with both the prefix and the tag' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ pk = 'g1'; name = 'ZZ-TEST-All Staff'; attributes = $script:Tagged }
                        [PSCustomObject]@{ pk = 'g2'; name = 'ZZ-TEST-Real Admins'; attributes = $script:Untagged }
                        [PSCustomObject]@{ pk = 'g3'; name = 'Not ZZ-TEST-Finance'; attributes = $script:Tagged }
                    )
                }

                @(Get-AuthentikSeededObject -Type Groups).name | Should-BeCollection @('ZZ-TEST-All Staff')
            }
        }

        It 'claims an application only with the slug prefix and the marker in its description' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ slug = 'zz-test-wiki'; name = 'ZZ-TEST-Engineering Wiki'; meta_description = 'The wiki [ZZ-TEST-seed]' }
                        [PSCustomObject]@{ slug = 'zz-test-lookalike'; name = 'ZZ-TEST-Lookalike'; meta_description = 'Not ours' }
                        [PSCustomObject]@{ slug = 'not-zz-test-wiki'; meta_description = 'copied [ZZ-TEST-seed]' }
                    )
                }

                @(Get-AuthentikSeededObject -Type Applications).slug | Should-BeCollection @('zz-test-wiki')
            }
        }

        It 'claims a provider only when it is unattached or attached to a seeded application' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Path -eq '/core/applications/') {
                        return @([PSCustomObject]@{ slug = 'zz-test-wiki'; name = 'x'; meta_description = '[ZZ-TEST-seed]' })
                    }
                    @(
                        [PSCustomObject]@{ pk = 1; name = 'ZZ-TEST-Engineering Wiki Provider'; assigned_application_slug = 'zz-test-wiki' }
                        [PSCustomObject]@{ pk = 2; name = 'ZZ-TEST-Orphan Provider'; assigned_application_slug = $null }
                        [PSCustomObject]@{ pk = 3; name = 'ZZ-TEST-Hijacked Provider'; assigned_application_slug = 'grafana' }
                        [PSCustomObject]@{ pk = 4; name = 'Grafana Provider'; assigned_application_slug = $null }
                    )
                }

                @(Get-AuthentikSeededObject -Type Providers).pk | Should-BeCollection @(1, 2)
            }
        }

        It 'claims an entitlement only on a seeded application, with the prefix and the tag' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Path -eq '/core/applications/') {
                        return @([PSCustomObject]@{ pk = 'app-1'; slug = 'zz-test-wiki'; name = 'x'; meta_description = '[ZZ-TEST-seed]' })
                    }
                    if ($Path -eq '/core/application_entitlements/') {
                        $Query['app'] | Should-Be 'app-1'
                        return @(
                            [PSCustomObject]@{ pbm_uuid = 'e1'; name = 'ZZ-TEST-Editor'; attributes = $script:Tagged }
                            [PSCustomObject]@{ pbm_uuid = 'e2'; name = 'ZZ-TEST-Lookalike'; attributes = $script:Untagged }
                            [PSCustomObject]@{ pbm_uuid = 'e3'; name = 'Reader'; attributes = $script:Tagged }
                        )
                    }
                    @()
                }

                $entitlements = @(Get-AuthentikSeededObject -Type Entitlements)
                $entitlements.pbm_uuid | Should-BeCollection @('e1')
                $entitlements[0].app_slug | Should-Be 'zz-test-wiki'
            }
        }

        It 'claims a token only with the slug prefix and a seeded owner' {
            InModuleScope TestEnvironment {
                $seeded = [PSCustomObject]@{ path = 'zz-test'; attributes = $script:Tagged }
                $stranger = [PSCustomObject]@{ path = 'users'; attributes = $script:Untagged }
                $moved = [PSCustomObject]@{ path = 'users'; attributes = $script:Tagged }
                $untagged = [PSCustomObject]@{ path = 'zz-test'; attributes = $script:Untagged }
                $automation = [PSCustomObject]@{ path = 'zz-test'; username = 'zz-test-automation'; attributes = $script:Tagged }
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ identifier = 'zz-test-ada-cli'; user_obj = $seeded }
                        [PSCustomObject]@{ identifier = 'zz-test-lookalike'; user_obj = $stranger }
                        [PSCustomObject]@{ identifier = 'zz-test-owner-moved'; user_obj = $moved }
                        [PSCustomObject]@{ identifier = 'zz-test-owner-untagged'; user_obj = $untagged }
                        [PSCustomObject]@{ identifier = 'zz-test-no-owner'; user_obj = $null }
                        [PSCustomObject]@{ identifier = 'real-token'; user_obj = $seeded }
                        [PSCustomObject]@{ identifier = 'zz-test-automation-api'; user_obj = $automation }
                    )
                }

                # The service account's own token is the credential doing the work. Claiming it
                # would have teardown delete it in the tokens step and strand every step after.
                @(Get-AuthentikSeededObject -Type Tokens).identifier | Should-BeCollection @('zz-test-ada-cli')
                @(Get-AuthentikSeededObject -Type Tokens -IncludeServiceAccount).identifier | Should-BeCollection @('zz-test-ada-cli', 'zz-test-automation-api')
            }
        }

        It 'claims an invitation only with the slug prefix and the tag in its fixed data' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ pk = 'i1'; name = 'zz-test-new-hire'; fixed_data = $script:Tagged }
                        [PSCustomObject]@{ pk = 'i2'; name = 'zz-test-lookalike'; fixed_data = $script:Untagged }
                        [PSCustomObject]@{ pk = 'i3'; name = 'onboarding'; fixed_data = $script:Tagged }
                    )
                }

                @(Get-AuthentikSeededObject -Type Invitations).pk | Should-BeCollection @('i1')
            }
        }

        It 'claims a scope mapping by prefix only when it is unmanaged' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ pk = 'm1'; name = 'ZZ-TEST-Lab Profile'; managed = $null }
                        [PSCustomObject]@{ pk = 'm2'; name = 'ZZ-TEST-Managed Lookalike'; managed = 'goauthentik.io/providers/oauth2/scope-openid' }
                        [PSCustomObject]@{ pk = 'm3'; name = 'authentik default OAuth Mapping: OpenID'; managed = $null }
                    )
                }

                @(Get-AuthentikSeededObject -Type ScopeMappings).pk | Should-BeCollection @('m1')
            }
        }

        It 'claims a flow by the slug prefix and a stage by the name prefix' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Path -eq '/flows/instances/') {
                        return @(
                            [PSCustomObject]@{ pk = 'f1'; slug = 'zz-test-partner-authentication'; name = 'ZZ-TEST-Sign in' }
                            [PSCustomObject]@{ pk = 'f2'; slug = 'default-authentication-flow'; name = 'ZZ-TEST-Lookalike' }
                        )
                    }
                    @(
                        [PSCustomObject]@{ pk = 's1'; name = 'ZZ-TEST-Identify' }
                        [PSCustomObject]@{ pk = 's2'; name = 'default-authentication-identification' }
                    )
                }

                @(Get-AuthentikSeededObject -Type Flows).pk | Should-BeCollection @('f1')
                @(Get-AuthentikSeededObject -Type Stages).pk | Should-BeCollection @('s1')
            }
        }

        It 'claims an outpost or a certificate by prefix only when it is unmanaged' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @(
                        [PSCustomObject]@{ pk = 'o1'; name = 'ZZ-TEST-Edge Proxy'; managed = $null }
                        [PSCustomObject]@{ pk = 'o2'; name = 'ZZ-TEST-Embedded Lookalike'; managed = 'goauthentik.io/outposts/embedded' }
                        [PSCustomObject]@{ pk = 'o3'; name = 'authentik Embedded Outpost'; managed = $null }
                    )
                }

                @(Get-AuthentikSeededObject -Type Outposts).pk | Should-BeCollection @('o1')
                @(Get-AuthentikSeededObject -Type Certificates).pk | Should-BeCollection @('o1')
            }
        }

        It 'claims roles, policies, rules and transports by prefix, which is all they can carry' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    @([PSCustomObject]@{ pk = 'a'; name = 'ZZ-TEST-Deny Contractors' }, [PSCustomObject]@{ pk = 'b'; name = 'Deny Everyone' })
                }

                @(Get-AuthentikSeededObject -Type Roles).name | Should-BeCollection @('ZZ-TEST-Deny Contractors')
                @(Get-AuthentikSeededObject -Type Policies).name | Should-BeCollection @('ZZ-TEST-Deny Contractors')
                @(Get-AuthentikSeededObject -Type NotificationRules).name | Should-BeCollection @('ZZ-TEST-Deny Contractors')
                @(Get-AuthentikSeededObject -Type NotificationTransports).name | Should-BeCollection @('ZZ-TEST-Deny Contractors')
            }
        }
    }
}
