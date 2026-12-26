#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one report shape and the one file writer behind every provider's report. Pinned here
    once, so the per-provider report suites can be about their own sections: the shape carries
    Provider, Target, GeneratedOn, Counts, Sections and one property per section in the order
    given, with both type names; JSON is UTF-8 without a byte order mark and round-trips an
    accented name; CSV is one file per section, an empty file for an empty section, with lists
    joined rather than written as a type name, and starts with a byte order mark and CRLF lines
    on both editions; HTML has one heading per section with its count,
    encodes what it prints, and marks a warning so the one number a reader must not miss is not
    stated in the same voice as everything else.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Accented', 'TestReport'
        )
    }
}

Describe 'New-TestEnvironmentReport' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'builds Provider, Target, GeneratedOn, the extra facts, Counts, Sections and one property per section, in order' {
            InModuleScope TestEnvironment {
                $reportArgs = @{
                    Provider = 'Okta'
                    Target = 'https://dev-1.okta.com'
                    TypeName = 'OktaEnvironmentReport'
                    Property = ([ordered]@{ Prefix = 'OKTALAB'; Licence = [PSCustomObject]@{ Limit = 10 } })
                    Section = ([ordered]@{
                            Users = @([PSCustomObject]@{ Login = 'a' }, [PSCustomObject]@{ Login = 'b' })
                            Groups = @()
                            Apps = @($null, [PSCustomObject]@{ Label = 'x' })
                        })
                }
                $report = New-TestEnvironmentReport @reportArgs

                @($report.PSObject.Properties.Name) | Should-BeCollection @('Provider', 'Target', 'GeneratedOn', 'Prefix', 'Licence', 'Users', 'Groups', 'Apps', 'Counts', 'Sections')
                $report.Provider | Should-Be 'Okta'
                $report.Target | Should-Be 'https://dev-1.okta.com'
                ($report.GeneratedOn -is [DateTime]) | Should-BeTrue
                $report.Prefix | Should-Be 'OKTALAB'
                $report.Licence.Limit | Should-Be 10
                @($report.Sections) | Should-BeCollection @('Users', 'Groups', 'Apps')
                $report.Counts.Users | Should-Be 2
                $report.Counts.Groups | Should-Be 0
                # A null row is dropped rather than counted.
                $report.Counts.Apps | Should-Be 1
                @($report.Groups) | Should-BeCollection -Count 0
                $report.PSObject.TypeNames[0] | Should-Be 'OktaEnvironmentReport'
                $report.PSObject.TypeNames[1] | Should-Be 'TestEnvironmentReport'
            }
        }

        It 'keeps a section given as $null as unknown, and an empty one as zero' {
            InModuleScope TestEnvironment {
                $sections = [ordered]@{ Users = $null; Groups = @() }

                $report = New-TestEnvironmentReport -Provider 'Okta' -Target 'x' -Section $sections

                @($report.Sections) | Should-BeCollection @('Users', 'Groups')
                $null -eq $report.Users | Should-BeTrue
                $null -eq $report.Counts.Users | Should-BeTrue
                $null -eq $report.Groups | Should-BeFalse
                $report.Counts.Groups | Should-Be 0
            }
        }

        It 'keeps the rows of a partial section, and gives it no count' {
            InModuleScope TestEnvironment {
                $sections = [ordered]@{ Users = @([PSCustomObject]@{ Name = 'a' }); Groups = @() }
                $reportArgs = @{ Provider = 'Okta'; Target = 'x'; Section = $sections; PartialSection = 'Users' }

                $report = New-TestEnvironmentReport @reportArgs

                @($report.Users) | Should-BeCollection -Count 1
                $null -eq $report.Counts.Users | Should-BeTrue
                $report.Counts.Groups | Should-Be 0
            }
        }
    }
}

