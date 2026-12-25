#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A CA ACL decides who may be issued a certificate, so what is pinned here is mostly
    restraint: members resolved to realm names, a profile or CA named only through builtin:, a
    category of all sent as the category, the disabled rule disabled, and the stock rule never
    named.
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


Describe 'New-FreeIPACaAcl' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com'; Realm = 'IPA.EXAMPLE.COM' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like 'caacl_add_*') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates each rule with the marker, resolves members to realm names, names a profile or CA only as builtin, and disables the paused one' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPACaAcl -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPACaAclResult'
                $r.CreatedAcls | Should-Be 4
                $r.Errors | Should-BeCollection -Count 0

                $users = ($script:Calls | Where-Object { $_.Method -eq 'caacl_add' -and $_.Arguments[0] -eq 'zz-test-user-certs' }).Options
                $users.description | Should-MatchString '\[ZZ-TEST-seed\]$'
                $users.ContainsKey('usercategory') | Should-BeFalse
                $members = ($script:Calls | Where-Object { $_.Method -eq 'caacl_add_user' -and $_.Arguments[0] -eq 'zz-test-user-certs' }).Options
                @($members.user) | Should-BeCollection @('talvarez', 'mbell')
                @($members.group) | Should-BeCollection @('zz-test-dept-engineering', 'zz-test-lab-admins')
                @(($script:Calls | Where-Object { $_.Method -eq 'caacl_add_profile' -and $_.Arguments[0] -eq 'zz-test-user-certs' }).Options.certprofile) | Should-BeCollection @('IECUserRoles')
                @(($script:Calls | Where-Object { $_.Method -eq 'caacl_add_ca' -and $_.Arguments[0] -eq 'zz-test-user-certs' }).Options.ca) | Should-BeCollection @('ipa')

                $web = ($script:Calls | Where-Object { $_.Method -eq 'caacl_add_host' -and $_.Arguments[0] -eq 'zz-test-web-service-certs' }).Options
                @($web.hostgroup) | Should-BeCollection @('zz-test-web-servers')
                @(($script:Calls | Where-Object { $_.Method -eq 'caacl_add_service' -and $_.Arguments[0] -eq 'zz-test-web-service-certs' }).Options.service) |
                    Should-BeCollection @('HTTP/zz-test-web01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM', 'HTTP/zz-test-bastion01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM')

                # Every profile and every CA as categories, and nothing added to it.
                $empty = ($script:Calls | Where-Object { $_.Method -eq 'caacl_add' -and $_.Arguments[0] -eq 'zz-test-empty-acl' }).Options
                $empty.ipacertprofilecategory | Should-Be 'all'
                $empty.ipacacategory | Should-Be 'all'
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -like 'caacl_add_*' -and $Arguments[0] -eq 'zz-test-empty-acl' }

                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'caacl_disable' -and $Arguments[0] -eq 'zz-test-smartcard-pilot' }
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'caacl_disable' -and $Arguments[0] -ne 'zz-test-smartcard-pilot' }
            }
        }

        It 'never names the stock rule, and every request carries the prefix' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPACaAcl -Confirm:$false
                $named = @($script:Calls | Where-Object { $_.Method -like 'caacl_*' } | ForEach-Object { $_.Arguments[0] })
                $named.Count | Should-BeGreaterThan 0
                @($named | Where-Object { $_ -notlike 'zz-test-*' }) | Should-BeCollection -Count 0
                $named | Should-NotContainCollection @('hosts_services_caIPAserviceCert')
                (Get-Command New-FreeIPACaAcl).Parameters.Keys | Should-NotContainCollection @('IncludeStock', 'Force')
            }
        }

        It 'modifies and re-enables what exists on a re-run' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-user-certs'); description = @('x [ZZ-TEST-seed]') }) }
                $r = New-FreeIPACaAcl -AclName user-certs -PassThru -Confirm:$false
                $r.UpdatedAcls | Should-Be 1
                $r.CreatedAcls | Should-Be 0
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'caacl_mod' }
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'caacl_enable' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPACaAcl -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
