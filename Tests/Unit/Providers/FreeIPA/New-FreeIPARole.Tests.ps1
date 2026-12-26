#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The delegation chain. Pinned: permissions before privileges before roles, the write
    permission's filter carrying the tag substituted for its placeholder, a stock privilege
    named through builtin: sent by its own name and never created, and a host as a role member.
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


Describe 'New-FreeIPARole' -Tag 'Unit', 'Public', 'Safety' {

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

        It 'builds the chain from the bottom, with the tag substituted into the write permission''s filter' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPARole -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPARoleResult'
                $r.PermissionsCreated | Should-Be 3
                $r.PrivilegesCreated | Should-Be 3
                $r.CreatedRoles | Should-Be 4
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'permission_add') | Should-BeLessThan ([array]::IndexOf($methods, 'privilege_add'))
                [array]::LastIndexOf($methods, 'privilege_add') | Should-BeLessThan ([array]::IndexOf($methods, 'role_add'))
                $write = ($script:Calls | Where-Object { $_.Method -eq 'permission_add' -and $_.Arguments[0] -eq 'zz-test-reset-lab-passwords' }).Options
                $write.ipapermright | Should-BeCollection @('write')
                $write.type | Should-Be 'user'
                $write.extratargetfilter | Should-BeCollection @('(userclass=ZZ-TEST-seed)')
                $read = ($script:Calls | Where-Object { $_.Method -eq 'permission_add' -and $_.Arguments[0] -eq 'zz-test-read-lab-sudo' }).Options
                $read.ContainsKey('extratargetfilter') | Should-BeFalse
                $read.ContainsKey('attrs') | Should-BeFalse
            }
        }

        It 'names a stock privilege by its own name inside a role and never creates or modifies it' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPARole -RoleName lab-helpdesk -Confirm:$false
                ($script:Calls | Where-Object { $_.Method -eq 'role_add_privilege' }).Options.privilege | Should-BeCollection @('zz-test-lab-password-reset', 'Password Policy Readers')
                @($script:Calls | Where-Object { $_.Method -like 'privilege_*' -and $_.Arguments[0] -eq 'Password Policy Readers' }) | Should-BeCollection -Count 0
                ($script:Calls | Where-Object { $_.Method -eq 'role_add_member' }).Options.group | Should-BeCollection @('zz-test-lab-admins')
            }
        }

        It 'adds a host as a role member, and gives the empty role its privilege and nobody' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPARole -RoleName lab-host-self, empty-role -Confirm:$false
                ($script:Calls | Where-Object { $_.Method -eq 'role_add_member' -and $_.Arguments[0] -eq 'zz-test-lab-host-self' }).Options.host | Should-BeCollection @('zz-test-web01.zz-test-lab.ipa.example.com')
                @($script:Calls | Where-Object { $_.Method -eq 'role_add_member' -and $_.Arguments[0] -eq 'zz-test-empty-role' }) | Should-BeCollection -Count 0
                ($script:Calls | Where-Object { $_.Method -eq 'role_add_privilege' -and $_.Arguments[0] -eq 'zz-test-empty-role' }).Options.privilege | Should-BeCollection @('zz-test-lab-sudo-auditors')
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPARole -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
