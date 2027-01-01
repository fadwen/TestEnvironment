#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Host groups nest as groups do, and are easy to get silently wrong in the same way: a child
    nested before its parent exists, and a re-run that creates a duplicate.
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


Describe 'New-FreeIPAHostgroup' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -eq 'hostgroup_add_member') { return [PSCustomObject]@{ completed = @($Options.hostgroup).Count; failed = $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the parent before the children and nests them under it in one call' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAHostgroup -HostgroupName web-servers, db-servers, all-servers -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAHostgroupResult'

                $r.CreatedHostgroups | Should-Be 3
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'hostgroup_add' })
                $adds.Arguments[0] | Should-Be 'zz-test-all-servers'
                @($adds).Count | Should-BeGreaterThan 0
                foreach ($add in $adds) { $add.Options.description | Should-MatchString '\[ZZ-TEST-seed\]$' }
                $nests = @($script:Calls | Where-Object { $_.Method -eq 'hostgroup_add_member' })
                $nests.Count | Should-Be 1
                $nests[0].Arguments[0] | Should-Be 'zz-test-all-servers'
                @($nests[0].Options.hostgroup | Sort-Object) | Should-BeCollection @('zz-test-db-servers', 'zz-test-web-servers')
                $r.NestingsApplied | Should-Be 2
            }
        }

        It 'says and keeps a parent that neither exists nor is selected' {
            InModuleScope TestEnvironment {
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $r = New-FreeIPAHostgroup -HostgroupName web-servers -PassThru -Confirm:$false @quiet

                $r.CreatedHostgroups | Should-Be 1
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'hostgroup_add_member' }
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "Host group 'zz-test-web-servers' names parent 'all-servers'*"
                @($warnings | ForEach-Object { $_.Message }) | Should-BeCollection @($r.Errors)
                @($r.Hostgroups[0].Parents) | Should-BeCollection -Count 0
            }
        }

        It 'names in the result the parent that took the host group, and not one that refused it' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'hostgroup_add_member' } -MockWith {
                    $pairs = @(, @('zz-test-db-servers', 'refused'))
                    [PSCustomObject]@{
                        completed = 1
                        failed = [PSCustomObject]@{ member = [PSCustomObject]@{ hostgroup = $pairs } }
                    }
                }

                $runArgs = @{ HostgroupName = 'all-servers', 'web-servers', 'db-servers' }
                $output = @(New-FreeIPAHostgroup @runArgs -PassThru -Confirm:$false -ErrorAction Continue 2>&1)
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                $r.Errors | Should-BeCollection -Count 1
                $database = $r.Hostgroups | Where-Object { $_.Key -eq 'db-servers' }
                @($database.Parents) | Should-BeCollection -Count 0
                @($r.Hostgroups | Where-Object { $_.Key -eq 'web-servers' }).Parents |
                    Should-BeCollection @('all-servers')
            }
        }

        It 'modifies an existing host group' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-all-servers'); description = @('Every server [ZZ-TEST-seed]') }) }
                $r = New-FreeIPAHostgroup -HostgroupName all-servers -PassThru -Confirm:$false
                $r.UpdatedHostgroups | Should-Be 1
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'hostgroup_mod' }
            }
        }

        It 'creates nothing under -WhatIf' {
            # With no host group in the realm, so the create path is the one -WhatIf has to stop.
            InModuleScope TestEnvironment {
                $null = New-FreeIPAHostgroup -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
