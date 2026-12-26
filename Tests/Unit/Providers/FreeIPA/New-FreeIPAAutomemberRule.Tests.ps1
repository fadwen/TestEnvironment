#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    An automember rebuild can reach everybody in the realm. Pinned: rules and conditions with
    the exclusive regex kept apart, and the rebuild scoped to the seeded users and hosts by
    name in batches, never the realm at large.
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


Describe 'New-FreeIPAAutomemberRule' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject {
                switch ($Type) {
                    'Users' { @(1..120 | ForEach-Object { [PSCustomObject]@{ uid = @("user$_") } }) }
                    'Hosts' { @(1..3 | ForEach-Object { [PSCustomObject]@{ fqdn = @("zz-test-h$_.ipa.example.com") } }) }
                    default { @() }
                }
            }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -eq 'automember_add_condition') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                if ($Method -eq 'automember_rebuild') { return [PSCustomObject]@{ summary = 'Automember rebuild task finished' } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates each rule with its kind, keeps an exclusive regex apart from an inclusive one, and rebuilds only the seeded entries in batches' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAAutomemberRule -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAAutomemberRuleResult'
                $r.CreatedRules | Should-Be 5
                $r.ConditionsApplied | Should-Be 5
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'automember_add' })
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-contractors' }).Options.type | Should-Be 'group'
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-workstations' }).Options.type | Should-Be 'hostgroup'
                $empty = ($script:Calls | Where-Object { $_.Method -eq 'automember_add_condition' -and $_.Arguments[0] -eq 'zz-test-empty-hold' }).Options
                $empty.key | Should-Be 'uid'
                $empty.automemberexclusiveregex | Should-BeCollection @('.*')
                $empty.ContainsKey('automemberinclusiveregex') | Should-BeFalse
                $contractors = ($script:Calls | Where-Object { $_.Method -eq 'automember_add_condition' -and $_.Arguments[0] -eq 'zz-test-contractors' }).Options
                $contractors.key | Should-Be 'employeetype'
                $contractors.automemberinclusiveregex | Should-BeCollection @('^Contractor$')

                $rebuilds = @($script:Calls | Where-Object { $_.Method -eq 'automember_rebuild' })
                $rebuilds.Count | Should-Be 3
                @($rebuilds | Where-Object { $_.Options.type -eq 'group' } | ForEach-Object { $_.Options.users.Count }) | Should-BeCollection @(100, 20)
                ($rebuilds | Where-Object { $_.Options.type -eq 'hostgroup' }).Options.hosts.Count | Should-Be 3
                foreach ($rebuild in $rebuilds) { ($rebuild.Options.ContainsKey('users') -or $rebuild.Options.ContainsKey('hosts')) | Should-BeTrue }
                $r.EntriesRebuilt | Should-Be 123
            }
        }

        It 'skips the rebuild when told, and never reads or sets the default group' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAAutomemberRule -SkipRebuild -Confirm:$false
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'automember_rebuild' }
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -like 'automember_default_group*' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAAutomemberRule -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
