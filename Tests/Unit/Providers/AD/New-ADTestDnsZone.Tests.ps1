#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The seed's own DNS, and the one place this provider could write into a name space
    somebody depends on. What is pinned is where it writes and how it knows what is its own:
    both zones derived from the prefix and the domain, the domain's own zone never named,
    every zone stamped with the seed tag so teardown can prove it, a zone that already
    carries the seed's name without the tag refused rather than adopted, and a domain with
    no DnsServer module reported as a warning rather than a failure.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection

    # A run over every seeded device took seconds a test (#389), so the tests read a copy of the
    # data with the first devices, among them the one at 10.214.10.11 they name. One test still
    # runs over every device: it proves every seeded device gets its records and that nothing
    # reaches the domain's zone.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ADSeedData.ps1')
    $script:FullADDataPath = InModuleScope TestEnvironment { Get-ADTestDataPath }
    $smallDataParameters = @{
        SourcePath = $script:FullADDataPath
        DestinationPath = Join-Path -Path $TestDrive -ChildPath 'ADData'
    }
    $script:SmallADDataPath = Copy-ADTestSeedData @smallDataParameters
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ADDataPath', 'Asked', 'Calls', 'Held', 'ZoneExists', 'Zones'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-ADTestDnsZone' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ DataPath = $script:SmallADDataPath } {
            param($DataPath)
            $script:ADDataPath = $DataPath
            Mock Get-ADTestDataPath { $script:ADDataPath }
            $script:ADConnection = $null
            Mock Write-TestMessage { }
            Mock Write-TestProgress { }
            Mock Import-Module { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }

            $script:Zones = @{}
            $script:Calls = [System.Collections.Generic.List[object]]::new()

            Mock Get-DnsServerZone { if ($script:Zones.ContainsKey([string]$Name)) { [PSCustomObject]@{ ZoneName = $Name } } else { $null } }
            Mock Add-DnsServerPrimaryZone {
                $script:Calls.Add(@{ Method = 'Add-Zone'; Name = $Name; NetworkId = $NetworkId })
                $key = if ($Name) { $Name } else { '214.10.in-addr.arpa' }
                $script:Zones[$key] = $true
            }
            Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = 'DC=zone,CN=MicrosoftDNS'; adminDescription = $null } }
            Mock Set-ADObject { $script:Calls.Add(@{ Method = 'Tag'; Tag = $Replace['adminDescription'] }) }
            Mock Get-DnsServerResourceRecord { $null }
            Mock Add-DnsServerResourceRecordA { $script:Calls.Add(@{ Method = 'A'; Zone = $ZoneName; Name = $Name; Address = $IPv4Address; CreatePtr = [bool]$CreatePtr }) }
            Mock Add-DnsServerResourceRecordCName { $script:Calls.Add(@{ Method = 'CNAME'; Zone = $ZoneName; Name = $Name; Alias = $HostNameAlias }) }
            Mock Add-DnsServerResourceRecordPtr { $script:Calls.Add(@{ Method = 'PTR'; Zone = $ZoneName; Name = $Name; Target = $PtrDomainName }) }
            Mock Add-DnsServerResourceRecord { $script:Calls.Add(@{ Method = 'TXT'; Zone = $ZoneName; Name = $Name }) }
        }
    }

    Context 'Core Functionality' {

        It 'creates the forward zone by name and the reverse zone from the range, and tags both so teardown can prove them' {
            InModuleScope TestEnvironment {
                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestDnsZoneResult'

                $r.DnsAvailable | Should-BeTrue
                $r.ZonesCreated | Should-Be 2
                @($r.Zones.Kind) | Should-BeCollection @('Forward', 'Reverse')

                $zones = @($script:Calls | Where-Object { $_.Method -eq 'Add-Zone' })
                $zones[0].Name | Should-Be 'zz-test-lab.contoso.com'
                # The reverse zone is named by the server from the range, so no name is passed.
                [string]$zones[1].Name | Should-Be ''
                $zones[1].NetworkId | Should-Be '10.214.0.0/16'

                # Both stamped, or teardown could only remove them by name.
                @($script:Calls | Where-Object { $_.Method -eq 'Tag' } | ForEach-Object { $_.Tag }) |
                    Should-BeCollection @('ZZ-TEST-seed', 'ZZ-TEST-seed')
            }
        }

        It 'asks and writes to <Case>' -ForEach @(
            @{ Case = 'the connected server'; Server = 'dc01.contoso.com' }
            @{ Case = 'the local computer when no server is connected'; Server = $null }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Server = $Server } {
                param($Server)
                # The DnsServer cmdlets ask the local computer unless they are told otherwise, which is
                # the right answer on a domain controller and hides a missing name there.
                $script:Asked = [System.Collections.Generic.List[object]]::new()
                foreach ($command in 'Get-DnsServerZone', 'Add-DnsServerPrimaryZone', 'Get-DnsServerResourceRecord',
                    'Add-DnsServerResourceRecordA', 'Add-DnsServerResourceRecordCName',
                    'Add-DnsServerResourceRecordPtr', 'Add-DnsServerResourceRecord') {
                    $body = "`$script:Asked.Add([PSCustomObject]@{ Command = '$command'; Server = `$ComputerName })"
                    Mock $command ([scriptblock]::Create($body))
                }
                $script:ADConnection = if ($Server) { [PSCustomObject]@{ Server = $Server } } else { $null }
                $null = New-ADTestDnsZone -SkipDeviceRecords -Confirm:$false

                @($script:Asked.Command | Sort-Object -Unique) | Should-BeCollection -Count 7
                @($script:Asked | Where-Object { [string]$_.Server -ne [string]$Server }) | Should-BeCollection -Count 0
            }
        }

        It 'writes a record for every seeded device, and only into the two zones it derives' {
            InModuleScope TestEnvironment -Parameters @{ DataPath = $script:FullADDataPath } {
                param($DataPath)
                $script:ADDataPath = $DataPath
                $r = New-ADTestDnsZone -PassThru -Confirm:$false

                # The other tests run over a few devices; this one holds the every-device rule over
                # the whole data, by the same count the 'every addressed device' test reads.
                $devicePath = Join-Path -Path $DataPath -ChildPath 'ADDevices.csv'
                $devices = @(Import-Csv -LiteralPath $devicePath -Encoding UTF8 | Where-Object -Property IPAddress)
                @($r.Errors) | Should-BeCollection -Count 0
                $r.DeviceRecords | Should-Be $devices.Count
                @($script:Calls | Where-Object { $_.Method -eq 'A' -and $_.Name -like 'zz-test-*' }) |
                    Should-BeCollection -Count $devices.Count
                @($script:Calls | Where-Object { $_.Method -eq 'PTR' }) |
                    Should-BeCollection -Count ($devices.Count + 2)
                $touched = @($script:Calls | Where-Object { $_.Zone } | ForEach-Object { $_.Zone } | Sort-Object -Unique)
                $touched | Should-BeCollection @('214.10.in-addr.arpa', 'zz-test-lab.contoso.com')
                $touched | Should-NotContainCollection @('contoso.com')
                (Get-Command New-ADTestDnsZone).Parameters.Keys | Should-NotContainCollection @('ZoneName', 'Domain', 'Force')
            }
        }

        It 'writes an A record with its PTR for every addressed device, and the records that are not a device' {
            InModuleScope TestEnvironment {
                $r = New-ADTestDnsZone -PassThru -Confirm:$false

                # Every device in the seed carries an address, so every one gets a record.
                $devices = @(Import-Csv (Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADDevices.csv') -Encoding UTF8 | Where-Object -Property IPAddress)
                $r.DeviceRecords | Should-Be $devices.Count
                $a = @($script:Calls | Where-Object { $_.Method -eq 'A' -and $_.Name -like 'zz-test-*' })
                $a.Count | Should-Be $devices.Count
                # The reverse record is written by itself, so it only goes into a zone of the seed's.
                @($a | Where-Object { $_.CreatePtr }) | Should-BeCollection -Count 0
                $host10 = $a | Where-Object { $_.Address -eq '10.214.10.11' }
                $pointer = @($script:Calls | Where-Object { $_.Method -eq 'PTR' -and $_.Name -eq '11.10' })
                $pointer | Should-BeCollection -Count 1
                $pointer[0].Target | Should-Be "$($host10.Name).zz-test-lab.contoso.com."
                @($script:Calls | Where-Object { $_.Method -eq 'PTR' }) | Should-BeCollection -Count ($devices.Count + 2)
                $a[0].Name | Should-MatchString '^zz-test-'
                $a[0].Address | Should-MatchString '^10\.214\.'

                # The extra records, with the prefix and the zone substituted into their targets.
                $alias = ($script:Calls | Where-Object { $_.Method -eq 'CNAME' -and $_.Name -eq 'reports' })
                $alias.Alias | Should-Be 'zz-test-sea-sql-001.zz-test-lab.contoso.com.'
                $ghost = ($script:Calls | Where-Object { $_.Method -eq 'PTR' -and $_.Name -eq '251.0' })
                $ghost.Zone | Should-Be '214.10.in-addr.arpa'
                @($script:Calls | Where-Object { $_.Method -eq 'TXT' }).Count | Should-Be 1
                @($script:Calls | Where-Object { ($_.Alias -like '*{*') -or ($_.Target -like '*{*') }) | Should-BeCollection -Count 0
            }
        }

        It 'writes only what is missing on a run over zones it owns' {
            InModuleScope TestEnvironment {
                $script:Zones['zz-test-lab.contoso.com'] = $true
                $script:Zones['214.10.in-addr.arpa'] = $true
                Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = 'DC=zone,CN=MicrosoftDNS'; adminDescription = 'ZZ-TEST-seed' } }
                # Everything is there but: the reverse record of one device, the second address of one
                # name, and the target of one alias, which somebody changed.
                $zone = Get-ADTestSeedZone
                $script:Held = @(Get-ADTestSeedDnsRecord -Zone $zone | ForEach-Object {
                        if ($_.Name -eq '11.10' -or $_.Value -eq '10.214.0.31') { return }
                        $value = if ($_.Name -eq 'files') { 'elsewhere.contoso.com.' } else { $_.Value }
                        [PSCustomObject]@{ Zone = $zone[$_.Kind]; Name = $_.Name; Type = $_.Type; Value = $value }
                    })
                Mock Get-ADTestDnsRecord { $script:Held | Where-Object { $_.Zone -eq $ZoneName } }

                $r = New-ADTestDnsZone -PassThru -Confirm:$false

                $r.ZonesExisting | Should-Be 2
                @($r.Errors) | Should-BeCollection -Count 0
                $written = @($script:Calls | Where-Object { $_.Method -ne 'Tag' })
                $written | Should-BeCollection -Count 2
                $written[0].Method | Should-Be 'PTR'
                $written[0].Name | Should-Be '11.10'
                $written[1].Method | Should-Be 'A'
                $written[1].Address | Should-Be '10.214.0.31'
                Should-Invoke Get-ADTestDnsRecord -Times 2 -Exactly
            }
        }

        It 'counts a zone it already owns as existing rather than creating it again' {
            InModuleScope TestEnvironment {
                Mock Get-DnsServerZone { if ($Name -eq 'zz-test-lab.contoso.com') { [PSCustomObject]@{ ZoneName = $Name } } else { $null } }
                Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = 'DC=zone,CN=MicrosoftDNS'; adminDescription = 'ZZ-TEST-seed' } }

                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false

                $r.ZonesExisting | Should-Be 1
                $r.ZonesCreated | Should-Be 1
                $r.Errors | Should-BeCollection -Count 0
            }
        }

        It 'searches the forest partition under the forest root, not under a child domain' {
            # The three partitions a zone can live in. DomainDnsZones and the legacy container hang
            # off the domain; ForestDnsZones hangs off the forest root, which is a different DN in
            # a child domain. The lookup used to build all three from the domain DN, which was
            # right in every single-domain lab and would have missed every forest-replicated zone
            # in a child domain.
            InModuleScope TestEnvironment {
                Mock Get-ADTestDomain { @{ DNSName = 'child.contoso.com'; DomainDN = 'DC=child,DC=contoso,DC=com'; ForestDN = 'DC=contoso,DC=com' } }
                Mock Get-DnsServerZone { if ($Name -eq 'zz-test-lab.child.contoso.com') { [PSCustomObject]@{ ZoneName = $Name } } else { $null } }
                Mock Get-ADObject {
                    if ($SearchBase -eq 'DC=ForestDnsZones,DC=contoso,DC=com') {
                        [PSCustomObject]@{ DistinguishedName = 'DC=zz-test-lab.child.contoso.com,CN=MicrosoftDNS,DC=ForestDnsZones,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' }
                    }
                }

                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false

                $r.ZonesExisting | Should-Be 1
                $r.Errors | Should-BeCollection -Count 0
                Should-Invoke Get-ADObject -Times 2 -Exactly -ParameterFilter { $SearchBase -eq 'DC=ForestDnsZones,DC=contoso,DC=com' }
                Should-NotInvoke Get-ADObject -ParameterFilter { $SearchBase -eq 'DC=ForestDnsZones,DC=child,DC=contoso,DC=com' }
                Should-Invoke Get-ADObject -Times 2 -Exactly -ParameterFilter { $SearchBase -eq 'DC=DomainDnsZones,DC=child,DC=contoso,DC=com' }
            }
        }

        It 'falls back to the domain DN for the forest partition when the forest is not known' {
            # A helper mocked without ForestDN stands in for a detection that could not ask the
            # directory. The fallback is exact in a single-domain forest and the best available
            # answer otherwise, and it must never leave the partition unsearched.
            InModuleScope TestEnvironment {
                Mock Get-DnsServerZone { if ($Name -eq 'zz-test-lab.contoso.com') { [PSCustomObject]@{ ZoneName = $Name } } else { $null } }
                Mock Get-ADObject { $null }

                $null = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                Should-Invoke Get-ADObject -Times 2 -Exactly -ParameterFilter { $SearchBase -eq 'DC=ForestDnsZones,DC=contoso,DC=com' }
            }
        }

        It 'warns and creates nothing when the DnsServer module is absent' {
            InModuleScope TestEnvironment {
                Mock Import-Module { throw 'The specified module ''DnsServer'' was not loaded.' }

                $r = New-ADTestDnsZone -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue

                $r.DnsAvailable | Should-BeFalse
                $r.ZonesCreated | Should-Be 0
                $r.Errors | Should-BeCollection -Count 0
                @($warnings | Where-Object { $_ -like '*DnsServer module is not available*' }).Count | Should-Be 1
                Should-NotInvoke Add-DnsServerPrimaryZone
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-ADTestDnsZone -WhatIf
                Should-Invoke Get-DnsServerZone -Times 2 -Exactly
                Should-NotInvoke Add-DnsServerPrimaryZone
                Should-NotInvoke Add-DnsServerResourceRecordA
                Should-NotInvoke Set-ADObject
            }
        }

        Context 'A preview' {

            It 'names both zones and every record when there is no zone yet, and only the records that are missing when there is: <Case>' -ForEach @(
                @{ Case = 'no zone'; ZonesThere = $false; ZoneLines = 2 }
                @{ Case = 'zones of the seed'; ZonesThere = $true; ZoneLines = 0 }
            ) {
                # What if lines go to the host itself, which a transcript records and no redirection does.
                $transcriptPath = Join-Path -Path $TestDrive -ChildPath 'dns-preview.txt'
                $case = @{ TranscriptPath = $transcriptPath; ZonesThere = $ZonesThere; ZoneLines = $ZoneLines }
                InModuleScope TestEnvironment -Parameters $case {
                    param($TranscriptPath, $ZonesThere, $ZoneLines)
                    $expected = @(Get-ADTestSeedDnsRecord -Zone (Get-ADTestSeedZone)).Count
                    if ($ZonesThere) {
                        Mock Get-DnsServerZone { [PSCustomObject]@{ ZoneName = $Name } }
                        Mock Get-ADObject {
                            [PSCustomObject]@{ DistinguishedName = 'DC=zone,CN=MicrosoftDNS'; adminDescription = 'ZZ-TEST-seed' }
                        }
                        $held = @(Get-ADTestSeedDnsRecord -Zone (Get-ADTestSeedZone) | Where-Object { $_.Kind -eq 'Forward' })[0]
                        $script:Held = [PSCustomObject]@{ Name = $held.Name; Type = $held.Type; Value = $held.Value }
                        Mock Get-ADTestDnsRecord { if ($ZoneName -notlike '*.arpa') { $script:Held } }
                        $expected--
                    }

                    $null = Start-Transcript -LiteralPath $TranscriptPath -Force
                    try {
                        $result = New-ADTestDnsZone -PassThru -WhatIf
                    } finally {
                        $null = Stop-Transcript
                    }

                    # A transcript breaks a line at the width of the console.
                    $text = [System.IO.File]::ReadAllText($TranscriptPath) -replace '\s+', ' '
                    [regex]::Matches($text, '"Create (forward|reverse) DNS zone"').Count | Should-Be $ZoneLines
                    [regex]::Matches($text, '"Create DNS \w+ record"').Count | Should-Be $expected
                    $result.ZonesCreated | Should-Be 0
                    $result.DeviceRecords | Should-Be 0
                    @($result.Errors).Count | Should-Be 0
                    Should-NotInvoke Add-DnsServerPrimaryZone
                    Should-NotInvoke Add-DnsServerResourceRecordA
                }
            }

            It 'says in a preview already that <Case>, and names no record' -ForEach @(
                @{ Case = 'both zones of the names are somebody else''s'; Foreign = '*'; Failed = 2; ZoneLines = 0 }
                @{ Case = 'the forward zone is somebody else''s'; Foreign = '*lab.*'; Failed = 1; ZoneLines = 1 }
            ) {
                $case = @{
                    TranscriptPath = Join-Path -Path $TestDrive -ChildPath 'dns-foreign.txt'
                    Foreign = $Foreign; Failed = $Failed; ZoneLines = $ZoneLines
                }
                InModuleScope TestEnvironment -Parameters $case {
                    param($TranscriptPath, $Foreign, $Failed, $ZoneLines)
                    $foreignName = $Foreign
                    Mock Get-DnsServerZone { if ($Name -like $foreignName) { [PSCustomObject]@{ ZoneName = $Name } } }
                    Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = 'DC=zone'; adminDescription = 'theirs' } }

                    $null = Start-Transcript -LiteralPath $TranscriptPath -Force
                    try {
                        $output = @(New-ADTestDnsZone -PassThru -WhatIf -ErrorAction Continue 2>&1)
                    } finally {
                        $null = Stop-Transcript
                    }
                    $failures = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })

                    # A transcript breaks a line at the width of the console.
                    $text = [System.IO.File]::ReadAllText($TranscriptPath) -replace '\s+', ' '
                    [regex]::Matches($text, '"Create (forward|reverse) DNS zone"').Count | Should-Be $ZoneLines
                    [regex]::Matches($text, '"Create DNS \w+ record"').Count | Should-Be 0
                    $failures | Should-BeCollection -Count $Failed
                    $failures[0].FullyQualifiedErrorId | Should-BeLikeString 'ADTestDnsZoneNotCreated*'
                    Should-NotInvoke Set-ADObject
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'says a zone could not be looked up, and never that it is somebody else''s, when <Case>' -ForEach @(
            @{ Case = 'the zone exists'; Exists = $true; Created = 0; Message = '*could not be reached*' }
            @{ Case = 'it just created the zone'; Exists = $false; Created = 2; Message = '*was created, but*Remove it by hand*could not be reached*' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Exists = $Exists; Created = $Created; Message = $Message } {
                param($Exists, $Created, $Message)
                $script:ZoneExists = $Exists
                Mock Get-DnsServerZone { if ($script:ZoneExists) { [PSCustomObject]@{ ZoneName = $Name } } }
                Mock Get-ADObject { Write-Error 'The directory could not be reached' -Category ResourceUnavailable }

                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                $r.ZonesCreated | Should-Be $Created
                @($r.Errors) | Should-BeCollection -Count 2
                @($r.Errors -like $Message) | Should-BeCollection -Count 2
                @($r.Errors -like '*cannot prove*') | Should-BeCollection -Count 0
                Should-NotInvoke Set-ADObject
            }
        }

        It 'creates no zone when the server did not say whether it is there, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-DnsServerZone { Write-Error 'The server is busy' -Category ResourceUnavailable }

                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                Should-NotInvoke Add-DnsServerPrimaryZone
                @($received[0].Errors -like '*The server is busy') | Should-BeCollection -Count 2
                $received[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            }
        }

        It 'creates the zones when the server says that they are not there' {
            InModuleScope TestEnvironment {
                Mock Get-DnsServerZone {
                    if (-not $script:Zones.ContainsKey([string]$Name)) {
                        Write-Error "The zone $Name was not found" -Category ObjectNotFound
                        return
                    }
                    [PSCustomObject]@{ ZoneName = $Name }
                }

                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false -ErrorAction Continue

                $r.ZonesCreated | Should-Be 2
                @($r.Errors) | Should-BeCollection @()
            }
        }

        It 'writes nothing into a zone whose records could not be read, and says so' {
            InModuleScope TestEnvironment {
                Mock Get-ADTestDnsRecord -ParameterFilter { $ZoneName -eq '214.10.in-addr.arpa' } { throw 'the server is busy' }
                Mock Get-ADTestDnsRecord -ParameterFilter { $ZoneName -ne '214.10.in-addr.arpa' } { }

                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "*'214.10.in-addr.arpa'*could not be read*the server is busy"
                @($script:Calls | Where-Object { $_.Method -eq 'PTR' }) | Should-BeCollection -Count 0
                @($script:Calls | Where-Object { $_.Method -eq 'CNAME' }) | Should-BeCollection -Count 3
            }
        }

        It 'writes no reverse record when the reverse zone is somebody else''s' {
            InModuleScope TestEnvironment {
                $script:Zones['214.10.in-addr.arpa'] = $true

                $r = New-ADTestDnsZone -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                @($r.Errors) | Should-BeCollection -Count 1
                $r.DeviceRecords | Should-BeGreaterThan 0
                @($script:Calls | Where-Object { $_.Method -eq 'PTR' -or $_.CreatePtr }) | Should-BeCollection -Count 0
            }
        }

        It 'refuses a zone that carries the seed name without the tag, and never modifies it' {
            InModuleScope TestEnvironment {
                Mock Get-DnsServerZone { if ($Name -eq 'zz-test-lab.contoso.com') { [PSCustomObject]@{ ZoneName = $Name } } else { $null } }
                Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = 'DC=zone,CN=MicrosoftDNS'; adminDescription = $null } }

                $r = New-ADTestDnsZone -SkipDeviceRecords -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                @($r.Errors).Count | Should-Be 1
                $r.Errors[0] | Should-MatchString 'adminDescription'
                $r.ZonesCreated | Should-Be 1
                Should-NotInvoke Add-DnsServerPrimaryZone -ParameterFilter { $Name -eq 'zz-test-lab.contoso.com' }
                # Nothing is written into a zone that is not ours.
                @($script:Calls | Where-Object { $_.Zone -eq 'zz-test-lab.contoso.com' }) | Should-BeCollection -Count 0
                # Nor a reverse record: each one names a host in the zone that was refused.
                @($script:Calls | Where-Object { $_.Method -eq 'PTR' }) | Should-BeCollection -Count 0
                $r.ExtraRecords | Should-Be 0
            }
        }

        It 'says a zone was created and has to be removed by hand when it <Case>, under <Preference>' -ForEach @(
            foreach ($preference in 'Stop', 'Continue') {
                @{ Case = 'could not be tagged'; Found = $true; Reason = 'access denied'; Preference = $preference }
                @{ Case = 'was not found to tag'; Found = $false; Reason = '*not found'; Preference = $preference }
            }
        ) {
            $parameters = @{ Found = $Found; Reason = $Reason; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Found, $Reason, $Preference)
                Mock Set-ADObject { throw 'access denied' }
                if (-not $Found) { Mock Get-ADTestDnsZoneObject { } }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    New-ADTestDnsZone -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                if ($Preference -eq 'Stop') {
                    $caught | Should-NotBeNull
                    $received | Should-BeCollection -Count 1
                    $received.Add($caught)
                } else {
                    $received | Should-BeCollection -Count 3
                }
                $received[0].ZonesCreated | Should-Be 2
                @($received[0].Zones) | Should-BeCollection -Count 0
                @($received[0].Errors) | Should-BeCollection -Count 2
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestDnsZoneNotTagged*'
                "$($received[1])" |
                    Should-BeLikeString "*'zz-test-lab.contoso.com': it was created*Remove it by hand: $Reason"
                # Nothing is written into a zone that the next seed will refuse.
                @($script:Calls | Where-Object { $_.Zone }) | Should-BeCollection -Count 0
            }
        }

        It 'points each reverse record at a host in the forward zone' {
            InModuleScope TestEnvironment {
                $null = New-ADTestDnsZone -SkipDeviceRecords -Confirm:$false

                $targets = @($script:Calls | Where-Object { $_.Method -eq 'PTR' } | ForEach-Object { $_.Target })
                $targets | Should-BeCollection -Count 2
                $targets[0] | Should-Be 'zz-test-retired-01.zz-test-lab.contoso.com.'
                $targets[1] | Should-Be 'ghost-01.zz-test-lab.contoso.com.'
            }
        }

        It 'writes the other records and its result before the errors, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            # Under Stop an error written in the loop ended the step at the first refused record:
            # the records after it were not written and the orchestrator got no result (#311).
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Add-DnsServerResourceRecordCName { throw 'record already exists with another type' }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                $errorsSeen = $null
                try {
                    $dnsArgs = @{
                        PassThru = $true
                        Confirm = $false
                        ErrorAction = $Preference
                        ErrorVariable = 'errorsSeen'
                    }
                    # The errors are merged into the output, so the order is read from what arrived
                    # and none of them reaches the console of a run that passes.
                    New-ADTestDnsZone @dnsArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $recordPath = Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADDnsRecords.csv'
                $cnameRows = @(Import-Csv -LiteralPath $recordPath -Encoding UTF8 |
                        Where-Object -Property Type -EQ -Value 'CNAME')
                $written = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $written | Should-BeCollection -Count 1
                $received[0] | Should-Be $written[0]
                @($received[0].Errors) | Should-BeCollection -Count $cnameRows.Count
                @($script:Calls | Where-Object { $_.Method -eq 'TXT' }) | Should-BeCollection -Count 1
                $ghost = $script:Calls | Where-Object { $_.Method -eq 'PTR' -and $_.Name -eq '251.0' }
                $ghost.Zone | Should-Be '214.10.in-addr.arpa'
                # The variable also holds the exceptions the step caught. Under Stop the step's
                # first own error ends the call and reaches the catch, and the rest are not written.
                $seen = @($errorsSeen)
                if ($Preference -eq 'Stop') {
                    $caught | Should-NotBeNull
                    $seen = @($seen) + @($caught)
                    $expected = 1
                } else {
                    $caught | Should-BeNull
                    $expected = $cnameRows.Count
                    # The same records arrived after the result, in the output.
                    $merged = @($received | Select-Object -Skip 1 |
                            Where-Object { $_.FullyQualifiedErrorId -like 'ADTestDnsRecordNotCreated*' })
                    $merged | Should-BeCollection -Count $cnameRows.Count
                }
                $seen = @($seen | Where-Object { $_.FullyQualifiedErrorId -like 'ADTestDnsRecordNotCreated*' })
                $seen | Should-BeCollection -Count $expected
                "$($seen[0])" | Should-BeLikeString '*record already exists with another type'
            }
        }
    }
}
