#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The three remaining seed functions whose bodies are a CSV row turned into a POST: network
    zones, trusted origins and event hooks, plus linked objects.

    Each has exactly one piece of real logic, and each of those is a place a silent mistake
    would go unnoticed - a wrong gateway type, a scope list that did not split, a link pointing
    the wrong way round. Those are what is tested here rather than the loop around them.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'New-OktaNetworkZone' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'nzo1'; name = $Body.name }
            }
        }
    }

    It 'creates both zones with their declared usage' {
        # POLICY and BLOCKLIST zones behave differently in evaluation, so the usage has to
        # survive from the CSV rather than defaulting.
        InModuleScope TestEnvironment {
            $r = New-OktaNetworkZone -PassThru -Confirm:$false

            $r.CreatedZones | Should-Be 2
            @($r.Zones.Usage | Sort-Object -Unique) | Should-BeCollection @('BLOCKLIST', 'POLICY')
        }
    }

    It 'infers CIDR from the value shape rather than being told' {
        # Okta rejects a CIDR sent as a RANGE and vice versa.
        InModuleScope TestEnvironment {
            $null = New-OktaNetworkZone -ZoneName Corporate-Egress -PassThru -Confirm:$false

            Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and
                @($Body.gateways | Where-Object { $_.type -ne 'CIDR' }).Count -eq 0 -and
                @($Body.gateways).Count -eq 2
            }
        }
    }

    It 'creates nothing under -WhatIf' {
        InModuleScope TestEnvironment {
            $null = New-OktaNetworkZone -WhatIf
            Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
        }
    }
}

Describe 'New-OktaTrustedOrigin' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'tos1'; name = $Body.name }
            }
        }
    }

    It 'splits the scope list into separate scope objects' {
        # One origin has both scopes and one has only CORS, so a split that silently produced
        # one scope for both would still look plausible.
        InModuleScope TestEnvironment {
            $null = New-OktaTrustedOrigin -PassThru -Confirm:$false

            Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and @($Body.scopes).Count -eq 2 -and
                @($Body.scopes | ForEach-Object { $_.type }) -contains 'REDIRECT'
            }
            Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and @($Body.scopes).Count -eq 1
            }
        }
    }

    It 'keeps origins under a reserved domain' -Tag 'Safety' {
        # A trusted origin naming a domain somebody else controls is a real security finding.
        InModuleScope TestEnvironment {
            $r = New-OktaTrustedOrigin -PassThru -Confirm:$false
            $bad = @($r.Origins | Where-Object { ([uri]$_.Origin).Host -notlike '*example.com' })
            @($bad).Count | Should-Be 0
        }
    }
}

Describe 'New-OktaEventHook' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'who1'; name = $Body.name; status = 'ACTIVE' }
            }
        }
    }

    It 'splits the event list and sends it as EVENT_TYPE items' {
        InModuleScope TestEnvironment {
            $null = New-OktaEventHook -HookName Lifecycle-Watcher -PassThru -Confirm:$false

            Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Body.events.type -eq 'EVENT_TYPE' -and
                @($Body.events.items).Count -eq 3
            }
        }
    }

    It 'points the hooks at a resolvable host, which Okta requires' {
        # Okta validates the hook URL and rejects a hostname that does not resolve, so the lab
        # domain cannot be used here even though everything else uses it.
        InModuleScope TestEnvironment {
            $r = New-OktaEventHook -PassThru -Confirm:$false
            $bad = @($r.Hooks | Where-Object { ([uri]$_.Uri).Host -ne 'example.com' })
            @($bad).Count | Should-Be 0
        }
    }
}

