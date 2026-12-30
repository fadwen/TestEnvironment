#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A link pointing the wrong way round exists and nothing flags it, so the direction is pinned.
    So is the refusal of a definition the seed did not make: adopting it would let teardown
    delete every link made with it.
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
            'ExistingDefinition', 'LinkedObjectExists'
        )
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

    Context 'Core Functionality' {

        It 'creates the definition and all three links' {
            InModuleScope TestEnvironment {
                $r = New-OktaLinkedObject -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaLinkedObjectResult'
                @($r.Definitions)[0] | Should-HaveType 'OktaLinkedObject'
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

    Context 'Error Handling' {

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

        It 'says a malformed link to a caller without -PassThru, and makes the links after it' {
            InModuleScope TestEnvironment {
                Mock Import-Csv {
                    [PSCustomObject]@{
                        PrimaryName = 'labMentor'; PrimaryTitle = 'Mentor'; PrimaryDescription = 'Mentor'
                        AssociatedName = 'labMentee'; AssociatedTitle = 'Mentee'; AssociatedDescription = 'Mentee'
                        Links = 'jnino-zmueller;jnino>zmueller'
                    }
                }

                $null = New-OktaLinkedObject -Confirm:$false -WarningVariable said -WarningAction SilentlyContinue

                $said | Should-BeCollection -Count 1
                [string]$said[0] | Should-BeLikeString "Malformed link 'jnino-zmueller'*"
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PUT' }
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
    }
}
