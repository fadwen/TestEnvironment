#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Apps are what turn "who exists" into "who has access to what", so the assignments are the
    part worth pinning rather than the apps themselves.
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
    # A variable these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -Name 'GroupKeys' -ErrorAction SilentlyContinue
    }
}

Describe 'New-OktaApp' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-1.okta.com'
                    AuthorizationHeader = 'SSWS test'
                    AuthType = 'ApiToken'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    SeedMarker = '[OKTALAB-seed]'
                    SeedTag = 'OKTALAB-seed'
                }
            }

            # Every seeded group, named the way New-OktaGroup would have named it.
            Mock Get-OktaSeededGroup {
                $groupRows = Import-Csv -Path (Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv') -Encoding UTF8
                @($groupRows | ForEach-Object {
                        [PSCustomObject]@{
                            id = "00g$($_.Name)"
                            type = 'OKTA_GROUP'
                            profile = [PSCustomObject]@{
                                name = "OKTALAB-$($_.DisplayName)"
                                description = "x [seed:OKTALAB]"
                            }
                        }
                    })
            }

            Mock Get-OktaSeededUser {
                $userRows = Import-Csv -Path (Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaUsers.csv') -Encoding UTF8
                @($userRows | ForEach-Object {
                        [PSCustomObject]@{
                            id = "00u$($_.LoginPrefix)"
                            profile = [PSCustomObject]@{
                                login = "$($_.LoginPrefix)@oktalab.example.com"
                                labSeedTag = 'OKTALAB-seed'
                            }
                        }
                    })
            }

            # An app as Okta lists it. The seed's has an address under the seed's domain.
            function script:New-TestOktaApp {
                param($Label, $Url = 'https://app.oktalab.example.com')
                [PSCustomObject]@{
                    id = '0oaEXISTING'
                    label = $Label
                    settings = [PSCustomObject]@{ app = [PSCustomObject]@{ url = $Url } }
                }
            }

            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') { return @() }
                if ($Method -eq 'POST' -and $Path -eq '/api/v1/apps') {
                    return [PSCustomObject]@{ id = "0oa$($Body.label)"; label = $Body.label }
                }
                return $null
            }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment {
            Remove-Item -LiteralPath 'function:script:New-TestOktaApp'
        }
    }

    Context 'Core Functionality' {

        It 'creates every seeded app' {
            InModuleScope TestEnvironment {
                $r = New-OktaApp -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaAppResult'
                @($r.Apps)[0] | Should-HaveType 'OktaApp'
                $r.CreatedApps | Should-Be 8
            }
        }

        It 'stamps each app with the seed tag, for the app types that keep it' {
            # Apps have no description field, so unlike groups the marker goes in the app profile.
            # Okta only honours that for OIDC apps and silently drops it everywhere else, which is
            # why Get-OktaSeededApp also falls back to the app URL. Sending it is still correct.
            InModuleScope TestEnvironment {
                $null = New-OktaApp -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 8 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/apps' -and
                    $Body.profile.labSeedTag -eq 'OKTALAB-seed'
                }
            }
        }

        It 'uses all three creatable sign-on modes' {
            # Custom SAML apps are absent on purpose: Okta returns 404 for every SAML template name
            # through the API, verified against a live tenant. If that ever changes, this test is
            # where the count should be revisited.
            InModuleScope TestEnvironment {
                $r = New-OktaApp -PassThru -Confirm:$false
                @($r.Apps.SignOnMode | Sort-Object -Unique) |
                    Should-BeCollection @('BOOKMARK', 'BROWSER_PLUGIN', 'OPENID_CONNECT')
            }
        }

        It 'assigns a direct user who is not in any of the app`s groups' {
            # The most valuable row in the CSV. Marcus is in Sales, the Wiki is assigned to
            # Engineering, and he is assigned directly - so a group-only access report misses him.
            InModuleScope TestEnvironment {
                $null = New-OktaApp -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/users' -and
                    $Body.id -eq '00umbell' -and $Body.scope -eq 'USER'
                }
            }
        }

        It 'leaves the orphan app with no assignments at all' {
            InModuleScope TestEnvironment {
                $r = New-OktaApp -AppName Legacy -PassThru -Confirm:$false

                @($r.Apps[0].Groups).Count | Should-Be 0
                @($r.Apps[0].DirectUsers).Count | Should-Be 0
                $r.GroupsAssigned | Should-Be 0
            }
        }

        It 'assigns groups with PUT, which is idempotent on a re-run' {
            InModuleScope TestEnvironment {
                $null = New-OktaApp -AppName Intranet -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'PUT' -and $Path -like '/api/v1/apps/*/groups/*'
                }
            }
        }

        It 'assigns nothing when -SkipAssignment is passed' {
            InModuleScope TestEnvironment {
                $r = New-OktaApp -SkipAssignment -PassThru -Confirm:$false

                $r.CreatedApps | Should-Be 8
                $r.GroupsAssigned | Should-Be 0
                $r.UsersAssigned | Should-Be 0
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaApp -WhatIf

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/apps'
                }
            }
        }

        It 'reuses an existing app rather than creating a duplicate' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                        return New-TestOktaApp -Label 'OKTALAB-Intranet Portal'
                    }
                    if ($Method -eq 'GET' -and $Path -like '*/users') { return @() }
                    return $null
                }

                $r = New-OktaApp -AppName Intranet -PassThru -Confirm:$false

                $r.CreatedApps | Should-Be 0
                $r.ExistingApps | Should-Be 1
            }
        }

        It 'names a direct user who was already assigned, and does not count or send them again' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                        return New-TestOktaApp -Label 'OKTALAB-Engineering Wiki'
                    }
                    if ($Method -eq 'GET' -and $Path -like '*/users') {
                        return @([PSCustomObject]@{ id = '00umbell'; scope = 'USER' })
                    }
                }

                $r = New-OktaApp -AppName Wiki -PassThru -Confirm:$false

                $r.Apps[0].DirectUsers | Should-BeCollection @('mbell@oktalab.example.com')
                $r.UsersAssigned | Should-Be 0
                Should-Invoke Invoke-OktaRequest -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
            }
        }

        It 'assigns a direct user who has the app only through a group' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -eq '/api/v1/apps') {
                        return New-TestOktaApp -Label 'OKTALAB-Engineering Wiki'
                    }
                    if ($Method -eq 'GET' -and $Path -like '*/users') {
                        return @([PSCustomObject]@{ id = '00umbell'; scope = 'GROUP' })
                    }
                }

                $r = New-OktaApp -AppName Wiki -PassThru -Confirm:$false

                $r.Apps[0].DirectUsers | Should-BeCollection @('mbell@oktalab.example.com')
                $r.UsersAssigned | Should-Be 1
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/apps/0oaEXISTING/users' -and
                    $Body.id -eq '00umbell' -and $Body.scope -eq 'USER'
                }
            }
        }

        It 'sends a redirect URI for the OIDC app' {
            InModuleScope TestEnvironment {
                $null = New-OktaApp -AppName Analytics -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $isAppCreate = $Method -eq 'POST' -and $Path -eq '/api/v1/apps'
                    $redirect = 'https://analytics.oktalab.example.com/authorization-code/callback'
                    $isAppCreate -and $Body.settings.oauthClient.redirect_uris -contains $redirect
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'says that a group of an app is there and not proved, and assigns the others' {
            InModuleScope TestEnvironment {
                $row = Import-Csv -LiteralPath (Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaApps.csv') -Encoding UTF8 |
                    Where-Object { @($_.Groups -split ';').Count -eq 2 } | Select-Object -First 1
                $script:GroupKeys = @($row.Groups -split ';')
                Mock Get-OktaSeededGroup {
                    $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv'
                    foreach ($group in Import-Csv -LiteralPath $dataFile -Encoding UTF8) {
                        if ($group.Name -eq $script:GroupKeys[0]) {
                            $UnprovenName.Add("OKTALAB-$($group.DisplayName)")
                            continue
                        }
                        [PSCustomObject]@{
                            id = "00g$($group.Name)"
                            profile = [PSCustomObject]@{ name = "OKTALAB-$($group.DisplayName)" }
                        }
                    }
                }

                $r = New-OktaApp -AppName $row.Name -PassThru -Confirm:$false -WarningAction SilentlyContinue

                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString ("App '*' lists group '$($script:GroupKeys[0])', which is there as " +
                    "'OKTALAB-*' but is not proved to be the seed's. * Then run New-OktaGroup and New-OktaApp. Skipped.")
                $r.Apps[0].Groups | Should-BeCollection @($script:GroupKeys[1])
            }
        }

        It 'leaves an app of somebody else as it is and says so' {
            # It has the label, and nobody of the seed is to get it.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest -ParameterFilter { $Method -eq 'GET' } -MockWith {
                    New-TestOktaApp -Label 'OKTALAB-Intranet Portal' -Url 'https://real.contoso.com'
                }

                $output = @(New-OktaApp -AppName Intranet -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                $output[0].Apps | Should-BeCollection -Count 0
                $output[0].ExistingApps | Should-Be 0
                $output[1].FullyQualifiedErrorId | Should-Be 'OktaAppNotCreated,New-OktaApp'
                "$($output[1])" | Should-BeLikeString "*'OKTALAB-Intranet Portal'*was not created by the seed*"
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }
}