Describe 'New-OktaLinkedObject' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'; SeedMarker = '[OKTALAB-seed]'
                }
            }
            Mock Get-OktaSeededUser {
                @('awhitfield', 'jnino', 'zmueller', 'talvarez', 'praghunathan' | ForEach-Object {
                        [PSCustomObject]@{
                            id = "00u$_"
                            profile = [PSCustomObject]@{ login = "$_@oktalab.example.com" }
                        }
                    })
            }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return $null
            }
        }
    }

    It 'creates the definition and all three links' {
        InModuleScope TestEnvironment {
            $r = New-OktaLinkedObject -PassThru -Confirm:$false
            $r.LinksCreated | Should-Be 3
        }
    }

    It 'sets the link on the associated user, naming the primary relationship' {
        # This reads backwards until you have seen it: the PUT goes to the mentee and names
        # the mentor. Getting it the wrong way round creates a link that exists and points the
        # wrong way, which nothing would flag.
        InModuleScope TestEnvironment {
            $null = New-OktaLinkedObject -PassThru -Confirm:$false

            Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'PUT' -and
                $Path -eq '/api/v1/users/00uzmueller/linkedObjects/oktalabLabMentor/00ujnino'
            }
        }
    }

    It 'skips a link naming a user that does not exist, without failing the definition' {
        InModuleScope TestEnvironment {
            Mock Get-OktaSeededUser {
                @([PSCustomObject]@{
                        id = '00ujnino'
                        profile = [PSCustomObject]@{ login = 'jnino@oktalab.example.com' }
                    })
            }

            $r = New-OktaLinkedObject -PassThru -Confirm:$false -WarningAction SilentlyContinue

            $r.LinksCreated | Should-Be 0
            @($r.Definitions).Count | Should-Be 1
            @($r.Errors).Count | Should-Be 3
        }
    }

    It 'creates both names under the prefix with the marker on both descriptions' {
        # The prefix keeps the seed off a name the org may hold, and the marker is what
        # teardown proves the definition by before it deletes it.
        InModuleScope TestEnvironment {
            $null = New-OktaLinkedObject -PassThru -Confirm:$false

            Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and
                $Body.primary.name -ceq 'oktalabLabMentor' -and
                $Body.associated.name -ceq 'oktalabLabMentee' -and
                $Body.primary.description.EndsWith(' [OKTALAB-seed]') -and
                $Body.associated.description.EndsWith(' [OKTALAB-seed]')
            }
        }
    }

    It 'reuses a definition it proves to be the seed''s' {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') {
                    return @([PSCustomObject]@{
                            primary = @{ name = 'oktalabLabMentor'; description = 'Mentor [OKTALAB-seed]' }
                            associated = @{ name = 'oktalabLabMentee'; description = 'Mentee [OKTALAB-seed]' }
                        })
                }
                return $null
            }

            $r = New-OktaLinkedObject -PassThru -Confirm:$false

            Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
            $r.LinksCreated | Should-Be 3
        }
    }

    It 'refuses a definition of its name that <Case>, and links nobody with it' -ForEach @(
        @{ Case = 'has no marker'; Primary = 'oktalabLabMentor'; Associated = 'oktalabLabMentee'; Marker = '' }
        @{ Case = 'pairs the name with another'; Primary = 'oktalabLabMentor'; Associated = 'oktalabOther'
            Marker = ' [OKTALAB-seed]'
        }
        @{ Case = 'holds it as the associated half'; Primary = 'oktalabOther'; Associated = 'oktalabLabMentor'
            Marker = ' [OKTALAB-seed]'
        }
    ) {
        # Adopting it would make it teardown's to delete, and with it every link on every user.
        InModuleScope TestEnvironment -Parameters @{ Primary = $Primary; Associated = $Associated; Marker = $Marker } {
            param($Primary, $Associated, $Marker)
            $script:ExistingDefinition = [PSCustomObject]@{
                primary = @{ name = $Primary; description = "Mentor$Marker" }
                associated = @{ name = $Associated; description = "Mentee$Marker" }
            }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @($script:ExistingDefinition) }
                return $null
            }

            $r = New-OktaLinkedObject -PassThru -Confirm:$false -WarningAction SilentlyContinue

            Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' -or $Method -eq 'PUT' }
            $r.LinksCreated | Should-Be 0
            $r.Errors | Should-BeCollection -Count 1
            $r.Errors[0] | Should-BeLikeString '*was not created by the seed*'
        }
    }

    It 'creates no definition and no link under -WhatIf, <Case>' -ForEach @(
        @{ Case = 'when the definition is new'; Existing = $false }
        @{ Case = 'when it reuses the seed''s definition'; Existing = $true }
    ) {
        # Each link is its own change, so a reused definition must not let -WhatIf link anyone.
        InModuleScope TestEnvironment -Parameters @{ Existing = $Existing } {
            param($Existing)
            $script:LinkedObjectExists = $Existing
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET' -and $script:LinkedObjectExists) {
                    return @([PSCustomObject]@{
                            primary = @{ name = 'oktalabLabMentor'; description = 'Mentor [OKTALAB-seed]' }
                            associated = @{ name = 'oktalabLabMentee'; description = 'Mentee [OKTALAB-seed]' }
                        })
                }
                if ($Method -eq 'GET') { return @() }
                return $null
            }

            $r = New-OktaLinkedObject -PassThru -WhatIf

            Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' -or $Method -eq 'PUT' }
            $r.LinksCreated | Should-Be 0
            $r.Errors | Should-BeCollection -Count 0
        }
    }

    It 'creates the definition but no links with -SkipLinks' {
        InModuleScope TestEnvironment {
            $r = New-OktaLinkedObject -SkipLinks -PassThru -Confirm:$false

            $r.LinksCreated | Should-Be 0
            Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'PUT' }
        }
    }
}
