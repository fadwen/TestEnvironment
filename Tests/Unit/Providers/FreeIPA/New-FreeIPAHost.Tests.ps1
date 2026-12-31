#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Every seeded host is a record and never a machine, and the two things that would make it
    otherwise are pinned: the add is forced, so the realm's DNS is never consulted or
    written, and nothing here ever touches a keytab. Beyond that: the fully qualified name
    under the realm's domain, the tag and the class in userclass, the list attributes sent as
    lists, membership one call per host group after every host exists, and the managed-by
    relationship applied only once both hosts exist.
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
            'Calls', 'ZoneExists'
        )
    }
}


Describe 'New-FreeIPAHost' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            # The batch carries what were single calls; the shim records each command as one so
            # the assertions below stay about the commands, and answers each with its own entry.
            Mock Invoke-FreeIPABatch {
                foreach ($c in @($Command)) {
                    $script:Calls.Add(@{ Method = $c.Method; Arguments = @($c.Arguments); Options = $c.Options; IgnoreError = @($c.IgnoreError) })
                    [PSCustomObject]@{ Command = $c; Success = $true; Ignored = $false; Result = [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @($c.Arguments[0]) } }; ErrorName = $null; ErrorMessage = $null }
                }
            }
            $script:ZoneExists = $true
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like '*_add_member' -or $Method -eq 'host_add_managedby') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                if ($Method -eq 'dnszone_show') { if ($script:ZoneExists) { return [PSCustomObject]@{ result = [PSCustomObject]@{ idnsname = @($Arguments[0]) } } } else { return $null } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ fqdn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every host as a forced record in the seed zone, with the tag and class in userclass and the address the row gives' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAHost -HostName web01, bastion01, orphan01 -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAHostResult'

                $r.CreatedHosts | Should-Be 3
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'host_add' })
                $adds.Arguments | Should-BeCollection @('zz-test-web01.zz-test-lab.ipa.example.com', 'zz-test-bastion01.zz-test-lab.ipa.example.com', 'zz-test-orphan01.zz-test-lab.ipa.example.com')
                foreach ($add in $adds) {
                    $add.Options.force | Should-BeTrue
                    $add.Options.description | Should-MatchString '\[ZZ-TEST-seed\]'
                }
                # The zone is looked up once, by the seed's name, and the address goes to FreeIPA
                # for it to write the A and PTR records; the host with no address gets none.
                $zoneLookups = @($script:Calls | Where-Object { $_.Method -eq 'dnszone_show' })
                $zoneLookups.Count | Should-Be 1
                $zoneLookups[0].Arguments | Should-BeCollection @('zz-test-lab.ipa.example.com')
                $web = ($adds | Where-Object { $_.Arguments[0] -like 'zz-test-web01.*' }).Options
                $web.ip_address | Should-Be '10.213.0.11'
                ($adds | Where-Object { $_.Arguments[0] -like 'zz-test-orphan01.*' }).Options.ContainsKey('ip_address') | Should-BeFalse
                $web.userclass | Should-BeCollection @('ZZ-TEST-seed', 'server')
                $web.nsosversion | Should-Be 'Rocky Linux 9.4'
                $web.ipasshpubkey.Count | Should-Be 1
                $web.macaddress | Should-BeCollection @('52:54:00:1a:2b:01')
                ($adds | Where-Object { $_.Arguments[0] -like 'zz-test-bastion01.*' }).Options.krbprincipalauthind | Should-BeCollection @('otp')
                $orphan = ($adds | Where-Object { $_.Arguments[0] -like 'zz-test-orphan01.*' }).Options
                $orphan.userclass | Should-BeCollection @('ZZ-TEST-seed')
                $orphan.description | Should-Be '[ZZ-TEST-seed]'
                $orphan.ContainsKey('nsosversion') | Should-BeFalse
            }
        }

        It 'places hosts one call per host group after every host exists, and applies managed-by only when both hosts exist' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAHost -HostName web01, db01, nfs01 -PassThru -Confirm:$false

                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'host_add') | Should-BeLessThan ([array]::IndexOf($methods, 'hostgroup_add_member'))
                $memberships = @($script:Calls | Where-Object { $_.Method -eq 'hostgroup_add_member' })
                @($memberships.Arguments | Sort-Object) | Should-BeCollection @('zz-test-all-servers', 'zz-test-db-servers', 'zz-test-web-servers')
                ($memberships | Where-Object { $_.Arguments[0] -eq 'zz-test-all-servers' }).Options.host | Should-BeCollection @('zz-test-nfs01.zz-test-lab.ipa.example.com')
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'host_add_managedby' -and $Arguments[0] -eq 'zz-test-db01.zz-test-lab.ipa.example.com' -and $Options.host -contains 'zz-test-web01.zz-test-lab.ipa.example.com' }
                $r.MembershipsApplied | Should-Be 3
            }
        }

        It 'says and keeps a manager that neither exists nor is selected, and leaves the host unmanaged' {
            InModuleScope TestEnvironment {
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $r = New-FreeIPAHost -HostName db01 -PassThru -Confirm:$false @quiet
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'host_add_managedby' }
                @($warnings | Where-Object { $_ -like "*managed by 'web01'*" }).Count | Should-Be 1
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "Host 'zz-test-db01.*' is managed by 'web01', which does not*"
            }
        }

        It 'creates the hosts without addresses, with one warning, when the seed zone is not there' {
            InModuleScope TestEnvironment {
                $script:ZoneExists = $false
                $r = New-FreeIPAHost -HostName web01, db01 -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue
                $r.CreatedHosts | Should-Be 2
                @($script:Calls | Where-Object { $_.Method -eq 'host_add' -and $_.Options.ContainsKey('ip_address') }).Count | Should-Be 0
                @($warnings | Where-Object { $_ -like '*without addresses*' }).Count | Should-Be 1
                # A seed can skip DNS, and a zone that was refused is in the Errors of the DNS step.
                $r.Errors | Should-BeCollection -Count 0
            }
        }

        It 'modifies a host that exists without forcing' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ fqdn = @('zz-test-web01.zz-test-lab.ipa.example.com'); userclass = @('ZZ-TEST-seed', 'server') }) }
                $r = New-FreeIPAHost -HostName web01 -PassThru -Confirm:$false
                $r.UpdatedHosts | Should-Be 1
                @($script:Calls | Where-Object { $_.Method -eq 'host_mod' -and -not $_.Options.ContainsKey('force') -and $_.IgnoreError -contains 'EmptyModlist' }).Count | Should-Be 1
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'host_add' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAHost -Tier Core -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }

        It 'never writes DNS itself, only reads the seed zone, and never touches a keytab through any method it calls' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAHost -Tier Core -Confirm:$false
                $methods = @($script:Calls | ForEach-Object { $_.Method } | Sort-Object -Unique)
                # The A and PTR records are FreeIPA's to write from the address on host_add, into
                # the seed's zone; no dnsrecord or dnszone write ever leaves here.
                @($methods | Where-Object { $_ -like 'dns*' }) | Should-BeCollection @('dnszone_show')
                @($methods | Where-Object { $_ -like '*keytab*' -or $_ -like '*enroll*' }) | Should-BeCollection -Count 0
            }
        }
    }
}
