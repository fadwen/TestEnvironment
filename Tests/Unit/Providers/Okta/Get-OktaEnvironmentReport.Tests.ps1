#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The report is the module's own account of what it built, so the defect that matters is not
    a crash - it is the report confidently omitting something that exists. That happened: six
    object types were added and the report kept reporting the original five, which reads as
    authoritative and is worse than not mentioning them.

    So the tests here are mostly completeness assertions, driven off the module's own data files
    rather than a hardcoded list, so that adding a seventh object type without reporting it
    fails here instead of misleading somebody later.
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

    $script:Scratch = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "okta-report-$([Guid]::NewGuid())"
    New-Item -ItemType Directory -Path $script:Scratch -Force | Out-Null

    # Inside InModuleScope, $script: is the MODULE's scope, not this file's, so the path has to
    # be pushed across explicitly or it reads as $null.
    InModuleScope TestEnvironment -Parameters @{ ScratchPath = $script:Scratch } {
        param($ScratchPath)
        $script:Scratch = $ScratchPath
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Foreign', 'hostLines', 'Scratch'
        )
    }

    Remove-Item -Path $script:Scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Get-OktaEnvironmentReport' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            # The console lines are not what these tests read, and they bury a failure in the log.
            Mock Write-TestInformation { }
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'; SeedMarker = '[seed:OKTALAB]'
                    ActiveUserLimit = 10; AuthType = 'ApiToken'
                }
            }
            Mock Get-OktaUserHeadroom {
                [PSCustomObject]@{ Limit = 10; InUse = 10; Available = 0; SeededInUse = 8
                    AvailableForSeed = 8; ExistingLogins = @()
                }
            }
            Mock Get-OktaSeededUser {
                @([PSCustomObject]@{
                        id = 'u1'; status = 'ACTIVE'
                        profile = [PSCustomObject]@{ login = 'a@oktalab.example.com'; displayName = 'A' }
                    })
            }
            Mock Get-OktaSeededGroup {
                @([PSCustomObject]@{
                        id = 'g1'; profile = [PSCustomObject]@{ name = 'OKTALAB-All Employees'; description = 'x' }
                    })
            }
            Mock Get-OktaSeededApp {
                @([PSCustomObject]@{ id = 'a1'; label = 'OKTALAB-Intranet Portal'
                        status = 'ACTIVE'; signOnMode = 'BOOKMARK'
                    })
            }

            Mock Invoke-OktaRequest {
                switch -Regex ($Path) {
                    '/api/v1/groups/rules$' {
                        return @([PSCustomObject]@{
                                id = 'r1'; name = 'OKTALAB-Rule-Contractors'; status = 'ACTIVE'
                                conditions = @{ expression = @{ value = 'x' } }
                                actions = @{ assignUserToGroups = @{ groupIds = @('g1') } }
                            })
                    }
                    '/api/v1/meta/types/user$' {
                        return @(
                            [PSCustomObject]@{ id = 't0'; name = 'user'; displayName = 'User'; default = $true }
                            [PSCustomObject]@{ id = 't1'; name = 'oktalabContractor'
                                displayName = 'OKTALAB-Lab Contractor'; default = $false
                                description = 'A second user type. [seed:OKTALAB]'
                                _links = @{ schema = @{
                                        href = 'https://trial-1.okta.com/api/v1/meta/schemas/user/osc1'
                                    }
                                }
                            }
                        )
                    }
                    '/api/v1/meta/schemas/user/linkedObjects$' {
                        # One the seed made and one of the org's own.
                        return @(
                            [PSCustomObject]@{
                                primary = @{ name = 'oktalabLabMentor'; description = 'Mentor [seed:OKTALAB]' }
                                associated = @{ name = 'oktalabLabMentee'; description = 'Mentee [seed:OKTALAB]' }
                            }
                            [PSCustomObject]@{
                                primary = @{ name = 'manager'; description = 'Manager' }
                                associated = @{ name = 'subordinate'; description = 'Subordinate' }
                            }
                        )
                    }
                    '/api/v1/meta/schemas/user/' {
                        return [PSCustomObject]@{ definitions = @{ custom = @{
                                    properties = [PSCustomObject]@{
                                        labSeedTag = [PSCustomObject]@{ title = 'Lab Seed Tag'; type = 'string' }
                                    }
                                }
                            }
                        }
                    }
                    '/api/v1/zones$' {
                        return @([PSCustomObject]@{
                                id = 'z1'; name = 'OKTALAB-Corporate-Egress'; usage = 'POLICY'; status = 'ACTIVE'
                                gateways = @(@{ value = '198.51.100.0/24' }, @{ value = '203.0.113.0/24' })
                            })
                    }
                    '/api/v1/policies$' {
                        return @([PSCustomObject]@{
                                id = 'p1'; name = 'OKTALAB-Admin-Session'; type = $Query.type
                                status = 'ACTIVE'; priority = 1; description = 'x [seed:OKTALAB]'
                            })
                    }
                    '/api/v1/trustedOrigins$' {
                        return @([PSCustomObject]@{
                                id = 'o1'; name = 'OKTALAB-Lab-Portal'; origin = 'https://portal.example.com'
                                scopes = @(@{ type = 'CORS' })
                            })
                    }
                    '/api/v1/eventHooks$' {
                        return @([PSCustomObject]@{
                                id = 'h1'; name = 'OKTALAB-Lifecycle-Watcher'; status = 'ACTIVE'
                                events = @{ items = @('user.lifecycle.create') }
                                channel = @{ config = @{ uri = 'https://example.com/oktalab/lifecycle' } }
                            })
                    }
                    '/groups$' { return @() }
                    '/users$' { return @() }
                }
                return @()
            }
        }
    }

    Context 'Core Functionality' {

        It 'reports every object type the module creates' {
            # Driven off the Data folder rather than a hardcoded list, so a seventh CSV added
            # without a matching report section fails here.
            InModuleScope TestEnvironment {
                $r = Get-OktaEnvironmentReport -PassThru
                $r | Should-HaveType 'OktaEnvironmentReport'
                @($r.Users)[0] | Should-HaveType 'OktaReportUser'
                @($r.Groups)[0] | Should-HaveType 'OktaReportGroup'
                @($r.GroupRules)[0] | Should-HaveType 'OktaReportGroupRule'
                @($r.CustomAttributes)[0] | Should-HaveType 'OktaReportCustomAttribute'
                @($r.Apps)[0] | Should-HaveType 'OktaReportApp'
                @($r.UserTypes)[0] | Should-HaveType 'OktaReportUserType'
                @($r.NetworkZones)[0] | Should-HaveType 'OktaReportNetworkZone'
                @($r.Policies)[0] | Should-HaveType 'OktaReportPolicy'
                @($r.TrustedOrigins)[0] | Should-HaveType 'OktaReportTrustedOrigin'
                @($r.EventHooks)[0] | Should-HaveType 'OktaReportEventHook'
                @($r.LinkedObjects)[0] | Should-HaveType 'OktaReportLinkedObject'

                $expected = @{
                    'OktaUsers.csv' = 'Users'
                    'OktaGroups.csv' = 'Groups'
                    'OktaGroupRules.csv' = 'GroupRules'
                    'OktaApps.csv' = 'Apps'
                    'OktaProfileAttributes.csv' = 'CustomAttributes'
                    'OktaUserTypes.csv' = 'UserTypes'
                    'OktaNetworkZones.csv' = 'NetworkZones'
                    'OktaPolicies.csv' = 'Policies'
                    'OktaTrustedOrigins.csv' = 'TrustedOrigins'
                    'OktaEventHooks.csv' = 'EventHooks'
                    'OktaLinkedObjects.csv' = 'LinkedObjects'
                }

                $csvs = @(Get-ChildItem -Path (Get-OktaDataPath) -Filter *.csv | ForEach-Object { $_.Name })
                $unmapped = @($csvs | Where-Object { -not $expected.ContainsKey($_) })
                @($unmapped).Count | Should-Be 0

                $missing = @($expected.Values | Where-Object { -not $r.PSObject.Properties[$_] })
                @($missing).Count | Should-Be 0
            }
        }

        It 'reads every user type schema, not only the default' {
            # Reading only the default schema is the exact mistake the second user type exists to
            # expose, so the report itself must not make it.
            InModuleScope TestEnvironment {
                $r = Get-OktaEnvironmentReport -PassThru

                @($r.CustomAttributes.UserType | Sort-Object -Unique) |
                    Should-BeCollection @('oktalabContractor', 'user')
            }
        }

        It 'lists the linked object definitions the seed made and not the org''s own' {
            # The same proof teardown uses, so the report names exactly what teardown would remove.
            InModuleScope TestEnvironment {
                $r = Get-OktaEnvironmentReport -PassThru

                $r.LinkedObjects | Should-BeCollection -Count 1
                $r.LinkedObjects[0].Primary | Should-Be 'oktalabLabMentor'
            }
        }

        It 'leaves out of <Section> an object with the name and not the proof, and warns' -ForEach @(
            @{ Section = 'EventHooks'; Listing = '/api/v1/eventHooks'; Name = 'OKTALAB-Group-Watcher' }
            @{ Section = 'TrustedOrigins'; Listing = '/api/v1/trustedOrigins'; Name = 'OKTALAB-Lab-Portal' }
            @{ Section = 'NetworkZones'; Listing = '/api/v1/zones'; Name = 'OKTALAB-Suspect-Range' }
            @{ Section = 'GroupRules'; Listing = '/api/v1/groups/rules'; Name = 'OKTALAB-Rule-Engineering' }
            @{ Section = 'UserTypes'; Listing = '/api/v1/meta/types/user'; Name = 'oktalabContractor' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Section = $Section; Listing = $Listing; Name = $Name } {
                param($Section, $Listing, $Name)
                $script:Foreign = @{ Listing = $Listing; Name = $Name }
                Mock Invoke-OktaRequest {
                    if ($Path -eq $script:Foreign.Listing) {
                        return [PSCustomObject]@{ id = 'x'; name = $script:Foreign.Name }
                    }
                    return @()
                }

                $output = @(Get-OktaEnvironmentReport -PassThru 3>&1)
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $report = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                @($report.$Section) | Should-BeCollection -Count 0
                @($warnings | Where-Object { $_.Message -like "*'$Name'*left alone*" }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'leaves out a linked object with the name and not the proof, and warns' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Path -eq '/api/v1/meta/schemas/user/linkedObjects') {
                        return [PSCustomObject]@{
                            primary = @{ name = 'oktalabLabMentor'; description = 'Edited' }
                            associated = @{ name = 'oktalabLabMentee'; description = 'Edited' }
                        }
                    }
                    return @()
                }

                $output = @(Get-OktaEnvironmentReport -PassThru 3>&1)
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $report = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                @($report.LinkedObjects) | Should-BeCollection -Count 0
                @($warnings | Where-Object { $_.Message -like "*linked object 'oktalabLabMentor'*left alone*" }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'asks for a warning about a group and an app that it cannot prove' {
            # Both listings leave such an object out, so without the warning nothing says that it is there.
            InModuleScope TestEnvironment {
                $null = Get-OktaEnvironmentReport -PassThru -WarningAction SilentlyContinue

                Should-Invoke Get-OktaSeededGroup -Times 1 -Exactly -ParameterFilter { $WarnUnproven }
                Should-Invoke Get-OktaSeededApp -Times 1 -Exactly -ParameterFilter { $WarnUnproven }
            }
        }

        It 'queries policies per type, since there is no all-policies listing' {
            InModuleScope TestEnvironment {
                $null = Get-OktaEnvironmentReport -PassThru

                foreach ($policyType in @('OKTA_SIGN_ON', 'PASSWORD')) {
                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/api/v1/policies' -and $Query.type -eq $policyType
                    }
                }
            }
        }

        It 'includes the service app in the app listing' {
            InModuleScope TestEnvironment {
                $null = Get-OktaEnvironmentReport -PassThru
                Should-Invoke Get-OktaSeededApp -Times 1 -Exactly -ParameterFilter { $IncludeServiceApp }
            }
        }

        It 'counts a section holding one item as one in the console headings' {
            # The mocks return one user, one group, one rule and one app. A section built by a bare
            # foreach holds a lone object then, whose Count is empty on Windows PowerShell 5.1 and
            # printed "Groups ():", so this test fails there when a section is not an array.
            InModuleScope TestEnvironment {
                $script:hostLines = [System.Collections.Generic.List[string]]::new()
                Mock Write-TestInformation { $script:hostLines.Add([string]$MessageData) }

                $null = Get-OktaEnvironmentReport -OutputFormat Console
                $console = $script:hostLines -join "`n"

                $headings = @(
                    'Seeded users (1):'
                    'Groups (1):'
                    'Group rules (1):'
                    'Custom attributes (2 across all schemas):'
                    'Apps (1):'
                )
                $missing = @($headings | Where-Object { -not $console.Contains($_) })

                $missing | Should-BeCollection @()
            }
        }

        It 'writes JSON that parses back with every section' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'r.json'
                $null = Get-OktaEnvironmentReport -OutputFormat JSON -OutputPath $path

                $parsed = Get-Content -Path $path -Raw -Encoding UTF8 | ConvertFrom-Json
                $parsed.Licence.ActiveUserLimit | Should-Be 10
                @($parsed.NetworkZones).Count | Should-Be 1
                @($parsed.EventHooks).Count | Should-Be 1
            }
        }

        It 'writes one CSV per object type, creating the directory if it is missing' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'csv-out'

                $null = Get-OktaEnvironmentReport -OutputFormat CSV -OutputPath $path

                # One file per section, named by the section, as the shared writer does for every
                # provider. The export used to stop at six of the eleven.
                $expected = @((Get-OktaEnvironmentReport -PassThru).Sections | ForEach-Object { "OktaLab$_.csv" } | Sort-Object)
                $expected.Count | Should-Be 11
                @(Get-ChildItem -Path $path -Filter *.csv).Name | Sort-Object | Should-BeCollection $expected
            }
        }

        It 'writes CSV as UTF-8, so the accented names survive the export' {
            # Not incidental. Export-Csv defaults to ASCII on Windows PowerShell, and the seeded
            # directory is full of names that do not survive it - the export would succeed and
            # quietly produce mojibake, which is the failure mode the accented users exist to catch.
            InModuleScope TestEnvironment {
                Mock Get-OktaSeededUser {
                    @([PSCustomObject]@{
                            id = 'u1'; status = 'ACTIVE'
                            profile = [PSCustomObject]@{
                                login = 'zmueller@oktalab.example.com'; displayName = 'Zoé Müller'
                            }
                        })
                }

                $path = Join-Path -Path $script:Scratch -ChildPath 'csv-utf8'
                $null = Get-OktaEnvironmentReport -OutputFormat CSV -OutputPath $path

                $users = Import-Csv -Path (Join-Path -Path $path -ChildPath 'OktaLabUsers.csv') -Encoding UTF8
                @($users.Name) | Should-ContainCollection 'Zoé Müller'
            }
        }

        It 'flattens multi-valued columns rather than writing a type name' {
            # A joined list is the whole reason these columns are projected. Left alone they
            # export as "System.Object[]", which looks like data and is not.
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'csv-flat'
                $null = Get-OktaEnvironmentReport -OutputFormat CSV -OutputPath $path

                $groups = Import-Csv -Path (Join-Path -Path $path -ChildPath 'OktaLabGroups.csv') -Encoding UTF8
                @($groups.Members | Where-Object { $_ -like '*System.Object*' }) |
                    Should-BeCollection -Count 0
            }
        }

        It 'writes an HTML report with a section for every object type' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'r.html'
                $null = Get-OktaEnvironmentReport -OutputFormat HTML -OutputPath $path

                $html = Get-Content -Path $path -Raw -Encoding UTF8
                # Headed by section name and count, the same as every provider's page.
                foreach ($section in @('Users', 'Groups', 'GroupRules', 'UserTypes',
                        'CustomAttributes', 'NetworkZones', 'Policies', 'TrustedOrigins',
                        'EventHooks', 'LinkedObjects', 'Apps')) {
                    $html | Should-MatchString ([regex]::Escape("<h2>$section (") + '\d+\)</h2>')
                }
            }
        }

        It 'marks an exhausted user licence in the HTML rather than just printing it' {
            # The tenant cap is the constraint the whole module is shaped around, so a report that
            # states it in the same voice as everything else buries the one number that blocks a
            # re-seed. The mocked headroom here has nothing free.
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $script:Scratch -ChildPath 'r-warn.html'
                $null = Get-OktaEnvironmentReport -OutputFormat HTML -OutputPath $path

                $html = Get-Content -Path $path -Raw -Encoding UTF8
                $html | Should-MatchString 'class="warn"'
                $html | Should-MatchString 'Active users: 10 of 10'
            }
        }
    }

    Context 'Error Handling' {

        It 'requires an output path for every format except Console' {
            InModuleScope TestEnvironment {
                foreach ($format in @('JSON', 'HTML', 'CSV')) {
                    { Get-OktaEnvironmentReport -OutputFormat $format } |
                        Should-Throw -ExceptionMessage '*OutputPath is required*'
                }
            }
        }

        It 'survives an app or group whose members cannot be read' {
            # A 403 or a rate limit on one object's membership should cost you that object's counts,
            # not the entire report. The group read originally had no handler at all, so a single
            # 403 there took the whole thing down.
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Path -like '*/users' -or $Path -like '*/groups') { throw 'HTTP 403' }
                    return @()
                }

                $script:hostLines = [System.Collections.Generic.List[string]]::new()
                Mock Write-TestInformation { $script:hostLines.Add([string]$MessageData) }

                $r = Get-OktaEnvironmentReport -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                # Unknown, and never the zero that an empty group or app has.
                @($r.Groups) | Should-BeCollection -Count 1
                $null -eq $r.Groups[0].MemberCount | Should-BeTrue
                $null -eq $r.Groups[0].Members | Should-BeTrue
                @($r.Groups[0].Unread) | Should-BeCollection @('MemberCount', 'Members')
                @($r.Apps) | Should-BeCollection -Count 1
                foreach ($name in 'GroupCount', 'UserCount', 'DirectUsers') {
                    $null -eq $r.Apps[0].$name | Should-BeTrue
                }
                @($r.Apps[0].Unread) | Should-BeCollection @('GroupCount', 'UserCount', 'DirectUsers')
                @($warnings) | Should-BeCollection -Count 3
                @($warnings | Where-Object { "$_" -like '*out of 1*reported as unknown*HTTP 403' }) |
                    Should-BeCollection -Count 3
                $console = $script:hostLines -join "`n"
                $console | Should-MatchString 'OKTALAB-All Employees +unknown'
                $console | Should-MatchString 'OKTALAB-Intranet Portal +BOOKMARK +unknown +unknown'
            }
        }

        It 'keeps the users of an app when only its groups cannot be read' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw 'HTTP 429' } -ParameterFilter { $Path -like '*/apps/a1/groups' }
                Mock Invoke-OktaRequest {
                    [PSCustomObject]@{ scope = 'USER'; credentials = @{ userName = 'a@oktalab.example.com' } }
                } -ParameterFilter { $Path -like '*/apps/a1/users' }

                $r = Get-OktaEnvironmentReport -PassThru -WarningAction SilentlyContinue

                $null -eq $r.Apps[0].GroupCount | Should-BeTrue
                $r.Apps[0].UserCount | Should-Be 1
                @($r.Apps[0].DirectUsers) | Should-BeCollection @('a@oktalab.example.com')
                @($r.Apps[0].Unread) | Should-BeCollection @('GroupCount')
            }
        }

        It 'names the user type whose schema cannot be read, and gives the attributes no count' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { throw 'HTTP 429' } -ParameterFilter { $Path -like '*/schemas/user/osc1' }
                $script:hostLines = [System.Collections.Generic.List[string]]::new()
                Mock Write-TestInformation { $script:hostLines.Add([string]$MessageData) }

                $r = Get-OktaEnvironmentReport -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                $null -eq $r.Counts.CustomAttributes | Should-BeTrue
                @($r.CustomAttributes.UserType) | Should-BeCollection @('user', 'oktalabContractor')
                @($r.CustomAttributes[0].Unread) | Should-BeCollection -Count 0
                $null -eq $r.CustomAttributes[1].Name | Should-BeTrue
                @($r.CustomAttributes[1].Unread) | Should-BeCollection @('Name', 'Title', 'Type')
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '*schema of 1 out of 2 user type(s)*HTTP 429'
                $console = $script:hostLines -join "`n"
                $console | Should-MatchString 'Custom attributes \(unknown across all schemas\):'
                $console | Should-MatchString 'oktalabContractor +unknown +unknown +unknown'
            }
        }
    }
}
