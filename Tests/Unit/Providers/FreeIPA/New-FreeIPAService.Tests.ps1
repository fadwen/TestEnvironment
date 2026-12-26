#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Pinned: the principal under the realm's domain, forced because the host may have no DNS
    entry, the authentication indicator, managed-by through the host, and delegation targets
    before the rules that name them with realm-qualified principals.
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


Describe 'New-FreeIPAService' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com'; Realm = 'IPA.EXAMPLE.COM' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like '*_add_*') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ krbcanonicalname = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates each service on its seeded host with force, an indicator where the row has one, and managed-by through the host' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAService -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAServiceResult'
                $r.CreatedServices | Should-Be 4
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'service_add' })
                $adds.Arguments | Should-BeCollection @('HTTP/zz-test-web01.zz-test-lab.ipa.example.com', 'postgres/zz-test-db01.zz-test-lab.ipa.example.com', 'ldap/zz-test-legacy01.zz-test-lab.ipa.example.com', 'HTTP/zz-test-bastion01.zz-test-lab.ipa.example.com')
                foreach ($add in $adds) { $add.Options.force | Should-BeTrue }
                ($adds | Where-Object { $_.Arguments[0] -like 'HTTP/zz-test-bastion01*' }).Options.krbprincipalauthind | Should-BeCollection @('otp')
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'service_add_host' -and $Arguments[0] -eq 'postgres/zz-test-db01.zz-test-lab.ipa.example.com' -and $Options.host -contains 'zz-test-web01.zz-test-lab.ipa.example.com' }
                @($script:Calls | Where-Object { $_.Method -like '*keytab*' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates delegation targets before the rules that name them, with realm-qualified principals' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAService -PassThru -Confirm:$false
                $r.DelegationTargetsCreated | Should-Be 2
                $r.DelegationRulesCreated | Should-Be 1
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'servicedelegationtarget_add') | Should-BeLessThan ([array]::IndexOf($methods, 'servicedelegationrule_add'))
                ($script:Calls | Where-Object { $_.Method -eq 'servicedelegationtarget_add_member' -and $_.Arguments[0] -eq 'zz-test-ldap-targets' }).Options.principal | Should-BeCollection @('ldap/zz-test-legacy01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM')
                ($script:Calls | Where-Object { $_.Method -eq 'servicedelegationrule_add_member' }).Options.principal | Should-BeCollection @('HTTP/zz-test-web01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM')
                ($script:Calls | Where-Object { $_.Method -eq 'servicedelegationrule_add_target' }).Options.servicedelegationtarget | Should-BeCollection @('zz-test-ldap-targets')
                @($script:Calls | Where-Object { $_.Method -eq 'servicedelegationtarget_add_member' -and $_.Arguments[0] -eq 'zz-test-empty-target' }) | Should-BeCollection -Count 0
                @($script:Calls | Where-Object { @($_.Arguments) -like 'ipa-*-delegation*' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAService -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