Describe 'Export-TestEnvironmentReport' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $accented = 'Zo' + [string][char]0xEB + ' M' + [string][char]0xFC + 'ller'
            $script:Accented = $accented
            $reportArgs = @{
                Provider = 'Authentik'
                Target = 'https://auth.example.com'
                Property = ([ordered]@{ Prefix = 'ZZ-TEST-' })
                Section = ([ordered]@{
                        Users = @([PSCustomObject]@{ Username = 'zmueller'; Name = $accented; Groups = @('a', 'b'); Attributes = [PSCustomObject]@{ Clearance = 'Secret' } })
                        Groups = @()
                        Apps = @([PSCustomObject]@{ Name = 'Tom & Jerry <Wiki>' })
                    })
            }
            $script:TestReport = New-TestEnvironmentReport @reportArgs
        }
    }

    Context 'Core Functionality' {

        It 'writes JSON as UTF-8 without a byte order mark, and it round-trips the accented name' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $TestDrive -ChildPath 'nested\report.json'
                Export-TestEnvironmentReport -Report $script:TestReport -OutputFormat JSON -OutputPath $path

                $bytes = [System.IO.File]::ReadAllBytes($path)
                ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should-BeFalse
                $parsed = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
                $parsed.Provider | Should-Be 'Authentik'
                $parsed.Users[0].Name | Should-Be $script:Accented
                @($parsed.Sections) | Should-BeCollection @('Users', 'Groups', 'Apps')
            }
        }

        It 'writes every date in the JSON as ISO 8601 text, and leaves them dates in the report' {
            InModuleScope TestEnvironment {
                $expires = [datetime]::new(2026, 12, 26, 9, 5, 7, [System.DateTimeKind]::Utc)
                $reportArgs = @{
                    Provider = 'Authentik'
                    Target = 'x'
                    Section = ([ordered]@{ Tokens = @([PSCustomObject]@{ Name = 'a'; Expires = $expires }) })
                }
                $report = New-TestEnvironmentReport @reportArgs
                $path = Join-Path -Path $TestDrive -ChildPath 'dates.json'

                Export-TestEnvironmentReport -Report $report -OutputFormat JSON -OutputPath $path

                # The text of the file, because ConvertFrom-Json turns such a string into a date on 7.
                $text = [System.IO.File]::ReadAllText($path)
                $generatedOn = $report.GeneratedOn.ToString('o', [cultureinfo]::InvariantCulture)
                $text | Should-MatchString ('"GeneratedOn": +"{0}"' -f [regex]::Escape($generatedOn))
                $text | Should-MatchString '"Expires": +"2026-12-26T09:05:07.0000000Z"'
                $report.GeneratedOn | Should-HaveType ([datetime])
                $report.Tokens[0].Expires | Should-HaveType ([datetime])
            }
        }

        It 'writes the dates of a CSV and an HTML table as ISO 8601 text under the culture <Culture>' -ForEach @(
            @{ Culture = 'de-DE' }
            @{ Culture = 'en-US' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Culture = $Culture } {
                param($Culture)
                $expires = [datetime]::new(2026, 12, 26, 9, 5, 7, [System.DateTimeKind]::Utc)
                $text = '2026-12-26T09:05:07.0000000Z'
                $used = @($expires, $expires.AddHours(1))
                $row = [PSCustomObject]@{ Name = 'a'; Expires = $expires; Used = $used }
                $reportArgs = @{ Provider = 'Authentik'; Target = 'x'; Section = ([ordered]@{ Tokens = @($row) }) }
                $report = New-TestEnvironmentReport @reportArgs
                $folder = Join-Path -Path $TestDrive -ChildPath "dates-$Culture"
                $page = Join-Path -Path $TestDrive -ChildPath "dates-$Culture.html"
                $generatedOn = $report.GeneratedOn.ToString('o', [cultureinfo]::InvariantCulture)

                $thread = [System.Threading.Thread]::CurrentThread
                $before = $thread.CurrentCulture
                try {
                    $thread.CurrentCulture = [cultureinfo]::GetCultureInfo($Culture)
                    Export-TestEnvironmentReport -Report $report -OutputFormat CSV -OutputPath $folder
                    Export-TestEnvironmentReport -Report $report -OutputFormat HTML -OutputPath $page
                } finally {
                    $thread.CurrentCulture = $before
                }

                $rows = @(Import-Csv -LiteralPath (Join-Path -Path $folder -ChildPath 'Tokens.csv') -Encoding UTF8)
                $rows | Should-BeCollection -Count 1
                $rows[0].Expires | Should-Be $text
                $rows[0].Used | Should-Be "$text; 2026-12-26T10:05:07.0000000Z"
                $html = [System.IO.File]::ReadAllText($page)
                $html | Should-MatchString "<td>$text</td><td>$text; 2026-12-26T10:05:07.0000000Z</td>"
                $html | Should-MatchString ('Generated {0}</p>' -f [regex]::Escape($generatedOn))
            }
        }

        It 'writes a date inside a nested object of a CSV row as ISO 8601 text' {
            InModuleScope TestEnvironment {
                $expires = [datetime]::new(2026, 12, 26, 9, 5, 7, [System.DateTimeKind]::Utc)
                $row = [PSCustomObject]@{ Name = 'a'; Facts = [PSCustomObject]@{ Expires = $expires } }
                $reportArgs = @{ Provider = 'Authentik'; Target = 'x'; Section = ([ordered]@{ Tokens = @($row) }) }
                $report = New-TestEnvironmentReport @reportArgs
                $folder = Join-Path -Path $TestDrive -ChildPath 'dates-csv'

                Export-TestEnvironmentReport -Report $report -OutputFormat CSV -OutputPath $folder

                $rows = @(Import-Csv -LiteralPath (Join-Path -Path $folder -ChildPath 'Tokens.csv') -Encoding UTF8)
                $rows | Should-BeCollection -Count 1
                $rows[0].Facts | Should-Be '{"Expires":"2026-12-26T09:05:07.0000000Z"}'
            }
        }

        It 'writes one CSV per section with the prefix, an empty file for an empty section, lists joined and objects as JSON' {
            InModuleScope TestEnvironment {
                $folder = Join-Path -Path $TestDrive -ChildPath 'csv'
                Export-TestEnvironmentReport -Report $script:TestReport -OutputFormat CSV -OutputPath $folder -FilePrefix 'AuthentikLab'

                @(Get-ChildItem -Path $folder -Filter *.csv).Name | Sort-Object | Should-BeCollection @('AuthentikLabApps.csv', 'AuthentikLabGroups.csv', 'AuthentikLabUsers.csv')
                (Get-Item (Join-Path -Path $folder -ChildPath 'AuthentikLabGroups.csv')).Length | Should-Be 0
                $users = @(Import-Csv -Path (Join-Path -Path $folder -ChildPath 'AuthentikLabUsers.csv') -Encoding UTF8)
                $users[0].Name | Should-Be $script:Accented
                $users[0].Groups | Should-Be 'a; b'
                $users[0].Attributes | Should-Be '{"Clearance":"Secret"}'
            }
        }

        It 'starts a CSV section with a byte order mark and the header, with CRLF lines, on either edition' {
            InModuleScope TestEnvironment {
                $folder = Join-Path -Path $TestDrive -ChildPath 'csv-bytes'
                $warnings = $null
                $exportArgs = @{
                    Report = $script:TestReport
                    OutputFormat = 'CSV'
                    OutputPath = $folder
                    FilePrefix = 'Lab'
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                Export-TestEnvironmentReport @exportArgs

                $bytes = [System.IO.File]::ReadAllBytes((Join-Path -Path $folder -ChildPath 'LabUsers.csv'))
                $bytes[0..2] -join ',' | Should-Be '239,187,191'
                $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
                $lines = @($text -split "`r`n")
                # The header, one row, and the empty string after the final line break.
                $lines | Should-BeCollection -Count 3
                $lines[0] | Should-Be '"Username","Name","Groups","Attributes"'
                $lines[2] | Should-Be ''
                $text.Replace("`r`n", '').Contains("`n") | Should-BeFalse
                # No #TYPE line where -NoTypeInformation is needed, and no obsolete-switch warning
                # where it is not.
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        It 'passes -NoTypeInformation exactly when the runtime has no type-information opt-in (opt-in <OptIn>)' -ForEach @(
            @{ OptIn = $true; Expected = 0 }
            @{ OptIn = $false; Expected = 2 }
        ) {
            # The decision, not its symptom: the obsolete-switch warning appears only on 7.7, and
            # a #TYPE line only where the flag is wrong for the edition, so neither can show on the
            # editions CI runs which way the writer decided. Two sections have rows.
            InModuleScope TestEnvironment -Parameters @{ OptIn = $OptIn; Expected = $Expected } {
                param($OptIn, $Expected)
                Mock Get-TestRuntime {
                    [PSCustomObject]@{ Capability = [PSCustomObject]@{ CsvTypeInformationOptIn = $OptIn } }
                }
                Mock ConvertTo-Csv { '"Name"' }
                $folder = Join-Path -Path $TestDrive -ChildPath ('csv-decision-{0}' -f $OptIn)
                $exportArgs = @{
                    Report = $script:TestReport
                    OutputFormat = 'CSV'
                    OutputPath = $folder
                    # PowerShell 7.7 warns of the obsolete switch on the mock as well, in the case that
                    # stands for an edition where it is needed.
                    WarningAction = 'SilentlyContinue'
                }
                Export-TestEnvironmentReport @exportArgs

                Should-Invoke ConvertTo-Csv -Times $Expected -Exactly -ParameterFilter { $NoTypeInformation }
                Should-Invoke ConvertTo-Csv -Times (2 - $Expected) -Exactly -ParameterFilter { -not $NoTypeInformation }
            }
        }

        It 'writes one HTML page with a heading and count per section, encodes what it prints, and marks a warning' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $TestDrive -ChildPath 'report.html'
                Export-TestEnvironmentReport -Report $script:TestReport -OutputFormat HTML -OutputPath $path -Title 'Authentik Lab' -Note 'A & B' -Warning 'Out of licences'

                $html = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
                $html | Should-MatchString 'charset="utf-8"'
                $html | Should-MatchString '<title>Authentik Lab</title>'
                $html | Should-MatchString '<h1>Authentik Lab</h1>'
                $html | Should-MatchString 'Target https://auth.example.com'
                $html | Should-MatchString 'Prefix ZZ-TEST-'
                $html | Should-MatchString '<h2>Users \(1\)</h2>'
                $html | Should-MatchString '<h2>Groups \(0\)</h2>'
                $html | Should-MatchString '<h2>Apps \(1\)</h2>'
                $html | Should-MatchString '<p>A &amp; B</p>'
                $html | Should-MatchString '<p class="warn">Out of licences</p>'
                $html | Should-MatchString 'Tom &amp; Jerry &lt;Wiki&gt;'
                # ConvertTo-Html writes a non-ASCII character as a numeric entity, which is still the name.
                [System.Net.WebUtility]::HtmlDecode($html) | Should-MatchString ([regex]::Escape($script:Accented))
                $html | Should-NotMatchString 'System.Object'
            }
        }

        It 'writes a section that could not be read as unknown in every format, never as an empty one' {
            InModuleScope TestEnvironment {
                $sections = [ordered]@{ Users = $null; Groups = @() }
                $report = New-TestEnvironmentReport -Provider 'Okta' -Target 'x' -Section $sections
                $json = Join-Path -Path $TestDrive -ChildPath 'unread.json'
                $folder = Join-Path -Path $TestDrive -ChildPath 'unread-csv'
                $html = Join-Path -Path $TestDrive -ChildPath 'unread.html'

                Export-TestEnvironmentReport -Report $report -OutputFormat JSON -OutputPath $json
                Export-TestEnvironmentReport -Report $report -OutputFormat CSV -OutputPath $folder
                Export-TestEnvironmentReport -Report $report -OutputFormat HTML -OutputPath $html

                $parsed = [System.IO.File]::ReadAllText($json) | ConvertFrom-Json
                $null -eq $parsed.Counts.Users | Should-BeTrue
                $null -eq $parsed.Users | Should-BeTrue
                $parsed.Counts.Groups | Should-Be 0
                $rows = @(Import-Csv -LiteralPath (Join-Path -Path $folder -ChildPath 'Users.csv') -Encoding UTF8)
                $rows | Should-BeCollection -Count 1
                $rows[0].Unread | Should-Be 'Users'
                (Get-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'Groups.csv')).Length | Should-Be 0
                $page = [System.IO.File]::ReadAllText($html)
                $page | Should-MatchString '<h2>Users \(unknown\)</h2>\s*<p class="warn">This section could not'
                $page | Should-MatchString '<h2>Groups \(0\)</h2>'
            }
        }

        It 'writes the rows of a partial section under a heading that says unknown' {
            InModuleScope TestEnvironment {
                $sections = [ordered]@{ Users = @([PSCustomObject]@{ Name = 'known one' }) }
                $reportArgs = @{ Provider = 'Okta'; Target = 'x'; Section = $sections; PartialSection = 'Users' }
                $report = New-TestEnvironmentReport @reportArgs
                $html = Join-Path -Path $TestDrive -ChildPath 'partial.html'

                Export-TestEnvironmentReport -Report $report -OutputFormat HTML -OutputPath $html

                $page = [System.IO.File]::ReadAllText($html)
                $page | Should-MatchString '<h2>Users \(unknown\)</h2>\s*<p class="warn">Not every row of this'
                $page | Should-MatchString 'known one'
            }
        }

        It 'defaults the title to the provider' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $TestDrive -ChildPath 'default.html'
                Export-TestEnvironmentReport -Report $script:TestReport -OutputFormat HTML -OutputPath $path
                [System.IO.File]::ReadAllText($path) | Should-MatchString '<h1>Authentik Test Environment Report</h1>'
            }
        }
    }
}
