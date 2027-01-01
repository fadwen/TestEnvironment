#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What teardown may delete among the apps. Okta discards the profile on some app types, so an
    app is proved by its tag or by the domain of its URL, and a shared prefix proves nothing.

    The service app is separate because it is a trap: -Keep ServiceApp means "keep the credential
    I authenticate with", and if that also kept the lab apps the user asked to be rid of, teardown
    would silently under-deliver.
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

Describe 'Get-OktaSeededApp' -Tag 'Unit', 'Private', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                @(
                    # An OIDC app, where Okta actually persists the profile marker.
                    [PSCustomObject]@{ id = 'a1'; label = 'OKTALAB-Analytics Console'
                        profile = [PSCustomObject]@{ labSeedTag = 'OKTALAB-seed' }
                        settings = [PSCustomObject]@{ oauthClient = [PSCustomObject]@{
                                redirect_uris = @('https://analytics.oktalab.example.com/cb')
                            }
                        }
                    }
                    # The service app: space delimiter, no markers at all.
                    [PSCustomObject]@{ id = 'a2'; label = 'OKTALAB Test Environment Automation'
                        profile = $null; settings = $null
                    }
                    # A real app that happens to share the prefix. No marker of any kind.
                    [PSCustomObject]@{ id = 'a3'; label = 'OKTALAB-Real Production App'
                        profile = $null
                        settings = [PSCustomObject]@{ app = [PSCustomObject]@{
                                url = 'https://real.contoso.com/'
                            }
                        }
                    }
                    # Somebody else's app entirely.
                    [PSCustomObject]@{ id = 'a4'; label = 'Google Workspace'
                        profile = $null; settings = $null
                    }
                    # A bookmark app of ours. Okta DISCARDS the profile on these, so the URL is
                    # the only marker it carries - this is the case that broke teardown.
                    [PSCustomObject]@{ id = 'a5'; label = 'OKTALAB-Intranet Portal'
                        profile = $null
                        settings = [PSCustomObject]@{ app = [PSCustomObject]@{
                                url = 'https://intranet.oktalab.example.com/'
                            }
                        }
                    }
                    # The substring trap, the same one the user lookup guards against: the domain
                    # ends the host, and not at a dot.
                    [PSCustomObject]@{ id = 'a6'; label = 'OKTALAB-Impostor'
                        profile = $null
                        settings = [PSCustomObject]@{ app = [PSCustomObject]@{
                                url = 'https://notoktalab.example.com/'
                            }
                        }
                    }
                )
            }
        }
    }

    Context 'Core Functionality' {

        It 'returns an OIDC lab app by its profile marker' {
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com').id) |
                    Should-ContainCollection 'a1'
            }
        }

        It 'returns a bookmark lab app by its URL, since Okta discards the profile on those' {
            # The regression. Okta ACCEPTS a profile on a bookmark or SWA app and then silently
            # drops it - the POST succeeds, the response omits it, and a follow-up PUT does not
            # help either. Keying teardown on the profile alone found one app out of eight and
            # quietly abandoned the other seven.
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com').id) |
                    Should-ContainCollection 'a5'
            }
        }

        It 'matches the app URL domain as a suffix rather than as a substring' {
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com').id) |
                    Should-NotContainCollection 'a6'
            }
        }

        It 'leaves a prefixed app alone when it has no seed marker' {
            # The trap: the tenant this was built against already held apps named after real
            # things. A label-prefix match alone would eventually delete one.
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com').id) |
                    Should-NotContainCollection 'a3'
            }
        }

        It 'excludes the service app by default' {
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com').id) |
                    Should-NotContainCollection 'a2'
            }
        }

        It 'includes the service app on request' {
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com' -IncludeServiceApp).id) |
                    Should-ContainCollection 'a2'
            }
        }

        It 'warns about the lab apps that only have the name when asked, and not about the service app' {
            InModuleScope TestEnvironment {
                $appArgs = @{ Prefix = 'OKTALAB'; EmailDomain = 'oktalab.example.com' }

                $asked = @(Get-OktaSeededApp @appArgs -WarnUnproven 3>&1)
                $notAsked = @(Get-OktaSeededApp @appArgs 3>&1)

                $notAsked.id | Should-BeCollection @('a1', 'a5')
                $warnings = @($asked | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $asked | Should-BeCollection -Count 4
                $warnings | Should-BeCollection -Count 2
                $warnings[0].Message | Should-BeLikeString "The app 'OKTALAB-Real Production App' *left alone*"
                $warnings[1].Message | Should-BeLikeString "The app 'OKTALAB-Impostor' *left alone*"
            }
        }

        It 'never returns an unrelated app' {
            InModuleScope TestEnvironment {
                @((Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com' -IncludeServiceApp).id) |
                    Should-NotContainCollection 'a4'
            }
        }

        # Each app that is refused here breaks one rule and no other, and each one that is claimed
        # has one proof, so a rule that is taken out has a test that fails.
        It '<Answer> an app that <Case>' -ForEach @(
            @{
                Answer = 'claims'; Case = 'has the tag and no URL'
                Label = 'OKTALAB-Wiki'; Tag = 'OKTALAB-seed'; Url = $null
            }
            @{
                Answer = 'claims'; Case = 'has the seed domain itself in its URL'
                Label = 'OKTALAB-Wiki'; Tag = $null; Url = 'https://oktalab.example.com/'
            }
            @{
                Answer = 'refuses'; Case = 'has the tag and the prefix further on in its label'
                Label = 'Not OKTALAB-Wiki'; Tag = 'OKTALAB-seed'; Url = $null
            }
            @{
                Answer = 'refuses'; Case = 'has the tag and the prefix without its separator'
                Label = 'OKTALABORATORY'; Tag = 'OKTALAB-seed'; Url = $null
            }
            @{
                Answer = 'refuses'; Case = 'has the tag of another seed'
                Label = 'OKTALAB-Wiki'; Tag = 'CONTOSO-seed'; Url = $null
            }
            @{
                Answer = 'refuses'; Case = 'has the seed domain further on in its URL'
                Label = 'OKTALAB-Wiki'; Tag = $null; Url = 'https://x.oktalab.example.com.evil.test/'
            }
        ) {
            $case = @{ Answer = $Answer; Label = $Label; Tag = $Tag; Url = $Url }
            InModuleScope TestEnvironment -Parameters $case {
                param($Answer, $Label, $Tag, $Url)
                $settings = [PSCustomObject]@{ app = [PSCustomObject]@{ url = $Url } }
                $app = [PSCustomObject]@{ id = 'x1'; label = $Label; profile = $null; settings = $settings }
                if ($Tag) {
                    $app.profile = [PSCustomObject]@{ labSeedTag = $Tag }
                }
                Mock Invoke-OktaRequest { $app }

                $found = @(Get-OktaSeededApp -Prefix 'OKTALAB' -EmailDomain 'oktalab.example.com')

                $found.Count | Should-Be $(if ($Answer -eq 'claims') { 1 } else { 0 })
            }
        }

        It 'takes for the service app only a label that starts with the prefix and a space' {
            InModuleScope TestEnvironment {
                $ours = 'OKTALAB Test Environment Automation'
                Mock Invoke-OktaRequest {
                    $ours, 'Not OKTALAB Automation', 'OKTALABORATORY' | ForEach-Object {
                        [PSCustomObject]@{ id = $_; label = $_; profile = $null; settings = $null }
                    }
                }

                $appArgs = @{ Prefix = 'OKTALAB'; EmailDomain = 'oktalab.example.com'; IncludeServiceApp = $true }
                $found = @(Get-OktaSeededApp @appArgs)

                $found.id | Should-BeCollection @($ours)
            }
        }
    }
}
