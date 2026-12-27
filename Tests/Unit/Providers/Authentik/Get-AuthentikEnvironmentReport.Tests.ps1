#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The report is how every claim the seed makes is read back, so a report that mis-states the
    estate is worse than none. Pinned: every section is present in the one shared order, grants
    and policy bindings are folded in from the bindings on each seeded target, an expired token
    is called expired whether the API hands the timestamp back as a DateTime or a string, an
    undeployed outpost is called undeployed, only what the discovery helper returned is
    reported, and every file format writes UTF-8 so an accented name survives.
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
            'Fixture', 'HostLines', 'RefusedTarget'
        )
    }
}


Describe 'Get-AuthentikEnvironmentReport' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ServiceAccount'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }

            $script:Fixture = @{
                Users = @(
                    [PSCustomObject]@{ pk = 1; username = 'zmueller'; name = ('Zo' + [string][char]0xEB + ' M' + [string][char]0xFC + 'ller'); type = 'internal'; is_active = $true; groups = @('g-eng'); attributes = [PSCustomObject]@{ labDepartment = 'Engineering'; labClearanceLevel = 'Secret'; labIsContractor = $false; labRiskScore = 28 } }
                    [PSCustomObject]@{ pk = 2; username = 'hkobayashi'; name = 'Hana Kobayashi'; type = 'external'; is_active = $true; groups = @('g-con'); attributes = [PSCustomObject]@{ labIsContractor = $true } }
                )
                Groups = @(
                    [PSCustomObject]@{ pk = 'g-eng'; name = 'ZZ-TEST-Department Engineering'; parents = @('g-all'); roles = @('role-1'); attributes = [PSCustomObject]@{ labCategory = 'Department' } }
                    [PSCustomObject]@{ pk = 'g-all'; name = 'ZZ-TEST-All Staff'; parents = @(); roles = @(); attributes = [PSCustomObject]@{ labCategory = 'Organisation' } }
                    [PSCustomObject]@{ pk = 'g-con'; name = 'ZZ-TEST-Contractors'; parents = @(); roles = @(); attributes = [PSCustomObject]@{} }
                )
                Roles = @([PSCustomObject]@{ pk = 'role-1'; name = 'ZZ-TEST-Application Auditor' })
                Applications = @([PSCustomObject]@{ pk = 'app-1'; pbm_uuid = 'pbm-wiki'; name = 'ZZ-TEST-Engineering Wiki'; slug = 'zz-test-wiki'; provider = 7; provider_obj = [PSCustomObject]@{ name = 'ZZ-TEST-Wiki Provider'; verbose_name = 'OAuth2/OpenID Provider' }; meta_launch_url = 'https://wiki.lab.example.com'; meta_hide = $false })
                Outposts = @(
                    [PSCustomObject]@{ pk = 'o-1'; name = 'ZZ-TEST-Edge Proxy'; type = 'proxy'; providers = @(7); service_connection = $null }
                    [PSCustomObject]@{ pk = 'o-2'; name = 'ZZ-TEST-Deployed One'; type = 'ldap'; providers = @(); service_connection = 'sc-1' }
                )
                Certificates = @([PSCustomObject]@{ pk = 'kp-1'; name = 'ZZ-TEST-SAML Signing'; cert_subject = 'CN=ZZ-TEST-SAML Signing'; cert_expiry = '2027-09-10T18:00:00Z' })
                Flows = @([PSCustomObject]@{ pk = 'f-1'; name = 'ZZ-TEST-Sign in'; slug = 'zz-test-partner-authentication'; designation = 'authentication'; stages = @('s-1', 's-2') })
                Stages = @([PSCustomObject]@{ pk = 's-1'; name = 'ZZ-TEST-Identify' }, [PSCustomObject]@{ pk = 's-2'; name = 'ZZ-TEST-Log In' })
                ScopeMappings = @([PSCustomObject]@{ pk = 'm-1'; name = 'ZZ-TEST-Lab Profile'; scope_name = 'lab_profile'; description = 'Your lab profile' })
                Entitlements = @([PSCustomObject]@{ pbm_uuid = 'pbm-editor'; name = 'ZZ-TEST-Editor'; app_slug = 'zz-test-wiki' })
                Policies = @([PSCustomObject]@{ pk = 'pol-deny'; name = 'ZZ-TEST-Deny Contractors'; verbose_name = 'Expression Policy' }, [PSCustomObject]@{ pk = 'pol-login'; name = 'ZZ-TEST-Login Failures'; verbose_name = 'Event Matcher Policy' })
                NotificationRules = @([PSCustomObject]@{ pk = 'rule-alert'; name = 'ZZ-TEST-Alert Relay'; severity = 'alert'; transports = @('t-1') })
                NotificationTransports = @([PSCustomObject]@{ pk = 't-1'; name = 'ZZ-TEST-Alert Webhook' })
                Tokens = @(
                    [PSCustomObject]@{ identifier = 'zz-test-tomas-stale'; user_obj = [PSCustomObject]@{ username = 'talvarez' }; intent = 'app_password'; expiring = $true; expires = [DateTime]::UtcNow.AddDays(-1) }
                    [PSCustomObject]@{ identifier = 'zz-test-ada-cli'; user_obj = [PSCustomObject]@{ username = 'awhitfield' }; intent = 'app_password'; expiring = $true; expires = [DateTime]::UtcNow.AddMinutes(20).ToString('o') }
                    [PSCustomObject]@{ identifier = 'zz-test-reporting-service'; user_obj = [PSCustomObject]@{ username = 'svc-reporting' }; intent = 'api'; expiring = $false; expires = [DateTime]::UtcNow.AddDays(-30) }
                )
                Invitations = @([PSCustomObject]@{ pk = 'i-1'; name = 'zz-test-new-hire-pending'; expires = [DateTime]::UtcNow.AddDays(14); single_use = $true })
            }
            Mock Get-AuthentikSeededObject { $script:Fixture[$Type] }

            # One binding of each subject kind, on the target it belongs to.
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'GET' -and $Path -eq '/policies/bindings/') {
                    switch ($Query['target']) {
                        'pbm-wiki' { return @([PSCustomObject]@{ pk = 'b1'; group = 'g-eng'; user = $null; policy = $null; order = 0; enabled = $true }, [PSCustomObject]@{ pk = 'b2'; group = $null; user = $null; policy = 'pol-deny'; order = 10; enabled = $false }) }
                        'pbm-editor' { return @([PSCustomObject]@{ pk = 'b3'; group = $null; user = 2; policy = $null; order = 0; enabled = $true }) }
                        'rule-alert' { return @([PSCustomObject]@{ pk = 'b4'; group = $null; user = $null; policy = 'pol-login'; order = 0; enabled = $true }) }
                    }
                }
                @()
            }
        }
    }

    Context 'Core Functionality' {

        It 'reports every section, in the one shared order' {
            InModuleScope TestEnvironment {
                $r = Get-AuthentikEnvironmentReport -PassThru
                $r | Should-HaveType 'AuthentikEnvironmentReport'
                @($script:AuthentikReportSections).Count | Should-BeGreaterThan 0
                foreach ($section in $script:AuthentikReportSections) { $r.PSObject.Properties[$section] | Should-NotBeNull }
                @($r.PSObject.Properties.Name | Where-Object { $script:AuthentikReportSections -contains $_ }) | Should-BeCollection $script:AuthentikReportSections
            }
        }

        It 'names the rows of every section after the section' {
            InModuleScope TestEnvironment {
                $rowType = [ordered]@{
                    Users = 'AuthentikReportUser'
                    Groups = 'AuthentikReportGroup'
                    Roles = 'AuthentikReportRole'
                    Applications = 'AuthentikReportApplication'
                    Outposts = 'AuthentikReportOutpost'
                    Certificates = 'AuthentikReportCertificate'
                    Flows = 'AuthentikReportFlow'
                    ScopeMappings = 'AuthentikReportScopeMapping'
                    Entitlements = 'AuthentikReportEntitlement'
                    Policies = 'AuthentikReportPolicy'
                    NotificationRules = 'AuthentikReportNotificationRule'
                    Tokens = 'AuthentikReportToken'
                    Invitations = 'AuthentikReportInvitation'
                }
                # A section added to the report without a row name fails here, not silently.
                @($rowType.Keys) | Should-BeCollection $script:AuthentikReportSections

                $r = Get-AuthentikEnvironmentReport -PassThru

                foreach ($section in $script:AuthentikReportSections) {
                    $expected = $rowType[$section]
                    # Should-All fails on an empty section, so a name cannot pass by having no rows.
                    @($r.$section) | Should-All { $_.PSObject.TypeNames[0] -ceq $expected }
                    @($r.$section)[0] | Should-HaveType $expected
                }
            }
        }

        It 'keeps the row names out of the JSON, CSV and HTML files' {
            # The name is a type name, not a property: a PSTypeName column or key in a file would
            # change what a script reading last month's report finds.
            InModuleScope TestEnvironment {
                $json = Join-Path -Path $TestDrive -ChildPath 'names.json'
                $null = Get-AuthentikEnvironmentReport -OutputFormat JSON -OutputPath $json
                $jsonText = [System.IO.File]::ReadAllText($json, [System.Text.Encoding]::UTF8)
                $jsonText | Should-NotMatchString 'PSTypeName|AuthentikReport'
                $user = @(($jsonText | ConvertFrom-Json).Users)[0]
                $userKeys = 'Username', 'Name', 'Type', 'Active', 'Groups', 'Department', 'Clearance',
                    'Contractor', 'RiskScore'
                @($user.PSObject.Properties.Name) -join ',' | Should-Be ($userKeys -join ',')

                $csv = Join-Path -Path $TestDrive -ChildPath 'names-csv'
                $null = Get-AuthentikEnvironmentReport -OutputFormat CSV -OutputPath $csv
                $files = @(Get-ChildItem -LiteralPath $csv -Filter 'AuthentikLab*.csv')
                $files.Count | Should-Be $script:AuthentikReportSections.Count
                foreach ($file in $files) {
                    $csvText = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
                    $csvText | Should-NotMatchString 'PSTypeName|AuthentikReport|#TYPE'
                }
                $usersCsv = Join-Path -Path $csv -ChildPath 'AuthentikLabUsers.csv'
                $header = @([System.IO.File]::ReadAllLines($usersCsv, [System.Text.Encoding]::UTF8))[0]
                $header.TrimStart([char]0xFEFF) | Should-Be ('"' + ($userKeys -join '","') + '"')

                $html = Join-Path -Path $TestDrive -ChildPath 'names.html'
                $null = Get-AuthentikEnvironmentReport -OutputFormat HTML -OutputPath $html
                [System.IO.File]::ReadAllText($html, [System.Text.Encoding]::UTF8) |
                    Should-NotMatchString 'PSTypeName|AuthentikReport'
            }
        }

        It 'folds the bindings on each target into who is granted what and which policy governs which' {
            InModuleScope TestEnvironment {
                $r = Get-AuthentikEnvironmentReport -PassThru

                $r.Applications[0].GrantedTo | Should-Be 'ZZ-TEST-Department Engineering'
                $r.Entitlements[0].GrantedTo | Should-Be 'hkobayashi'
                ($r.Policies | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Deny Contractors').BoundTo |
                    Should-Be 'zz-test-wiki'
                ($r.Policies | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Deny Contractors').Enabled |
                    Should-Be 'False'
                ($r.Policies | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Login Failures').BoundTo | Should-Be 'ZZ-TEST-Alert Relay'
                $r.NotificationRules[0].Triggers | Should-Be 'ZZ-TEST-Login Failures'
                $r.NotificationRules[0].Transports | Should-Be 'ZZ-TEST-Alert Webhook'
            }
        }

        It 'calls a token expired whether the timestamp arrives as a DateTime or a string, and never a non-expiring one' {
            InModuleScope TestEnvironment {
                $r = Get-AuthentikEnvironmentReport -PassThru
                ($r.Tokens | Where-Object -Property Identifier -EQ -Value 'zz-test-tomas-stale').Expired |
                    Should-BeTrue
                ($r.Tokens | Where-Object -Property Identifier -EQ -Value 'zz-test-ada-cli').Expired |
                    Should-BeFalse
                ($r.Tokens | Where-Object -Property Identifier -EQ -Value 'zz-test-ada-cli').Expires |
                    Should-NotBeNull
                $stale = $r.Tokens | Where-Object -Property Identifier -EQ -Value 'zz-test-reporting-service'
                $stale.Expired | Should-BeFalse
                $stale.Expires | Should-BeNull
                $r.Invitations[0].Expires | Should-BeGreaterThan ([DateTime]::UtcNow.AddDays(13))
            }
        }

        It 'names the providers an outpost carries and says whether anything is deployed behind it' {
            InModuleScope TestEnvironment {
                $r = Get-AuthentikEnvironmentReport -PassThru
                ($r.Outposts | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Edge Proxy').Providers | Should-Be 'ZZ-TEST-Wiki Provider'
                ($r.Outposts | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Edge Proxy').Deployed |
                    Should-BeFalse
                ($r.Outposts | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Deployed One').Deployed |
                    Should-BeTrue
                $r.Certificates[0].Expires | Should-BeGreaterThan ([DateTime]::UtcNow)
                $r.Flows[0].Stages | Should-Be 'ZZ-TEST-Identify > ZZ-TEST-Log In'
            }
        }

        It 'resolves memberships, parents and roles by name and counts members from the users' {
            InModuleScope TestEnvironment {
                $r = Get-AuthentikEnvironmentReport -PassThru
                ($r.Users | Where-Object -Property Username -EQ -Value 'zmueller').Groups | Should-Be 'ZZ-TEST-Department Engineering'
                ($r.Users | Where-Object -Property Username -EQ -Value 'hkobayashi').Contractor | Should-BeTrue
                $eng = $r.Groups | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Department Engineering'
                $eng.Parents | Should-Be 'ZZ-TEST-All Staff'
                $eng.MemberCount | Should-Be 1
                $eng.Roles | Should-Be 'ZZ-TEST-Application Auditor'
                $r.Roles[0].Groups | Should-Be 'ZZ-TEST-Department Engineering'
                ($r.Groups | Where-Object -Property Name -EQ -Value 'ZZ-TEST-All Staff').MemberCount | Should-Be 0
            }
        }

        It 'writes a provider, stage or transport it cannot name as its key, and drops a group or role' {
            # A provider, stage or transport may be one the seed did not make, and its key is still
            # worth seeing. A group or role key with no name behind it is not one of ours, so it is
            # left out rather than shown as a bare number.
            InModuleScope TestEnvironment {
                $script:Fixture.Outposts[0].providers = @(7, 99)
                $script:Fixture.Flows[0].stages = @('s-1', 's-gone')
                $script:Fixture.NotificationRules[0].transports = @('t-1', 't-gone')
                $script:Fixture.Groups[0].parents = @('g-all', 'g-gone')
                $script:Fixture.Groups[0].roles = @('role-1', 'role-gone')
                $script:Fixture.Users[0].groups = @('g-eng', 'g-gone')

                $r = Get-AuthentikEnvironmentReport -PassThru

                ($r.Outposts | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Edge Proxy').Providers |
                    Should-Be 'ZZ-TEST-Wiki Provider; 99'
                $r.Flows[0].Stages | Should-Be 'ZZ-TEST-Identify > s-gone'
                $r.NotificationRules[0].Transports | Should-Be 'ZZ-TEST-Alert Webhook; t-gone'
                $eng = $r.Groups | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Department Engineering'
                $eng.Parents | Should-Be 'ZZ-TEST-All Staff'
                $eng.Roles | Should-Be 'ZZ-TEST-Application Auditor'
                ($r.Users | Where-Object -Property Username -EQ -Value 'zmueller').Groups | Should-Be 'ZZ-TEST-Department Engineering'
            }
        }

        It 'includes the service account among the users it reports, and only what discovery returned' {
            InModuleScope TestEnvironment {
                $null = Get-AuthentikEnvironmentReport -PassThru
                Should-Invoke Get-AuthentikSeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Users' -and $IncludeServiceAccount }
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Path -ne '/policies/bindings/' }
            }
        }

        It 'writes JSON, CSV and HTML as UTF-8 so an accented name survives' {
            InModuleScope TestEnvironment {
                $accented = 'Zo' + [string][char]0xEB + ' M' + [string][char]0xFC + 'ller'

                $json = Join-Path -Path $TestDrive -ChildPath 'report.json'
                $null = Get-AuthentikEnvironmentReport -OutputFormat JSON -OutputPath $json
                [System.IO.File]::ReadAllText($json, [System.Text.Encoding]::UTF8) | Should-MatchString ([regex]::Escape($accented))

                $csv = Join-Path -Path $TestDrive -ChildPath 'csv'
                $null = Get-AuthentikEnvironmentReport -OutputFormat CSV -OutputPath $csv
                @(Get-ChildItem $csv -Filter 'AuthentikLab*.csv').Count | Should-Be $script:AuthentikReportSections.Count
                [System.IO.File]::ReadAllText((Join-Path -Path $csv -ChildPath 'AuthentikLabUsers.csv'), [System.Text.Encoding]::UTF8) | Should-MatchString ([regex]::Escape($accented))

                $html = Join-Path -Path $TestDrive -ChildPath 'report.html'
                $null = Get-AuthentikEnvironmentReport -OutputFormat HTML -OutputPath $html
                $page = [System.IO.File]::ReadAllText($html, [System.Text.Encoding]::UTF8)
                @($script:AuthentikReportSections).Count | Should-BeGreaterThan 0
                foreach ($section in $script:AuthentikReportSections) { $page | Should-MatchString "<h2>$section \(" }
                $page | Should-MatchString 'charset="utf-8"'
            }
        }

        It 'prints one heading per section to the console' {
            InModuleScope TestEnvironment {
                $null = Get-AuthentikEnvironmentReport
                @($script:AuthentikReportSections).Count | Should-BeGreaterThan 0
                foreach ($section in $script:AuthentikReportSections) {
                    Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { $MessageData -like "$section (*" }
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'reports the grants of a target whose bindings cannot be read as unknown: <Label>' -ForEach @(
            @{ Label = 'an application'; Target = 'pbm-wiki'; Section = 'Applications'; Property = 'GrantedTo' }
            @{ Label = 'an entitlement'; Target = 'pbm-editor'; Section = 'Entitlements'; Property = 'GrantedTo' }
            @{ Label = 'a rule'; Target = 'rule-alert'; Section = 'NotificationRules'; Property = 'Triggers' }
        ) {
            $case = @{ Target = $Target; Section = $Section; Property = $Property }
            InModuleScope TestEnvironment -Parameters $case {
                param($Target, $Section, $Property)
                $script:RefusedTarget = $Target
                Mock Invoke-AuthentikRequest { throw 'HTTP 429' } -ParameterFilter {
                    $Path -eq '/policies/bindings/' -and $Query['target'] -eq $script:RefusedTarget
                }
                $script:HostLines = [System.Collections.Generic.List[string]]::new()
                Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }

                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $r = Get-AuthentikEnvironmentReport -PassThru @quiet

                $expected = @{
                    Applications = 'GrantedTo'; Entitlements = 'GrantedTo'; NotificationRules = 'Triggers'
                }
                foreach ($name in $expected.Keys) {
                    $isRefused = $name -eq $Section
                    $row = @($r.$name)[0]
                    ($null -eq $row.($expected[$name])) | Should-Be $isRefused
                    @($row.Unread) -join ',' | Should-Be $(if ($isRefused) { $Property } else { '' })
                }
                # A policy can be bound to the target that was not read, whichever it is.
                $r.Policies | Should-All { $null -eq $_.BoundTo -and $null -eq $_.Enabled }
                $r.Policies | Should-All { ($_.Unread -join ',') -eq 'BoundTo,Enabled' }
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '*bindings of 1 out of 3 *First error: HTTP 429'
                $unknownTables = @($script:HostLines | Where-Object { $_ -match "(?s)$Property.*unknown" })
                $unknownTables | Should-BeCollection -Count 1
                $unknownTables[0] | Should-NotMatchString 'Unread'
            }
        }

        It 'refuses a file format with no path' {
            InModuleScope TestEnvironment {
                { Get-AuthentikEnvironmentReport -OutputFormat JSON } | Should-Throw -ExceptionMessage '*OutputPath*'
            }
        }
    }
}
