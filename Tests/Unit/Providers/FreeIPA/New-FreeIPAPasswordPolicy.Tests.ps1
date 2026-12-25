#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The global policy governs everybody in the realm, so it is never named. Pinned too: one
    policy for each seeded group, with the API's attribute names.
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


Describe 'New-FreeIPAPasswordPolicy' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates one policy per seeded group with the API''s attribute names, and never names the global policy' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAPasswordPolicy -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAPasswordPolicyResult'
                $r.CreatedPolicies | Should-Be 3
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'pwpolicy_add' })
                $adds.Arguments | Should-BeCollection @('zz-test-lab-admins', 'zz-test-contractors', 'zz-test-dept-sales')
                $sales = ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-dept-sales' }).Options
                $sales.cospriority | Should-Be 200
                $sales.krbmaxpwdlife | Should-Be 0
                $sales.passwordgracelimit | Should-Be -1
                $admins = ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-lab-admins' }).Options
                $admins.krbpwdminlength | Should-Be 20
                $admins.krbpwdmindiffchars | Should-Be 4
                $admins.krbpwdlockoutduration | Should-Be 1800
                @($script:Calls | Where-Object { @($_.Arguments) -contains 'global_policy' }) | Should-BeCollection -Count 0
            }
        }

        It 'modifies a policy that exists' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-contractors') }) }
                $r = New-FreeIPAPasswordPolicy -GroupName contractors -PassThru -Confirm:$false
                $r.UpdatedPolicies | Should-Be 1
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'pwpolicy_mod' -and $IgnoreError -contains 'EmptyModlist' }
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'pwpolicy_add' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAPasswordPolicy -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
