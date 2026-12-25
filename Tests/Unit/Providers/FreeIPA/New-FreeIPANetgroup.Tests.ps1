#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A netgroup can hold another netgroup, so every one has to exist before any gets members.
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


Describe 'New-FreeIPANetgroup' -Tag 'Unit', 'Public' {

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

        It 'creates every netgroup before adding members, so a nested netgroup exists when it is named' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPANetgroup -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPANetgroupResult'
                $r.CreatedNetgroups | Should-Be 4
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'netgroup_add') | Should-BeLessThan ([array]::IndexOf($methods, 'netgroup_add_member'))
                $nfs = ($script:Calls | Where-Object { $_.Method -eq 'netgroup_add_member' -and $_.Arguments[0] -eq 'zz-test-eng-nfs' }).Options
                $nfs.group | Should-BeCollection @('zz-test-dept-engineering')
                $nfs.hostgroup | Should-BeCollection @('zz-test-web-servers', 'zz-test-db-servers')
                $nfs.ContainsKey('user') | Should-BeFalse
                $all = ($script:Calls | Where-Object { $_.Method -eq 'netgroup_add_member' -and $_.Arguments[0] -eq 'zz-test-lab-all' }).Options
                $all.netgroup | Should-BeCollection @('zz-test-eng-nfs', 'zz-test-zurich')
                ($script:Calls | Where-Object { $_.Method -eq 'netgroup_add_member' -and $_.Arguments[0] -eq 'zz-test-zurich' }).Options.host | Should-BeCollection @('zz-test-kiosk01.zz-test-lab.ipa.example.com')
                @($script:Calls | Where-Object { $_.Method -eq 'netgroup_add_member' -and $_.Arguments[0] -eq 'zz-test-empty-net' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPANetgroup -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
