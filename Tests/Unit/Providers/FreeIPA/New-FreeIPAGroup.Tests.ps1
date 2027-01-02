#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Groups are the containers everything else joins, and two things about them are easy to get
    silently wrong: a child nested before its parent exists, and a re-run that creates a
    duplicate or changes a type FreeIPA cannot change. Pinned: depth order, the prefix and the
    marker on every create, the type flags, nesting applied as membership of the parent after
    every group exists, a re-run that modifies rather than adds and tolerates an empty modlist,
    and the 'already a member' answer treated as success.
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
            'Calls'
        )
    }
}


Describe 'New-FreeIPAGroup' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -eq 'group_add_member') { return [PSCustomObject]@{ completed = @($Options.group).Count; failed = [PSCustomObject]@{ member = [PSCustomObject]@{ group = @() } } } }
                if ($Method -eq 'group_add_member_manager') { return [PSCustomObject]@{ completed = (@($Options.user | Where-Object { $_ }).Count + @($Options.group | Where-Object { $_ }).Count); failed = $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses an unknown name' {
            InModuleScope TestEnvironment {
                { New-FreeIPAGroup -GroupName nope -Confirm:$false } | Should-Throw -ExceptionMessage '*No definition*nope*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the chain in depth order, with the prefix, the marker and the type each row asks for' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAGroup -GroupName team-platform, all-staff, dept-engineering, ext-partners, ext-partners-posix -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAGroupResult'

                $r.CreatedGroups | Should-Be 5
                $r.Errors | Should-BeCollection -Count 0
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'group_add' })
                $adds.Arguments | Should-BeCollection @('zz-test-all-staff', 'zz-test-ext-partners-posix', 'zz-test-dept-engineering', 'zz-test-ext-partners', 'zz-test-team-platform')
                foreach ($add in $adds) { $add.Options.description | Should-MatchString '\[ZZ-TEST-seed\]$' }
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-team-platform' }).Options.nonposix | Should-BeTrue
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-ext-partners' }).Options.external | Should-BeTrue
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-all-staff' }).Options.ContainsKey('nonposix') | Should-BeFalse
            }
        }

        It 'adds the manager groups a row names by realm name after every group exists, and leaves the manager users to the users step' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAGroup -Tier Core -PassThru -Confirm:$false
                $r.ManagersApplied | Should-Be 1
                $r.ManagersDeferred | Should-Be 2
                $managers = @($script:Calls | Where-Object { $_.Method -eq 'group_add_member_manager' })
                @($managers | ForEach-Object { $_.Arguments[0] }) | Should-BeCollection @('zz-test-contractors')
                ($managers | Where-Object { $_.Arguments[0] -eq 'zz-test-contractors' }).Options.group | Should-BeCollection @('zz-test-lab-admins')
                # No user is named before any user exists.
                @($managers | Where-Object { $_.Options.ContainsKey('user') }) | Should-BeCollection -Count 0
                # After the last group_add, never before.
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'group_add') | Should-BeLessThan ([array]::IndexOf($methods, 'group_add_member_manager'))
            }
        }

        It 'nests by adding children as members of the parent, after every group exists' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAGroup -GroupName all-staff, dept-engineering, team-platform -PassThru -Confirm:$false

                $nests = @($script:Calls | Where-Object { $_.Method -eq 'group_add_member' })
                $nests.Count | Should-Be 2
                ($nests | Where-Object { $_.Arguments[0] -eq 'zz-test-all-staff' }).Options.group | Should-BeCollection @('zz-test-dept-engineering')
                ($nests | Where-Object { $_.Arguments[0] -eq 'zz-test-dept-engineering' }).Options.group | Should-BeCollection @('zz-test-team-platform')
                $r.NestingsApplied | Should-Be 2
                # Every add came before any nesting.
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'group_add') | Should-BeLessThan ([array]::IndexOf($methods, 'group_add_member'))
            }
        }

        It 'says and keeps a parent that neither exists nor is selected, and nests under one that exists' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-dept-engineering'); description = @('Engineering [ZZ-TEST-seed]') }) }

                $r = New-FreeIPAGroup -GroupName team-platform, dept-sales -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue

                $r.CreatedGroups | Should-Be 2
                @($warnings | Where-Object { $_ -like "*names parent 'all-staff'*" }).Count | Should-Be 1
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "Group 'zz-test-dept-sales' names parent 'all-staff'*"
                $nests = @($script:Calls | Where-Object { $_.Method -eq 'group_add_member' })
                $nests.Arguments | Should-BeCollection @('zz-test-dept-engineering')
                $platform = @($r.Groups | Where-Object { $_.Key -eq 'team-platform' })
                $platform.Parents | Should-BeCollection @('dept-engineering')
                $sales = $r.Groups | Where-Object { $_.Key -eq 'dept-sales' }
                @($sales.Parents) | Should-BeCollection -Count 0
            }
        }

        It 'does not say that a parent without the marker is missing' {
            InModuleScope TestEnvironment {
                # The listing that proves the groups is the real one, and the realm answers it with the
                # group as somebody left it who wrote another description.
                $listing = (Get-Command -Name Get-FreeIPASeededObject -CommandType Function).ScriptBlock
                Mock Get-FreeIPASeededObject { & $listing @PesterBoundParameters }
                Mock Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'group_find' } -MockWith {
                    [PSCustomObject]@{ cn = @('zz-test-all-staff'); description = @('Everybody') }
                }

                $runArgs = @{ GroupName = 'dept-sales'; PassThru = $true; Confirm = $false }
                $r = New-FreeIPAGroup @runArgs -WarningAction SilentlyContinue

                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'group_find' }
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-Be ("Group 'zz-test-dept-sales' names parent 'all-staff', which does not " +
                    'exist, or is not one the seed may use. Left unnested.')
            }
        }

        It 'names no parent in the result that refused the group' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'group_add_member' } -MockWith {
                    $pairs = @(, @('zz-test-dept-sales', 'refused'))
                    [PSCustomObject]@{
                        completed = 1
                        failed = [PSCustomObject]@{ member = [PSCustomObject]@{ group = $pairs } }
                    }
                }

                $runArgs = @{ GroupName = 'all-staff', 'dept-engineering', 'dept-sales' }
                $output = @(New-FreeIPAGroup @runArgs -PassThru -Confirm:$false -ErrorAction Continue 2>&1)
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                $r.Errors | Should-BeCollection -Count 1
                $sales = $r.Groups | Where-Object { $_.Key -eq 'dept-sales' }
                @($sales.Parents) | Should-BeCollection -Count 0
                @($r.Groups | Where-Object { $_.Key -eq 'dept-engineering' }).Parents |
                    Should-BeCollection @('all-staff')
            }
        }

        It 'modifies a group that already exists rather than adding it, and tolerates nothing to change' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-all-staff'); description = @('Every internal employee [ZZ-TEST-seed]') }) }

                $r = New-FreeIPAGroup -GroupName all-staff -PassThru -Confirm:$false

                $r.CreatedGroups | Should-Be 0
                $r.UpdatedGroups | Should-Be 1
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'group_mod' -and $IgnoreError -contains 'EmptyModlist' }
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'group_add' }
            }
        }

        It 'treats an existing membership as success' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    if ($Method -eq 'group_add_member') {
                        return [PSCustomObject]@{ completed = 0; failed = [PSCustomObject]@{ member = [PSCustomObject]@{ group = @(, @('zz-test-dept-engineering', 'This entry is already a member')) } } }
                    }
                    [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
                }
                $r = New-FreeIPAGroup -GroupName all-staff, dept-engineering -PassThru -Confirm:$false
                $r.Errors | Should-BeCollection -Count 0
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAGroup -Tier Core -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }

    Context 'Error Handling' {

        It 'treats any other membership failure as an error' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    if ($Method -eq 'group_add_member') {
                        return [PSCustomObject]@{ completed = 0; failed = [PSCustomObject]@{ member = [PSCustomObject]@{ group = @(, @('zz-test-dept-engineering', 'no such entry')) } } }
                    }
                    [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
                }
                $r = New-FreeIPAGroup -GroupName all-staff, dept-engineering -PassThru -Confirm:$false -ErrorAction SilentlyContinue
                @($r.Errors).Count | Should-Be 1
                $r.Errors[0] | Should-MatchString 'no such entry'
            }
        }
    }
}
