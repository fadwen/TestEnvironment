#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    FreeIPA refuses a map that has both a rule and members. Pinned: a map scoped by its HBAC
    rule with no members, and a map scoped by members with no rule.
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


Describe 'New-FreeIPASelinuxUserMap' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like '*_add_*') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'scopes a map by its HBAC rule with no members, or by members with no rule, and disables the disabled one' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPASelinuxUserMap -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPASelinuxUserMapResult'
                $r.CreatedMaps | Should-Be 3
                $staff = ($script:Calls | Where-Object { $_.Method -eq 'selinuxusermap_add' -and $_.Arguments[0] -eq 'zz-test-engineering-staff' }).Options
                $staff.seealso | Should-Be 'zz-test-engineering-ssh'
                $staff.ipaselinuxuser | Should-Be 'staff_u:s0-s0:c0.c1023'
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -like 'selinuxusermap_add_*' -and $Arguments[0] -eq 'zz-test-engineering-staff' }
                $guest = ($script:Calls | Where-Object { $_.Method -eq 'selinuxusermap_add' -and $_.Arguments[0] -eq 'zz-test-contractors-guest' }).Options
                $guest.ContainsKey('seealso') | Should-BeFalse
                ($script:Calls | Where-Object { $_.Method -eq 'selinuxusermap_add_user' -and $_.Arguments[0] -eq 'zz-test-contractors-guest' }).Options.group | Should-BeCollection @('zz-test-contractors')
                ($script:Calls | Where-Object { $_.Method -eq 'selinuxusermap_add_host' -and $_.Arguments[0] -eq 'zz-test-contractors-guest' }).Options.host | Should-BeCollection @('zz-test-kiosk01.zz-test-lab.ipa.example.com')
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'selinuxusermap_disable' -and $Arguments[0] -eq 'zz-test-legacy-unconfined' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPASelinuxUserMap -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
