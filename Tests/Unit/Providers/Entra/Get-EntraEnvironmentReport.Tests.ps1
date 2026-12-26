#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The Entra report had parameters of its own - -Format with an Object value, -Path with a
    default - while every other provider took -OutputFormat, -OutputPath and -PassThru, and the
    dispatcher's help had to explain both. It now takes the shared three, keeps the old names as
    aliases so a script written against them still binds, returns the one report shape, and
    writes its files through the one writer. These pin that, and that an unreadable role
    eligibility read is reported as unknown rather than as zero.

    Everything is mocked. The tenant is never reached.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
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
            'DenyFirstRole', 'Fixture', 'HostLines', 'RefusedStatus', 'RefusedUrl', 'ReportCall'
        )
    }
}

Describe 'Get-EntraEnvironmentReport' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; TenantName = 'Contoso Lab'; UpnSuffix = 'lab.example.com' } }
            Mock Get-EntraSeedMarker { [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' } }
            $script:Fixture = @{
                Users = @(
                    [PSCustomObject]@{ id = 'u1'; displayName = ('Zo' + [string][char]0xEB + ' M' + [string][char]0xFC + 'ller'); userPrincipalName = 'ZZ-TEST-zmueller@lab.example.com'; accountEnabled = $true; userType = 'Member'; department = 'Engineering' }
                    [PSCustomObject]@{ id = 'u2'; displayName = 'Guest One'; userPrincipalName = 'guest_example.com#EXT#@lab.example.com'; accountEnabled = $true; userType = 'Guest'; externalUserState = 'PendingAcceptance' }
                )
                Groups = @([PSCustomObject]@{ id = 'g1'; displayName = 'ZZ-TEST-Engineering'; groupTypes = @(); assignedLicenses = @() })
                Devices = @([PSCustomObject]@{ id = 'd1'; displayName = 'ZZ-TEST-SEA-ENG-001'; operatingSystem = 'Windows' })
                Applications = @([PSCustomObject]@{ id = 'a1'; appId = 'app-1'; displayName = 'ZZ-TEST-Portal'; tags = @() })
                ServicePrincipals = @([PSCustomObject]@{ id = 'sp1'; appId = 'app-1'; displayName = 'ZZ-TEST-Portal' })
                DirectoryRoles = @(
                    [PSCustomObject]@{ id = 'role-first' }
                    [PSCustomObject]@{ id = 'role-two' }
                    [PSCustomObject]@{ id = 'role-one' }
                )
            }
            Mock Get-EntraSeededObject {
                if ($Type -eq 'RoleEligibilities') { throw 'AadPremiumLicenseRequired' }
                if ($script:Fixture.ContainsKey($Type)) { return @($script:Fixture[$Type]) }
                @()
            }
            Mock Invoke-EntraBatch {
                foreach ($item in @($Request)) {
                    $body = if ($item.Url -like '*/manager*') {
                        [PSCustomObject]@{ displayName = 'Ada Whitfield' }
                    } elseif ($item.Url -like '*licenseAssignmentStates*') {
                        [PSCustomObject]@{ licenseAssignmentStates = @() }
                    } else {
                        3
                    }
                    [PSCustomObject]@{ Reference = $item.Reference; Success = $true; Status = 200; Body = $body }
                }
            }
            # One request per role: the second role has two standing assignments and the third one.
            # The first is refused only when $script:DenyFirstRole is set.
            $script:DenyFirstRole = $false
            Mock Invoke-EntraRequest {
                if ($Path -eq '/subscribedSkus') { return [PSCustomObject]@{ value = @() } }
                if ($Path -ne '/roleManagement/directory/roleAssignments') { return @() }
                switch ($Query['$filter']) {
                    "roleDefinitionId eq 'role-first'" {
                        if ($script:DenyFirstRole) { throw 'Authorization_RequestDenied' }
                    }
                    "roleDefinitionId eq 'role-two'" {
                        [PSCustomObject]@{ id = 'ra1'; principalId = 'p1'; directoryScopeId = '/' }
                        [PSCustomObject]@{ id = 'ra2'; principalId = 'p2'; directoryScopeId = '/' }
                    }
                    "roleDefinitionId eq 'role-one'" {
                        [PSCustomObject]@{ id = 'ra3'; principalId = 'p3'; directoryScopeId = '/' }
                    }
                }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses a format it does not write' {
            InModuleScope TestEnvironment {
                { Get-EntraEnvironmentReport -Format Object } | Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Get-EntraEnvironmentReport'
            }
        }
    }

    Context 'Core Functionality' {

        It 'returns the shared report shape with -PassThru, and reports an unreadable eligibility count as unknown' {
            InModuleScope TestEnvironment {
                $report = Get-EntraEnvironmentReport -PassThru -WarningAction SilentlyContinue

                $report.PSObject.TypeNames[0] | Should-Be 'EntraEnvironmentReport'
                $report.PSObject.TypeNames[1] | Should-Be 'TestEnvironmentReport'
                $report.Provider | Should-Be 'Entra'
                $report.Target | Should-Be 'tenant-1'
                @($report.Sections) | Should-BeCollection @('Users', 'Groups', 'Applications', 'Devices', 'NamedLocations', 'Policies', 'RoleEligibilities')
                $report.Counts.Users | Should-Be 2
                $report.Counts.Groups | Should-Be 1
                $report.GuestsByUserType | Should-Be 1
                $report.GuestsPendingAcceptance | Should-Be 1
                $report.ServicePrincipals | Should-Be 1
                $report.RoleEligibilityCount | Should-BeNull
                $report.Groups[0].DirectMembers | Should-Be 3
                $report.Users[0].Manager | Should-Be 'Ada Whitfield'
            }
        }

        It 'reports zero eligibilities without asking when the connect read that the tenant has no P2' {
            InModuleScope TestEnvironment {
                Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; TenantName = 'Contoso Lab'; UpnSuffix = 'lab.example.com'; Capabilities = [PSCustomObject]@{ Known = $true; EntraP1 = $false; EntraP2 = $false } } }
                $report = Get-EntraEnvironmentReport -PassThru -WarningVariable warnings -WarningAction SilentlyContinue
                $report.RoleEligibilityCount | Should-Be 0
                $report.Counts.RoleEligibilities | Should-Be 0
                Should-NotInvoke Get-EntraSeededObject -ParameterFilter { $Type -eq 'RoleEligibilities' }
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        Context 'Standing role assignments' {

            It 'counts the standing assignments of every seeded role' {
                InModuleScope TestEnvironment {
                    $report = Get-EntraEnvironmentReport -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                    $report.RoleAssignments | Should-Be 3
                    @($warnings | Where-Object { "$_" -like '*standing assignments*' }) | Should-BeCollection -Count 0
                    Should-Invoke Invoke-EntraRequest -Times 3 -Exactly -ParameterFilter {
                        $Path -eq '/roleManagement/directory/roleAssignments'
                    }
                }
            }

            It 'counts none, and asks about no role, in a tenant that was seeded without the roles' {
                InModuleScope TestEnvironment {
                    $script:Fixture.DirectoryRoles = @()

                    $report = Get-EntraEnvironmentReport -PassThru -WarningAction SilentlyContinue

                    $report.RoleAssignments | Should-Be 0
                    Should-NotInvoke Invoke-EntraRequest -ParameterFilter {
                        $Path -eq '/roleManagement/directory/roleAssignments'
                    }
                }
            }
        }

        It 'still binds the names it had before the surface was unified' {
            InModuleScope TestEnvironment {
                $path = Join-Path -Path $TestDrive -ChildPath 'alias.json'
                $null = Get-EntraEnvironmentReport -Format JSON -Path $path -WarningAction SilentlyContinue
                Test-Path -LiteralPath $path | Should-BeTrue
            }
        }

        It 'writes every file format as UTF-8 through the shared writer, and puts nothing on the pipeline without -PassThru' {
            InModuleScope TestEnvironment {
                $accented = 'Zo' + [string][char]0xEB + ' M' + [string][char]0xFC + 'ller'
                $json = Join-Path -Path $TestDrive -ChildPath 'r.json'
                $out = Get-EntraEnvironmentReport -OutputFormat JSON -OutputPath $json -WarningAction SilentlyContinue
                $out | Should-BeNull
                [System.IO.File]::ReadAllText($json, [System.Text.Encoding]::UTF8) | Should-MatchString ([regex]::Escape($accented))

                $folder = Join-Path -Path $TestDrive -ChildPath 'csv'
                Get-EntraEnvironmentReport -OutputFormat CSV -OutputPath $folder -WarningAction SilentlyContinue
                @(Get-ChildItem $folder -Filter 'EntraLab*.csv').Count | Should-Be 7
                (Import-Csv (Join-Path -Path $folder -ChildPath 'EntraLabUsers.csv') -Encoding UTF8)[0].DisplayName | Should-Be $accented

                $html = Join-Path -Path $TestDrive -ChildPath 'r.html'
                Get-EntraEnvironmentReport -OutputFormat HTML -OutputPath $html -WarningAction SilentlyContinue
                $page = [System.IO.File]::ReadAllText($html, [System.Text.Encoding]::UTF8)
                $page | Should-MatchString '<h2>Users \(2\)</h2>'
                $page | Should-MatchString 'Tenant Contoso Lab \(tenant-1\)'
            }
        }
    }

    Context 'Error Handling' {

        Context 'Standing role assignments' {

            It 'reports the count as unknown, not as the roles it could read, when one role is refused' {
                # A partial count of 3 would read as the whole answer; the refusal is not fatal, and
                # every role is still asked so each refused one is named.
                InModuleScope TestEnvironment {
                    $script:DenyFirstRole = $true
                    $report = Get-EntraEnvironmentReport -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                    $report.RoleAssignments | Should-BeNull
                    $roleWarnings = @($warnings | Where-Object { "$_" -like '*standing assignments*' })
                    $roleWarnings | Should-BeCollection -Count 1
                    "$($roleWarnings[0])" | Should-BeLikeString '*role-first*Authorization_RequestDenied*'
                    Should-Invoke Invoke-EntraRequest -Times 3 -Exactly -ParameterFilter {
                        $Path -eq '/roleManagement/directory/roleAssignments'
                    }
                }
            }

            It 'prints an unknown assignment count as unknown on the console' {
                InModuleScope TestEnvironment {
                    $script:DenyFirstRole = $true
                    $script:HostLines = [System.Collections.Generic.List[string]]::new()
                    Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }

                    Get-EntraEnvironmentReport -WarningAction SilentlyContinue

                    $line = @($script:HostLines | Where-Object { $_ -like '*RoleAssignments*' })
                    $line | Should-BeCollection -Count 1
                    $line[0] | Should-BeLikeString '*RoleAssignments*unknown'
                }
            }
        }

        Context 'Reads that Graph refused' {

            BeforeEach {
                # The batch answers as it does by default, apart from the requests whose address
                # matches $script:RefusedUrl. Those come back failed with $script:RefusedStatus.
                InModuleScope TestEnvironment {
                    $script:ReportCall = @{
                        PassThru = $true; WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                    }
                    $script:RefusedUrl = 'none'
                    $script:RefusedStatus = 429
                    Mock Invoke-EntraBatch {
                        foreach ($item in @($Request)) {
                            if ($item.Url -like $script:RefusedUrl) {
                                [PSCustomObject]@{
                                    Reference = $item.Reference; Success = $false; Status = $script:RefusedStatus
                                    Body = $null; Error = "HTTP $($script:RefusedStatus), refused"
                                }
                                continue
                            }
                            $body = if ($item.Url -like '*/manager*') {
                                [PSCustomObject]@{ displayName = 'Ada Whitfield' }
                            } elseif ($item.Url -like '*licenseAssignmentStates*') {
                                [PSCustomObject]@{
                                    licenseAssignmentStates = @(
                                        [PSCustomObject]@{ skuId = 'sku-1'; assignedByGroup = $null })
                                }
                            } else {
                                3
                            }
                            [PSCustomObject]@{
                                Reference = $item.Reference; Success = $true; Status = 200
                                Body = $body; Error = $null
                            }
                        }
                    }
                }
            }

            It 'reports a refused <Property> in <Section> as unknown, once, and the other rows as read' -ForEach @(
                @{
                    Section = 'Users'; Property = 'Manager'; Url = '/users/u1/manager*'
                    Warning = '*manager of 1 out of 2 user(s)*'
                    Row = 0; Other = 1; Expected = 'Ada Whitfield'
                }
                @{
                    Section = 'Users'; Property = 'Licenses'; Url = '/users/u1*licenseAssignmentStates'
                    Warning = '*licences of 1 out of 2 user(s)*'
                    Row = 0; Other = 1; Expected = 'sku-1 (Direct)'
                }
                @{
                    Section = 'Groups'; Property = 'DirectMembers'; Url = '/groups/g1/members/*'
                    Warning = '*direct member count of 1 out of 2 group(s)*'
                    Row = 0; Other = 1; Expected = 3
                }
                @{
                    Section = 'Groups'; Property = 'TransitiveMembers'; Url = '/groups/g1/transitiveMembers/*'
                    Warning = '*transitive member count of 1 out of 2 group(s)*'
                    Row = 0; Other = 1; Expected = 3
                }
            ) {
                InModuleScope TestEnvironment -Parameters $_ {
                    param($Section, $Property, $Url, $Warning, $Row, $Other, $Expected)
                    $script:Fixture.Groups += [PSCustomObject]@{
                        id = 'g2'; displayName = 'ZZ-TEST-Sales'; groupTypes = @(); assignedLicenses = @()
                    }
                    $script:RefusedUrl = $Url

                    $report = Get-EntraEnvironmentReport @script:ReportCall

                    $refused = @($report.$Section)[$Row]
                    $null -eq $refused.$Property | Should-BeTrue
                    @($refused.Unread) | Should-BeCollection @($Property)
                    $read = @($report.$Section)[$Other]
                    @($read.$Property) | Should-BeCollection @($Expected)
                    @($read.Unread) | Should-BeCollection -Count 0
                    $readWarnings = @($warnings | Where-Object { "$_" -like '*out of*' })
                    $readWarnings | Should-BeCollection -Count 1
                    "$($readWarnings[0])" | Should-BeLikeString $Warning
                    "$($readWarnings[0])" | Should-BeLikeString '*HTTP 429, refused*'
                }
            }

            It 'takes a 404 for a manager as no manager, without a warning' {
                InModuleScope TestEnvironment {
                    $script:RefusedUrl = '/users/u1/manager*'
                    $script:RefusedStatus = 404

                    $report = Get-EntraEnvironmentReport @script:ReportCall

                    $report.Users[0].Manager | Should-BeNull
                    @($report.Users[0].Unread) | Should-BeCollection -Count 0
                    @($warnings | Where-Object { "$_" -like '*out of*' }) | Should-BeCollection -Count 0
                }
            }

            It 'takes a 404 for a member count as unknown, not as an empty group' {
                InModuleScope TestEnvironment {
                    $script:RefusedUrl = '/groups/g1/members/*'
                    $script:RefusedStatus = 404

                    $report = Get-EntraEnvironmentReport @script:ReportCall

                    $report.Groups[0].DirectMembers | Should-BeNull
                    @($report.Groups[0].Unread) | Should-BeCollection @('DirectMembers')
                    @($warnings | Where-Object { "$_" -like '*direct member count of 1 out of 1*HTTP 404*' }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'keeps a user without a licence as an empty list' {
                InModuleScope TestEnvironment {
                    Mock Invoke-EntraBatch {
                        foreach ($item in @($Request)) {
                            [PSCustomObject]@{
                                Reference = $item.Reference; Success = $true; Status = 200; Error = $null
                                Body = [PSCustomObject]@{ displayName = 'Ada'; licenseAssignmentStates = @() }
                            }
                        }
                    }
                    $script:Fixture.Groups = @()

                    $report = Get-EntraEnvironmentReport -PassThru -WarningAction SilentlyContinue

                    $null -eq $report.Users[0].Licenses | Should-BeFalse
                    @($report.Users[0].Licenses) | Should-BeCollection -Count 0
                }
            }

            It 'reports refused app assignments as unknown with one warning, and the others as read' {
                InModuleScope TestEnvironment {
                    $script:Fixture.Applications = @(foreach ($number in 1..3) {
                            [PSCustomObject]@{
                                id = "a$number"; appId = "app-$number"; displayName = "App $number"; tags = @()
                            }
                        })
                    $script:Fixture.ServicePrincipals = @(foreach ($number in 1..3) {
                            [PSCustomObject]@{ id = "sp$number"; appId = "app-$number" }
                        })
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/appRoleAssignedTo' } {
                        if ($Path -notlike '*/sp3/*') { throw "Too many requests for $Path" }
                        [PSCustomObject]@{ principalDisplayName = 'Ada Whitfield' }
                    }

                    $report = Get-EntraEnvironmentReport @script:ReportCall

                    foreach ($refused in $report.Applications[0], $report.Applications[1]) {
                        $null -eq $refused.Assignments | Should-BeTrue
                        $null -eq $refused.AssignmentCount | Should-BeTrue
                        @($refused.Unread) | Should-BeCollection @('Assignments', 'AssignmentCount')
                    }
                    @($report.Applications[2].Assignments) | Should-BeCollection @('Ada Whitfield')
                    @($report.Applications[2].Unread) | Should-BeCollection -Count 0
                    $assignmentWarnings = @($warnings | Where-Object { "$_" -like '*assignments of*application*' })
                    $assignmentWarnings | Should-BeCollection -Count 1
                    "$($assignmentWarnings[0])" |
                        Should-BeLikeString '*assignments of 2 out of 3 application(s)*First error: *sp1*'
                }
            }

            It 'reports refused role eligibilities as unknown in the counts, on the console and on the page' {
                InModuleScope TestEnvironment {
                    $script:HostLines = [System.Collections.Generic.List[string]]::new()
                    Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }
                    $html = Join-Path -Path $TestDrive -ChildPath 'unread.html'

                    $report = Get-EntraEnvironmentReport -PassThru -WarningAction SilentlyContinue
                    Get-EntraEnvironmentReport -OutputFormat HTML -OutputPath $html -WarningAction SilentlyContinue

                    $null -eq $report.RoleEligibilityCount | Should-BeTrue
                    $null -eq $report.Counts.RoleEligibilities | Should-BeTrue
                    $null -eq $report.RoleEligibilities | Should-BeTrue
                    $lines = @($script:HostLines | Where-Object { $_ -like '*RoleEligibilities*' })
                    $lines | Should-BeCollection -Count 1
                    $lines[0] | Should-BeLikeString '*RoleEligibilities*unknown'
                    $page = [System.IO.File]::ReadAllText($html)
                    $page | Should-MatchString '<h2>RoleEligibilities \(unknown\)</h2>'
                }
            }

            It 'counts the role eligibilities it read, on one console line' {
                InModuleScope TestEnvironment {
                    $script:HostLines = [System.Collections.Generic.List[string]]::new()
                    Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }
                    Mock Get-EntraSeededObject -ParameterFilter { $Type -eq 'RoleEligibilities' } {
                        [PSCustomObject]@{
                            displayName = 'Role'; principalId = 'p1'
                            directoryScopeId = '/'; status = 'Provisioned'
                        }
                    }

                    $report = Get-EntraEnvironmentReport -PassThru -WarningAction SilentlyContinue

                    $report.RoleEligibilityCount | Should-Be 1
                    $report.Counts.RoleEligibilities | Should-Be 1
                    @($report.RoleEligibilities) | Should-BeCollection -Count 1
                    $roleLines = @(0..($script:HostLines.Count - 1) |
                            Where-Object { $script:HostLines[$_] -match '^ +RoleEligibilities +1$' })
                    $roleLines | Should-BeCollection -Count 1
                    # The number to compare it with is on the next line.
                    $script:HostLines[$roleLines[0] + 1] | Should-MatchString '^ +RoleAssignments +'
                }
            }

            It 'prints every value that was not read as unknown on the console' {
                InModuleScope TestEnvironment {
                    $script:RefusedUrl = '*'
                    Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*/appRoleAssignedTo' } {
                        throw 'Too many requests'
                    }
                    $script:HostLines = [System.Collections.Generic.List[string]]::new()
                    Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }

                    Get-EntraEnvironmentReport -WarningAction SilentlyContinue

                    @($script:HostLines | Where-Object { $_ -like '*manager=unknown' }) |
                        Should-BeCollection -Count 2
                    @($script:HostLines | Where-Object { $_ -like '*licence: unknown' }) |
                        Should-BeCollection -Count 2
                    @($script:HostLines | Where-Object { $_ -like '*direct=unknown transitive=unknown*' }) |
                        Should-BeCollection -Count 1
                    @($script:HostLines | Where-Object { $_ -like '*assignments=unknown' }) |
                        Should-BeCollection -Count 1
                }
            }
        }

        It 'requires a path for a file format' {
            InModuleScope TestEnvironment {
                { Get-EntraEnvironmentReport -OutputFormat JSON } | Should-Throw -ExceptionMessage '*-OutputPath*'
            }
        }
    }
}
