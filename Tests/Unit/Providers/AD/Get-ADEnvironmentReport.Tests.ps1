#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The Active Directory report had three file writers of its own, fifteen hundred lines that
    exported whole ADUser objects and named their files differently from every other provider.
    It now projects each object to the columns a reader wants, returns the one report shape, and
    writes its files through the one writer. These pin the shape and the files, that every search
    stays under the seed OU, that the report reads only the properties it shows, and that a file
    format with no path is refused rather than defaulted to a timestamped name in the current
    directory.

    Everything is mocked. The directory is never reached.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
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
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @('FailingBase', 'HostLines')
    }
}


Describe 'Get-ADEnvironmentReport' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            $root = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
            Mock Get-ADOrganizationalUnit { @([PSCustomObject]@{ Name = 'Users'; DistinguishedName = "OU=Users,$root"; Description = 'x'; ProtectedFromAccidentalDeletion = $true }) }
            Mock Get-ADUser {
                if ($SearchBase -like 'OU=Users,*') {
                    return @([PSCustomObject]@{ Name = ('Jos' + [string][char]0xE9 + ' Ni' + [string][char]0xF1 + 'o'); SamAccountName = 'josen'; UserPrincipalName = 'josen@contoso.com'; DisplayName = 'x'; Department = 'Engineering'; Title = 'Engineer'; Office = 'SEA'; Enabled = $true; Manager = $null; Description = ''; DistinguishedName = "CN=x,OU=Engineering,OU=Users,$root"; ObjectGUID = 'guid'; SID = 'S-1' })
                }
                @([PSCustomObject]@{ Name = 'SQL Service'; SamAccountName = 'svc-sql'; Description = 'y'; Enabled = $true; ServicePrincipalNames = @('MSSQLSvc/a', 'MSSQLSvc/b'); TrustedForDelegation = $false; DistinguishedName = "CN=SQL Service,OU=ServiceAccounts,$root" })
            }
            Mock Get-ADComputer { @([PSCustomObject]@{ Name = 'ZZ-TEST-SEA-ENG-001'; OperatingSystem = 'Windows 11'; OperatingSystemVersion = '10.0'; Enabled = $true; Description = ''; DistinguishedName = "CN=ZZ-TEST-SEA-ENG-001,OU=Devices,$root" }) }
            Mock Get-ADGroup { @([PSCustomObject]@{ Name = 'ZZ-TEST-Engineering'; GroupScope = 'Global'; GroupCategory = 'Security'; Description = 'z'; DistinguishedName = "CN=ZZ-TEST-Engineering,OU=Groups,$root" }) }
            Mock Get-ADGroupMember { @([PSCustomObject]@{ Name = 'x'; objectClass = 'user'; DistinguishedName = "CN=x,OU=Engineering,OU=Users,$root"; SamAccountName = 'josen' }) }
        }
    }

    Context 'Core Functionality' {

        It 'returns the shared report shape with -PassThru, projected to the columns it shows, reading only those properties under the seed OU' {
            InModuleScope TestEnvironment {
                $report = Get-ADEnvironmentReport -PassThru

                $report | Should-HaveType 'ADEnvironmentReport'
                $report.PSObject.TypeNames[0] | Should-Be 'ADEnvironmentReport'
                $report.PSObject.TypeNames[1] | Should-Be 'TestEnvironmentReport'
                $report.Provider | Should-Be 'AD'
                $report.Target | Should-Be 'contoso.com'
                @($report.Sections) | Should-BeCollection @('OrganizationalUnits', 'Users', 'ServiceAccounts', 'Devices', 'Groups', 'GroupMembers')
                $report.Counts.Users | Should-Be 1
                $report.Counts.GroupMembers | Should-Be 1
                $report.Groups[0].MemberCount | Should-Be 1
                @($report.Users[0].PSObject.Properties.Name) | Should-NotContainCollection @('ObjectGUID', 'SID')
                @($report.ServiceAccounts[0].ServicePrincipalNames).Count | Should-Be 2

                Should-Invoke Get-ADUser -Times 2 -Exactly -ParameterFilter { $SearchBase -like '*OU=ZZ-TEST-TestData,DC=contoso,DC=com' -and @($Properties) -notcontains '*' }
                Should-Invoke Get-ADComputer -Times 1 -Exactly -ParameterFilter { $SearchBase -eq 'OU=Devices,OU=ZZ-TEST-TestData,DC=contoso,DC=com' -and @($Properties) -notcontains '*' }
                Should-Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter { $SearchBase -eq 'OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com' -and @($Properties) -notcontains '*' }
            }
        }

        It 'writes every file format as UTF-8 through the shared writer, and puts nothing on the pipeline without -PassThru' {
            InModuleScope TestEnvironment {
                (Get-ADEnvironmentReport) | Should-BeNull

                $jose = 'Jos' + [string][char]0xE9
                $json = Join-Path -Path $TestDrive -ChildPath 'r.json'
                Get-ADEnvironmentReport -OutputFormat JSON -OutputPath $json
                [System.IO.File]::ReadAllText($json, [System.Text.Encoding]::UTF8) | Should-MatchString ([regex]::Escape($jose))

                $folder = Join-Path -Path $TestDrive -ChildPath 'csv'
                Get-ADEnvironmentReport -OutputFormat CSV -OutputPath $folder
                @(Get-ChildItem $folder -Filter 'ADLab*.csv').Name | Sort-Object | Should-BeCollection @('ADLabDevices.csv', 'ADLabGroupMembers.csv', 'ADLabGroups.csv', 'ADLabOrganizationalUnits.csv', 'ADLabServiceAccounts.csv', 'ADLabUsers.csv')
                (Import-Csv (Join-Path -Path $folder -ChildPath 'ADLabServiceAccounts.csv') -Encoding UTF8)[0].ServicePrincipalNames | Should-Be 'MSSQLSvc/a; MSSQLSvc/b'

                $html = Join-Path -Path $TestDrive -ChildPath 'r.html'
                Get-ADEnvironmentReport -OutputFormat HTML -OutputPath $html
                $page = [System.IO.File]::ReadAllText($html, [System.Text.Encoding]::UTF8)
                $page | Should-MatchString '<h2>Users \(1\)</h2>'
                $page | Should-MatchString 'Domain contoso.com'
            }
        }
    }

    Context 'Error Handling' {

        It 'reports <Section> as unknown, not as none, when its listing fails' -ForEach @(
            @{ Section = 'OrganizationalUnits'; Command = 'Get-ADOrganizationalUnit'; Container = '' }
            @{ Section = 'Users'; Command = 'Get-ADUser'; Container = 'OU=Users,' }
            @{ Section = 'ServiceAccounts'; Command = 'Get-ADUser'; Container = 'OU=ServiceAccounts,' }
            @{ Section = 'Devices'; Command = 'Get-ADComputer'; Container = 'OU=Devices,' }
            @{ Section = 'Groups'; Command = 'Get-ADGroup'; Container = 'OU=Groups,' }
        ) {
            $case = @{ Section = $Section; Command = $Command; Container = $Container }
            InModuleScope TestEnvironment -Parameters $case {
                param($Section, $Command, $Container)
                $script:FailingBase = "${Container}OU=ZZ-TEST-TestData,DC=contoso,DC=com"
                Mock $Command { throw 'The server has rejected the client credentials.' } -ParameterFilter {
                    $SearchBase -eq $script:FailingBase
                }
                $script:HostLines = [System.Collections.Generic.List[string]]::new()
                Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }

                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $report = Get-ADEnvironmentReport -PassThru @quiet

                # Without its groups the members are unknown as well.
                $unknown = @($Section; if ($Section -eq 'Groups') { 'GroupMembers' })
                foreach ($name in $report.Sections) {
                    ($null -eq $report.Counts.$name) | Should-Be ($unknown -contains $name)
                    ($null -eq $report.$name) | Should-Be ($unknown -contains $name)
                }
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '*reported as unknown: The server has rejected*'
                @($script:HostLines | Where-Object { $_ -eq "Total ${Section}: unknown" }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'reports a section as empty, without a warning, when its organizational unit does not exist' {
            InModuleScope TestEnvironment {
                Mock Get-ADComputer {
                    Write-Error -Message 'Directory object not found' -Category ObjectNotFound -ErrorAction Stop
                }

                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $report = Get-ADEnvironmentReport -PassThru @quiet

                $report.Counts.Devices | Should-Be 0
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        It 'reports the members of a group that could not be read as unknown, and those of the others' {
            InModuleScope TestEnvironment {
                $root = 'OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                Mock Get-ADGroup {
                    foreach ($name in 'Read', 'Refused', 'Refused too') {
                        [PSCustomObject]@{
                            Name = $name; GroupScope = 'Global'; GroupCategory = 'Security'; Description = ''
                            DistinguishedName = "CN=$name,$root"
                        }
                    }
                }
                Mock Get-ADGroupMember {
                    Write-Error -Message "Refused for $Identity" -ErrorAction $ErrorActionPreference
                } -ParameterFilter { $Identity -like 'CN=Refused*' }
                $script:HostLines = [System.Collections.Generic.List[string]]::new()
                Mock Write-TestInformation { $script:HostLines.Add([string]$MessageData) }

                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $report = Get-ADEnvironmentReport -PassThru @quiet

                $report.Groups | Should-BeCollection -Count 3
                $report.Groups[0].MemberCount | Should-Be 1
                @($report.Groups[0].Unread) | Should-BeCollection -Count 0
                $null -eq $report.Groups[1].MemberCount | Should-BeTrue
                @($report.Groups[1].Unread) | Should-BeCollection @('MemberCount')
                # The rows that were read stay, and a number for them would be taken for the whole.
                $null -eq $report.Counts.GroupMembers | Should-BeTrue
                @($report.GroupMembers.GroupName) | Should-BeCollection @('Read', 'Refused', 'Refused too')
                @($report.GroupMembers[0].Unread) | Should-BeCollection -Count 0
                @($report.GroupMembers[1].Unread) | Should-ContainCollection 'MemberName'
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" |
                    Should-BeLikeString 'Could not read the members of 2 out of 3 group(s)*CN=Refused,*'
                ($script:HostLines -join "`n") | Should-MatchString 'Refused +Global +unknown'
                $script:HostLines | Should-ContainCollection 'Total GroupMembers: unknown'
            }
        }

        It 'requires a path for a file format' {
            InModuleScope TestEnvironment {
                { Get-ADEnvironmentReport -OutputFormat JSON } | Should-Throw -ExceptionMessage '*-OutputPath*'
            }
        }
    }
}
