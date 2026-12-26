#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    An ID view changes how the realm's users look to a host. Pinned: the view before its
    overrides, a user anchored by login and a group by its realm name, only the fields a row
    fills sent, the view applied to its hosts after the overrides exist, and the Default Trust
    View never named.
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


Describe 'New-FreeIPAIdView' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like '*_show') { return $null }
                if ($Method -eq 'idview_apply') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the view, then its overrides with only the fields each row fills, then applies it' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAIdView -ViewName legacy-view -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAIdViewResult'
                $r.CreatedViews | Should-Be 1
                $r.OverridesCreated | Should-Be 3
                $r.HostsApplied | Should-Be 1
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::IndexOf($methods, 'idview_add') | Should-BeLessThan ([array]::IndexOf($methods, 'idoverrideuser_add'))
                [array]::LastIndexOf($methods, 'idoverridegroup_add') | Should-BeLessThan ([array]::IndexOf($methods, 'idview_apply'))
                $zoe = ($script:Calls | Where-Object { $_.Method -eq 'idoverrideuser_add' -and $_.Arguments[1] -eq 'zmueller' })
                $zoe.Arguments[0] | Should-Be 'zz-test-legacy-view'
                $zoe.Options.uid | Should-Be 'zmueller-legacy'
                $zoe.Options.uidnumber | Should-Be 5001
                $zoe.Options.loginshell | Should-Be '/bin/bash'
                $zoe.Options.homedirectory | Should-Be '/export/home/zmueller'
                $jose = ($script:Calls | Where-Object { $_.Method -eq 'idoverrideuser_add' -and $_.Arguments[1] -eq 'jnino' })
                @($jose.Options.Keys) | Should-BeCollection @('loginshell')
                $group = ($script:Calls | Where-Object { $_.Method -eq 'idoverridegroup_add' })
                $group.Arguments[1] | Should-Be 'zz-test-dept-engineering'
                $group.Options.cn | Should-Be 'engineering-legacy'
                $group.Options.gidnumber | Should-Be 5100
                ($script:Calls | Where-Object { $_.Method -eq 'idview_apply' }).Options.host | Should-BeCollection @('zz-test-legacy01.zz-test-lab.ipa.example.com')
            }
        }

        It 'applies the unapplied view to nothing, modifies what exists, and never names the default trust view' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-unapplied-view') }) }
                Mock Invoke-FreeIPARequest {
                    $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                    if ($Method -eq 'idoverrideuser_show') { return [PSCustomObject]@{ result = [PSCustomObject]@{} } }
                    [PSCustomObject]@{ result = [PSCustomObject]@{} }
                }
                $r = New-FreeIPAIdView -ViewName unapplied-view -PassThru -Confirm:$false
                $r.UpdatedViews | Should-Be 1
                $r.OverridesUpdated | Should-Be 1
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'idview_apply' }
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'idoverrideuser_mod' -and $Arguments[1] -eq 'talvarez' -and $IgnoreError -contains 'EmptyModlist' }
                @($script:Calls | Where-Object { @($_.Arguments) -contains 'Default Trust View' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAIdView -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
