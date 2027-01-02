#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Every seeded host is a record and never a machine, and the two things that would make it
    otherwise are pinned: the add is forced, so its name is not looked up, and nothing here ever
    touches a keytab. Its address goes into the zones of the seed alone, and only what is not
    there yet. Beyond that: the fully qualified name under the realm's domain, the tag and the
    class in userclass, the list attributes sent as lists, membership one call per host group
    after every host exists, and the managed-by relationship applied only once both hosts exist.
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
            'Calls', 'Records', 'Refused', 'Zones'
        )
    }
}


Describe 'New-FreeIPAHost' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            # The seed's zones, and the records in them, which a test can add to.
            $script:Zones = @('Forward', 'Reverse')
            $script:Records = @()
            Mock Get-FreeIPASeededObject {
                if ($Type -eq 'DnsZones') { $script:Zones | ForEach-Object { [PSCustomObject]@{ zonekind = $_ } } }
                if ($Type -eq 'DnsRecords') { $script:Records }
            }
            $script:Refused = @()
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            # The batch carries what were single calls; the shim records each command as one so
            # the assertions below stay about the commands, and answers each with its own entry.
            Mock Invoke-FreeIPABatch {
                foreach ($c in @($Command)) {
                    $script:Calls.Add(@{ Method = $c.Method; Arguments = @($c.Arguments); Options = $c.Options; IgnoreError = @($c.IgnoreError) })
                    if ($c.Method -in $script:Refused) {
                        [PSCustomObject]@{ Command = $c; Success = $false; ErrorMessage = 'the realm said no' }
                        continue
                    }
                    [PSCustomObject]@{ Command = $c; Success = $true; Ignored = $false; Result = [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @($c.Arguments[0]) } }; ErrorName = $null; ErrorMessage = $null }
                }
            }
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like '*_add_member' -or $Method -eq 'host_add_managedby') { return [PSCustomObject]@{ completed = 1; failed = $null } }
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
                # The zones and their records are read once for all hosts, and the address goes to
                # FreeIPA for it to write the A and PTR records; the host with no address gets none.
                foreach ($listed in 'DnsZones', 'DnsRecords') {
                    Should-Invoke Get-FreeIPASeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq $listed }
                }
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

        It 'does not say that a manager without the tag is missing' {
            InModuleScope TestEnvironment {
                # The listing that proves the hosts is the real one. The realm filters on the tag, so the
                # manager that lost it is not in the answer.
                $listing = (Get-Command -Name Get-FreeIPASeededObject -CommandType Function).ScriptBlock
                Mock Get-FreeIPASeededObject -ParameterFilter { $Type -eq 'Hosts' } -MockWith {
                    & $listing @PesterBoundParameters
                }
                Mock Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'host_find' } -MockWith {
                    $script:Calls.Add(@{ Method = $Method; Arguments = @(); Options = $Options })
                    [PSCustomObject]@{ fqdn = @('zz-test-web01.zz-test-lab.ipa.example.com') } |
                        Where-Object { -not $Options.ContainsKey('userclass') }
                }

                $runArgs = @{ HostName = 'db01'; PassThru = $true; Confirm = $false }
                $r = New-FreeIPAHost @runArgs -WarningAction SilentlyContinue

                @($script:Calls | Where-Object { $_.Method -eq 'host_find' }) | Should-BeCollection -Count 1
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString ("Host 'zz-test-db01.*' is managed by 'web01', which does " +
                    'not exist, or is not one the seed may use. Left unmanaged.')
            }
        }

        It 'names in the result the host groups that took the host, and the address it was given' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest -ParameterFilter { $Arguments[0] -eq 'zz-test-db-servers' } -MockWith {
                    $pairs = @(, @('zz-test-db01.zz-test-lab.ipa.example.com', 'refused'))
                    [PSCustomObject]@{
                        completed = 0
                        failed = [PSCustomObject]@{ member = [PSCustomObject]@{ host = $pairs } }
                    }
                }

                $runArgs = @{ HostName = 'web01', 'db01'; PassThru = $true; Confirm = $false }
                $output = @(New-FreeIPAHost @runArgs -ErrorAction Continue 2>&1)
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                $r.Errors | Should-BeCollection -Count 1
                $web = @($r.Hosts | Where-Object { $_.Key -eq 'web01' })
                $web.Hostgroups | Should-BeCollection @('web-servers')
                $web.IPAddress | Should-Be '10.213.0.11'
                $database = $r.Hosts | Where-Object { $_.Key -eq 'db01' }
                @($database.Hostgroups) | Should-BeCollection -Count 0
            }
        }

        It 'names neither host groups nor an address that the host did not get' {
            InModuleScope TestEnvironment {
                $script:Zones = @('Reverse')
                $runArgs = @{ HostName = 'web01'; SkipHostgroups = $true; PassThru = $true; Confirm = $false }

                $r = New-FreeIPAHost @runArgs -WarningAction SilentlyContinue

                $r.Hosts | Should-BeCollection -Count 1
                @($r.Hosts[0].Hostgroups) | Should-BeCollection -Count 0
                $r.Hosts[0].IPAddress | Should-BeNull
            }
        }

        It 'creates the hosts without addresses, with one warning, when the seed zone is not there' {
            InModuleScope TestEnvironment {
                $script:Zones = @('Reverse')
                $r = New-FreeIPAHost -HostName web01, db01 -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue
                $r.CreatedHosts | Should-Be 2
                @($script:Calls | Where-Object { $_.Method -eq 'host_add' -and $_.Options.ContainsKey('ip_address') }).Count | Should-Be 0
                @($warnings | Where-Object { $_ -like '*without addresses*' }).Count | Should-Be 1
                # A seed can skip DNS, and a zone that was refused is in the Errors of the DNS step.
                $r.Errors | Should-BeCollection -Count 0
            }
        }

        It 'sends the address without a reverse record when the reverse zone is not the one of the seed' {
            InModuleScope TestEnvironment {
                $script:Zones = @('Forward')

                $r = New-FreeIPAHost -HostName web01 -PassThru -Confirm:$false

                $r.CreatedHosts | Should-Be 1
                $add = @($script:Calls | Where-Object { $_.Method -eq 'host_add' })
                $add | Should-BeCollection -Count 1
                $add[0].Options['ip_address'] | Should-Be '10.213.0.11'
                $add[0].Options['no_reverse'] | Should-BeTrue
                @($script:Calls | Where-Object { $_.Method -like 'dns*' }) | Should-BeCollection -Count 0
            }
        }

        It 'puts back a host when <Case>' -ForEach @(
            @{ Case = 'both of its records outlived it'
                Forward = '10.213.0.11'; Reverse = 'zz-test-web01.zz-test-lab.ipa.example.com.'
                Address = $null; NoReverse = $false; Pointer = 0
            }
            @{ Case = 'only its address record did'
                Forward = '10.213.0.11'; Reverse = $null; Address = $null; NoReverse = $false; Pointer = 1
            }
            @{ Case = 'only its reverse record did'
                Forward = $null; Reverse = 'zz-test-web01.zz-test-lab.ipa.example.com.'
                Address = '10.213.0.11'; NoReverse = $true; Pointer = 0
            }
        ) {
            # The realm refuses ip_address, and the host with it, when a record already holds the address.
            $values = @{
                Forward = $Forward; Reverse = $Reverse; Address = $Address
                NoReverse = $NoReverse; Pointer = $Pointer
            }
            InModuleScope TestEnvironment -Parameters $values {
                param($Forward, $Reverse, $Address, $NoReverse, $Pointer)
                $script:Records = @(
                    if ($Forward) {
                        [PSCustomObject]@{
                            zonename = 'zz-test-lab.ipa.example.com.'; arecord = @($Forward)
                            idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-web01' })
                        }
                    }
                    if ($Reverse) {
                        [PSCustomObject]@{
                            zonename = '213.10.in-addr.arpa.'; ptrrecord = @($Reverse)
                            idnsname = @([PSCustomObject]@{ __dns_name__ = '11.0' })
                        }
                    }
                )

                $r = New-FreeIPAHost -HostName web01 -PassThru -Confirm:$false

                $r.CreatedHosts | Should-Be 1
                $r.Errors | Should-BeCollection -Count 0
                $add = @($script:Calls | Where-Object { $_.Method -eq 'host_add' })
                $add | Should-BeCollection -Count 1
                $add[0].Options['ip_address'] | Should-Be $Address
                $add[0].Options.ContainsKey('no_reverse') | Should-Be $NoReverse
                $pointers = @($script:Calls | Where-Object { $_.Method -like 'dnsrecord*' })
                $pointers | Should-BeCollection -Count $Pointer
                foreach ($written in $pointers) {
                    $written.Method | Should-Be 'dnsrecord_add'
                    $written.Arguments | Should-BeCollection @('213.10.in-addr.arpa.', '11.0')
                    $written.Options.ptrrecord |
                        Should-BeCollection @('zz-test-web01.zz-test-lab.ipa.example.com.')
                }
            }
        }

        It 'modifies a host that exists without forcing, and names the address it <Has>' -ForEach @(
            @{ Has = 'has'; Held = @('10.213.0.11'); Zones = @('Forward', 'Reverse'); Address = '10.213.0.11' }
            @{
                Has = 'was given by hand'; Held = @('10.213.9.9'); Zones = @('Forward', 'Reverse')
                Address = '10.213.9.9'
            }
            @{ Has = 'does not have'; Held = @(); Zones = @('Forward', 'Reverse'); Address = $null }
            @{ Has = 'cannot have without the zone'; Held = @(); Zones = @('Reverse'); Address = $null }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Held = $Held; Zones = $Zones; Address = $Address } {
                param($Held, $Zones, $Address)
                $script:Zones = $Zones
                $script:Records = @(
                    [PSCustomObject]@{
                        zonename = '213.10.in-addr.arpa.'
                        ptrrecord = @('zz-test-web01.zz-test-lab.ipa.example.com.')
                        idnsname = @([PSCustomObject]@{ __dns_name__ = '11.0' })
                    }
                    foreach ($value in $Held) {
                        [PSCustomObject]@{
                            zonename = 'zz-test-lab.ipa.example.com.'; arecord = @($value)
                            idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-web01' })
                        }
                    }
                )
                Mock Get-FreeIPASeededObject -ParameterFilter { $Type -eq 'Hosts' } {
                    [PSCustomObject]@{
                        fqdn = @('zz-test-web01.zz-test-lab.ipa.example.com')
                        userclass = @('ZZ-TEST-seed', 'server')
                    }
                }
                $r = New-FreeIPAHost -HostName web01 -PassThru -Confirm:$false -WarningVariable warnings
                $r.UpdatedHosts | Should-Be 1
                $r.Hosts[0].IPAddress | Should-Be $Address
                $r.Errors | Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 0
                $changes = @($script:Calls | Where-Object { $_.Method -eq 'host_mod' })
                $changes | Should-BeCollection -Count 1
                $changes[0].IgnoreError | Should-ContainCollection 'EmptyModlist'
                # An address is given to a new host alone.
                $changes[0].Options.Keys | Should-NotContainCollection @('force')
                $changes[0].Options.Keys | Should-NotContainCollection @('ip_address')
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'host_add' }
            }
        }

        It 'writes <Count> reverse record(s) for a host that exists with the address <Held>' -ForEach @(
            @{ Held = '10.213.0.11'; Count = 1 }
            # Changed by hand, so which of the two is wrong is not known.
            @{ Held = '10.213.9.9'; Count = 0 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Held = $Held; Count = $Count } {
                param($Held, $Count)
                $script:Records = @([PSCustomObject]@{
                        zonename = 'zz-test-lab.ipa.example.com.'; arecord = @($Held)
                        idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-web01' })
                    })
                Mock Get-FreeIPASeededObject -ParameterFilter { $Type -eq 'Hosts' } {
                    [PSCustomObject]@{
                        fqdn = @('zz-test-web01.zz-test-lab.ipa.example.com')
                        userclass = @('ZZ-TEST-seed', 'server')
                    }
                }

                $r = New-FreeIPAHost -HostName web01 -PassThru -Confirm:$false

                $r.UpdatedHosts | Should-Be 1
                $r.Errors | Should-BeCollection -Count 0
                $pointers = @($script:Calls | Where-Object { $_.Method -like 'dnsrecord*' })
                $pointers | Should-BeCollection -Count $Count
                foreach ($written in $pointers) {
                    $written.Method | Should-Be 'dnsrecord_add'
                    $written.Arguments | Should-BeCollection @('213.10.in-addr.arpa.', '11.0')
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAHost -Tier Core -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
                Should-NotInvoke Invoke-FreeIPABatch
                Should-NotInvoke Get-FreeIPASeededObject -ParameterFilter { $Type -like 'Dns*' }
            }
        }

        It 'writes no DNS itself on a new seed, and never touches a keytab through any method it calls' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAHost -Tier Core -Confirm:$false
                $methods = @($script:Calls | ForEach-Object { $_.Method } | Sort-Object -Unique)
                # The A and PTR records of a new host are FreeIPA's to write from the address on
                # host_add, into the seed's zones. Only a record that is missing beside one that
                # outlived its host is written from here.
                @($methods | Where-Object { $_ -like 'dns*' }) | Should-BeCollection -Count 0
                @($methods | Where-Object { $_ -like '*keytab*' -or $_ -like '*enroll*' }) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'does not create a host whose record holds another address, and creates the others' {
            InModuleScope TestEnvironment {
                $script:Records = @([PSCustomObject]@{
                        zonename = 'zz-test-lab.ipa.example.com.'; arecord = @('10.213.9.9')
                        idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-web01' })
                    })
                $createArgs = @{ HostName = 'web01', 'bastion01'; PassThru = $true; Confirm = $false }

                $output = @(New-FreeIPAHost @createArgs -ErrorAction Continue 2>&1)
                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                $errors | Should-BeCollection -Count 1
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "*'zz-test-web01.*already gives it the address 10.213.9.9*"
                $r.CreatedHosts | Should-Be 1
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'host_add' })
                $adds.Arguments | Should-BeCollection @('zz-test-bastion01.zz-test-lab.ipa.example.com')
            }
        }

        It 'reports a reverse record that the realm refuses, and keeps the host' {
            InModuleScope TestEnvironment {
                $script:Refused = @('dnsrecord_add')
                $script:Records = @([PSCustomObject]@{
                        zonename = 'zz-test-lab.ipa.example.com.'; arecord = @('10.213.0.11')
                        idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-web01' })
                    })

                $output = @(New-FreeIPAHost -HostName web01 -PassThru -Confirm:$false -ErrorAction Continue 2>&1)
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                $output | Should-BeCollection -Count 2
                $r.CreatedHosts | Should-Be 1
                $r.Errors[0] | Should-BeLikeString "Could not create the reverse record of 'zz-test-web01.*said no"
            }
        }

        It 'writes no reverse record for a host that the realm refused' {
            InModuleScope TestEnvironment {
                $script:Refused = @('host_add')
                $script:Records = @([PSCustomObject]@{
                        zonename = 'zz-test-lab.ipa.example.com.'; arecord = @('10.213.0.11')
                        idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-web01' })
                    })

                $null = New-FreeIPAHost -HostName web01 -Confirm:$false -ErrorAction Continue 2>&1

                @($script:Calls | ForEach-Object { $_.Method }) | Should-BeCollection @('host_add')
            }
        }

        It 'creates nothing when the records of the seed cannot be read' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject -ParameterFilter { $Type -eq 'DnsRecords' } {
                    throw 'the realm said no'
                }

                { New-FreeIPAHost -HostName web01 -Confirm:$false } | Should-Throw -ExceptionMessage '*said no*'

                $script:Calls | Should-BeCollection -Count 0
            }
        }
    }
}
