#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one place the membership rules in ADSecurityGroups.csv are interpreted.

    The rules used to be a regex switch on group names inside a background job, where no mock
    could reach them and every search ran across the whole domain. What is pinned here is the
    contract the rows now rely on: the filter goes to the directory as written and scoped to the
    seed OU, a device-owner rule keeps only owners inside the seed OU, a person matched twice is
    returned once, and a limit picks the same people every run.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Root', 'TestUser'
        )
    }
}


Describe 'Resolve-ADTestGroupMember' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Root = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
            $script:TestUser = {
                param($sam)
                [PSCustomObject]@{ SamAccountName = $sam; DistinguishedName = "CN=$sam,OU=Users,$($script:Root)" }
            }
            Mock Get-ADUser { @((& $script:TestUser 'bmoore'), (& $script:TestUser 'alopez'), (& $script:TestUser 'alopez')) }
            Mock Get-ADComputer { @() }
        }
    }

    Context 'Core Functionality' {

        It 'sends the filter to the directory as written, scoped to the seed OU' {
            InModuleScope TestEnvironment {
                $rule = [PSCustomObject]@{ GroupName = 'Sales'; MemberFilter = "Department -eq 'Sales'"; MemberSource = ''; MemberLimit = '' }

                $null = Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root

                Should-Invoke Get-ADUser -Times 1 -Exactly -ParameterFilter {
                    $Filter -eq "Department -eq 'Sales'" -and $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                }
            }
        }

        It 'returns a person matched twice once' {
            InModuleScope TestEnvironment {
                $rule = [PSCustomObject]@{ GroupName = 'Sales'; MemberFilter = "Department -eq 'Sales'"; MemberSource = ''; MemberLimit = '' }

                $members = @(Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root)

                @($members.SamAccountName | Sort-Object) | Should-BeCollection @('alopez', 'bmoore')
            }
        }

        It 'takes the first so many by account name when the row sets a limit, so the same people are chosen every run' {
            InModuleScope TestEnvironment {
                Mock Get-ADUser { @((& $script:TestUser 'zwhite'), (& $script:TestUser 'mbell'), (& $script:TestUser 'alopez'), (& $script:TestUser 'kim')) }
                $rule = [PSCustomObject]@{ GroupName = 'Test Domain Admins'; MemberFilter = "Title -like '*IT*'"; MemberSource = ''; MemberLimit = '2' }

                @((Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root).SamAccountName) | Should-BeCollection @('alopez', 'kim')
            }
        }

        It 'leaves out the edge case users, at any depth under OU=EdgeCases, before a limit is applied' {
            # The edge cases are created after the groups step, so the seed's rules never see them.
            # A verifier resolving the same rule afterwards once expected all fourteen enabled edge
            # case users in every "every enabled account" group, and failed 70 memberships.
            InModuleScope TestEnvironment {
                Mock Get-ADUser {
                    @(
                        [PSCustomObject]@{ SamAccountName = 'aaedge'; DistinguishedName = "CN=EdgeCase Mixed User,OU=MixedMembership,OU=EdgeCases,$($script:Root)" }
                        [PSCustomObject]@{ SamAccountName = 'abcomma'; DistinguishedName = "CN=Nakamura\, Yuki,OU=CommaNames,OU=EdgeCases,$($script:Root)" }
                        (& $script:TestUser 'bmoore')
                        (& $script:TestUser 'cdavis')
                        [PSCustomObject]@{ SamAccountName = 'dlookalike'; DistinguishedName = "CN=dlookalike,OU=EdgeCasesArchive,$($script:Root)" }
                    )
                }
                $rule = [PSCustomObject]@{ GroupName = 'WiFi Users'; MemberFilter = "Enabled -eq 'True'"; MemberSource = ''; MemberLimit = '2' }

                @((Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root).SamAccountName) | Should-BeCollection @('bmoore', 'cdavis')

                $rule.MemberLimit = ''
                $all = @((Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root).SamAccountName)
                $all | Should-BeCollection -Count 3
                $all | Should-ContainCollection 'dlookalike'
            }
        }

        It 'returns nothing, and asks the directory nothing, for a row with no rule' {
            InModuleScope TestEnvironment {
                $rule = [PSCustomObject]@{ GroupName = 'Zürich Site Access'; MemberFilter = ''; MemberSource = ''; MemberLimit = '' }

                @(Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root) | Should-BeCollection -Count 0
                Should-NotInvoke Get-ADUser
            }
        }

        Context 'Device owners' {

            It 'filters the seeded computers and returns their owners, dropping an owner outside the seed OU' {
                # -Identity cannot take -SearchBase, so the owner's distinguished name is the check.
                # Without it a device managed by a real account puts that account in a seeded group.
                InModuleScope TestEnvironment {
                    Mock Get-ADComputer {
                        @(
                            [PSCustomObject]@{ Name = 'ZZ-TEST-MOBILE-001'; ManagedBy = "CN=bmoore,OU=Users,$($script:Root)" }
                            [PSCustomObject]@{ Name = 'ZZ-TEST-MOBILE-002'; ManagedBy = "CN=bmoore,OU=Users,$($script:Root)" }
                            [PSCustomObject]@{ Name = 'ZZ-TEST-MOBILE-003'; ManagedBy = 'CN=Administrator,CN=Users,DC=contoso,DC=com' }
                            [PSCustomObject]@{ Name = 'ZZ-TEST-MOBILE-004'; ManagedBy = $null }
                        )
                    }
                    Mock Get-ADUser {
                        $sam = ($Identity -split ',')[0] -replace '^CN=', ''
                        [PSCustomObject]@{ SamAccountName = $sam; DistinguishedName = $Identity }
                    }
                    $rule = [PSCustomObject]@{ GroupName = 'Mobile Device Users'; MemberFilter = "Name -like '*Mobile*'"; MemberSource = 'DeviceOwner'; MemberLimit = '' }

                    $members = @(Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root)

                    @($members.SamAccountName) | Should-BeCollection @('bmoore')
                    Should-Invoke Get-ADComputer -Times 1 -Exactly -ParameterFilter {
                        $Filter -eq "Name -like '*Mobile*'" -and $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                    }
                    Should-NotInvoke Get-ADUser -ParameterFilter { $Identity -like 'CN=Administrator,*' }
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'fails the rule when an owner could not be read, and passes over one that is gone' {
            InModuleScope TestEnvironment {
                Mock Get-ADComputer {
                    foreach ($owner in 'gone', 'bmoore') {
                        [PSCustomObject]@{ ManagedBy = "CN=$owner,OU=Users,$($script:Root)" }
                    }
                }
                Mock Get-ADUser { [PSCustomObject]@{ SamAccountName = 'bmoore'; DistinguishedName = $Identity } }
                Mock Get-ADUser -ParameterFilter { $Identity -like 'CN=gone,*' } {
                    Write-Error 'Cannot find an object' -Category ObjectNotFound
                }
                $rule = [PSCustomObject]@{
                    GroupName = 'Mobile Device Users'; MemberFilter = "Name -like '*Mobile*'"
                    MemberSource = 'DeviceOwner'; MemberLimit = ''
                }

                @((Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root).SamAccountName) |
                    Should-BeCollection @('bmoore')

                Mock Get-ADUser -ParameterFilter { $Identity -like 'CN=gone,*' } {
                    Write-Error 'The server is busy' -Category ResourceUnavailable
                }
                { Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root } |
                    Should-Throw -ExceptionMessage '*The server is busy*'
            }
        }

        It 'refuses a source it does not know rather than guessing' {
            InModuleScope TestEnvironment {
                $rule = [PSCustomObject]@{ GroupName = 'Odd'; MemberFilter = "Enabled -eq 'True'"; MemberSource = 'Everyone'; MemberLimit = '' }
                { Resolve-ADTestGroupMember -Rule $rule -SeedRoot $script:Root } | Should-Throw -ExceptionMessage '*unknown MemberSource*'
            }
        }
    }
}
