#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The membership shapes in OktaGroups.csv are deliberate, so the tests assert the shapes
    rather than just the call count: overlapping departments, a single-member group, an empty
    group, and two non-ASCII display names.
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


Describe 'New-OktaGroup' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-1.okta.com'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    SeedMarker = '[OktaEnvironment]'
                }
            }

            # All eight seeded users resolve. Tests that need a member to go missing shrink
            # this inside the test rather than here.
            Mock Get-OktaSeededUser {
                @('awhitfield', 'jnino', 'zmueller', 'mbell', 'praghunathan', 'talvarez',
                    'hkobayashi', 'ofitzgerald' | ForEach-Object {
                        [PSCustomObject]@{
                            id = "00u$_"
                            profile = [PSCustomObject]@{ login = "$_@oktalab.example.com" }
                        }
                    })
            }

            # GET returns nothing, so every group takes the create path unless a test says
            # otherwise. The id echoes the name so assertions can tell the groups apart.
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                if ($Method -eq 'PUT' -and $Path -match '/users/') { return $null }
                return [PSCustomObject]@{
                    id = "grp-$($Body.profile.name)"
                    profile = [PSCustomObject]@{ name = $Body.profile.name }
                }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'throws on a group name the CSV does not define' {
            # Silently creating nothing would read as success, and the caller would be left
            # wondering why their group never appeared.
            InModuleScope TestEnvironment {
                { New-OktaGroup -GroupName Dept-Nonexistent -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*Dept-Nonexistent*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every group in the CSV and prefixes the display name' {
            InModuleScope TestEnvironment {
                $r = New-OktaGroup -SkipMemberAssignment -PassThru -Confirm:$false
                $r | Should-HaveType 'OktaGroupResult'
                @($r.Groups)[0] | Should-HaveType 'OktaGroup'

                $r.TotalGroups | Should-Be 17
                $r.CreatedGroups | Should-Be 17
                $r.UpdatedGroups | Should-Be 0
                @($r.Groups | Where-Object { $_.Name -notlike 'OKTALAB-*' }) |
                    Should-BeCollection -Count 0
            }
        }

        It 'stamps the seed marker onto every description' {
            # Remove-OktaEnvironment finds what it owns by this marker. A group created
            # without it survives a teardown that reports having removed everything.
            InModuleScope TestEnvironment {
                $null = New-OktaGroup -SkipMemberAssignment -PassThru -Confirm:$false

                # EndsWith, not -like: the marker is bracketed, and in a wildcard pattern
                # "[OktaEnvironment]" is a character class matching one character from
                # that set, so -like would quietly test something else entirely.
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and
                    -not $Body.profile.description.EndsWith('[OktaEnvironment]')
                }
            }
        }

        It 'carries the accented display names through unmangled' {
            # The CSV is read with -Encoding UTF8 for these two rows. If that regresses the
            # names arrive as mojibake, which is exactly the defect the rows exist to catch,
            # so asserting on them here is the point rather than incidental.
            InModuleScope TestEnvironment {
                $groupArgs = @{
                    GroupName = 'Site-Zurich', 'Ingenierie-Reseau'
                    SkipMemberAssignment = $true
                    PassThru = $true
                    Confirm = $false
                }
                $r = New-OktaGroup @groupArgs

                @($r.Groups.Name) | Should-BeCollection @(
                    'OKTALAB-Zürich Site Access', 'OKTALAB-Ingénierie Réseau')
            }
        }

        It 'sends the accented display name to Okta rather than the ASCII key' {
            InModuleScope TestEnvironment {
                $null = New-OktaGroup -GroupName Site-Zurich -PassThru -Confirm:$false

                $expected = 'OKTALAB-Z' + [string][char]0xFC + 'rich Site Access'
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Body.profile.name -eq $expected
                }
            }
        }

        It 'updates an existing group rather than creating a second one' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return @([PSCustomObject]@{
                                id = 'grp-existing'
                                type = 'OKTA_GROUP'
                                profile = [PSCustomObject]@{
                                    name = 'OKTALAB-Finance'; description = 'As it was [OktaEnvironment]'
                                }
                            })
                    }
                    return [PSCustomObject]@{ id = 'grp-existing' }
                }

                $r = New-OktaGroup -GroupName Dept-Finance -SkipMemberAssignment -PassThru -Confirm:$false

                $r.UpdatedGroups | Should-Be 1
                $r.CreatedGroups | Should-Be 0
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }

        Context 'Membership' {

            It 'assigns every membership named in the CSV' {
                InModuleScope TestEnvironment {
                    $r = New-OktaGroup -PassThru -Confirm:$false

                    $r.MembersAdded | Should-Be 36
                    @($r.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'puts the overlapping user in both departments' {
                # talvarez is in Engineering and IT on purpose. A script that assumes one
                # department per user is wrong about him, and that is what he is there to expose.
                InModuleScope TestEnvironment {
                    $r = New-OktaGroup -GroupName Dept-Engineering, Dept-IT -PassThru -Confirm:$false

                    $inBoth = @($r.Groups | Where-Object {
                            $_.Members -contains 'talvarez@oktalab.example.com' })
                    @($inBoth) | Should-BeCollection -Count 2
                }
            }

            It 'creates the deliberately empty group with no members and no errors' {
                # Empty and failed-to-resolve look identical in most reporting. They must not
                # look identical here.
                InModuleScope TestEnvironment {
                    $r = New-OktaGroup -GroupName Offboarding-Hold -PassThru -Confirm:$false

                    $r.CreatedGroups | Should-Be 1
                    $r.MembersAdded | Should-Be 0
                    @($r.Errors) | Should-BeCollection -Count 0
                    @($r.Groups[0].Members) | Should-BeCollection -Count 0
                }
            }

            It 'adds no members to the rule-driven groups' {
                # A rule group with manual members cannot tell you whether the rule works.
                InModuleScope TestEnvironment {
                    $r = New-OktaGroup -PassThru -Confirm:$false
                    $auto = @($r.Groups | Where-Object { $_.Assignment -eq 'Rule' })

                    @($auto).Count | Should-Be 3
                    @($auto | Where-Object { @($_.Members).Count -gt 0 }).Count | Should-Be 0
                }
            }

            It 'creates the groups but no memberships with -SkipMemberAssignment' {
                InModuleScope TestEnvironment {
                    $r = New-OktaGroup -SkipMemberAssignment -PassThru -Confirm:$false

                    $r.CreatedGroups | Should-Be 17
                    $r.MembersAdded | Should-Be 0
                    Should-NotInvoke Get-OktaSeededUser
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'PUT' -and $Path -match '/users/'
                    }
                }
            }
        }

        It 'restricts the run to the named groups' {
            InModuleScope TestEnvironment {
                $r = New-OktaGroup -GroupName Dept-Sales -SkipMemberAssignment -PassThru -Confirm:$false

                $r.TotalGroups | Should-Be 1
                $r.Groups[0].Name | Should-Be 'OKTALAB-Sales'
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaGroup -WhatIf

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' }
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -eq 'PUT' }
            }
        }
    }

    Context 'Error Handling' {

        Context 'Membership' {

            It 'skips a member who does not exist but still creates the group' {
                InModuleScope TestEnvironment {
                    Mock Get-OktaSeededUser {
                        @([PSCustomObject]@{
                                id = '00ujnino'
                                profile = [PSCustomObject]@{ login = 'jnino@oktalab.example.com' }
                            })
                    }

                    $groupArgs = @{
                        GroupName = 'Dept-Engineering'
                        PassThru = $true
                        Confirm = $false
                        WarningAction = 'SilentlyContinue'
                    }
                    $r = New-OktaGroup @groupArgs

                    $r.CreatedGroups | Should-Be 1
                    $r.MembersAdded | Should-Be 1
                    @($r.Errors) | Should-BeCollection -Count 2
                }
            }
        }

        It 'leaves a group of somebody else as it is and says so, and makes the others' {
            # The update would write the marker that proves a group to teardown, which then deletes it.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest -ParameterFilter { $Method -eq 'GET' } -MockWith {
                    [PSCustomObject]@{
                        id = 'grp-real'
                        type = 'OKTA_GROUP'
                        profile = [PSCustomObject]@{ name = 'OKTALAB-Finance'; description = 'A real group' }
                    }
                }
                $stepArgs = @{ GroupName = 'Dept-Finance', 'Dept-Sales'; PassThru = $true; Confirm = $false }

                $output = @(New-OktaGroup @stepArgs -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                $output[0].Groups | Should-BeCollection -Count 1
                $output[0].Groups[0].Key | Should-Be 'Dept-Sales'
                $output[1].FullyQualifiedErrorId | Should-Be 'OktaGroupNotCreated,New-OktaGroup'
                "$($output[1])" | Should-BeLikeString "*'OKTALAB-Finance'*was not created by the seed*"
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -ne 'GET' -and
                    ($Path -like '*grp-real*' -or ($Body -and $Body.profile.name -eq 'OKTALAB-Finance'))
                }
            }
        }

        It 'records a failed group and carries on with the rest' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') { return @() }
                    if ($Body.profile.name -eq 'OKTALAB-Sales') { throw 'HTTP 400 invalid name' }
                    return [PSCustomObject]@{ id = 'grp-ok' }
                }

                $groupArgs = @{
                    GroupName = 'Dept-Sales', 'Dept-Finance'
                    SkipMemberAssignment = $true
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = 'SilentlyContinue'
                }
                $r = New-OktaGroup @groupArgs

                $r.CreatedGroups | Should-Be 1
                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-MatchString 'OKTALAB-Sales'
            }
        }
    }
}
