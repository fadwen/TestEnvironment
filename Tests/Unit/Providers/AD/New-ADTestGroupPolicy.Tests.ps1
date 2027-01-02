#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the companion deny-logon Group Policy.

    The things worth pinning down here are all about blast radius rather than mechanics.
    A GPO is a domain object that lives outside OU=TestData, and deleting one is not
    recoverable, so these assert that the policy is scoped to the test devices, that it is
    marked as test data, and that a teardown will not touch a policy this module did not
    create.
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
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ForeignComment'
        )
    }
}


Describe 'New-ADTestGroupPolicy' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            Mock Import-Module { }
            Mock Get-ADOrganizationalUnit {
                [PSCustomObject]@{ DistinguishedName = 'OU=Devices,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
            }
            Mock Get-ADUser {
                @(
                    [PSCustomObject]@{
                        SamAccountName = 'svc-a'
                        SID = [PSCustomObject]@{ Value = 'S-1-5-21-1-1-1-1001' }
                    }
                    [PSCustomObject]@{
                        SamAccountName = 'svc-b'
                        SID = [PSCustomObject]@{ Value = 'S-1-5-21-1-1-1-1002' }
                    }
                )
            }
            Mock Get-GPO { $null }
            Mock New-GPO { [PSCustomObject]@{ Id = [guid]'11111111-2222-3333-4444-555555555555' } }
            Mock Get-GPInheritance { [PSCustomObject]@{ GpoLinks = @() } }
            Mock New-GPLink { }
            Mock Set-ADTestPolicyUserRight { }
        }
    }

    Context 'Core Functionality' {

        Context 'Scope is limited to the test data' {

            It 'links to the test Devices OU and nowhere else' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    $null = New-ADTestGroupPolicy

                    Should-Invoke New-GPLink -Times 1 -Exactly
                    Should-Invoke New-GPLink -ParameterFilter {
                        $Target -eq 'OU=Devices,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                    } -Times 1 -Exactly
                }
            }

            It 'never links at the domain root' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    $null = New-ADTestGroupPolicy
                    Should-NotInvoke New-GPLink -ParameterFilter { $Target -eq 'DC=contoso,DC=com' }
                }
            }

            It 'names only accounts from the test ServiceAccounts OU' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    $null = New-ADTestGroupPolicy
                    Should-Invoke Get-ADUser -ParameterFilter {
                        $SearchBase -eq 'OU=ServiceAccounts,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                    } -Times 1 -Exactly
                }
            }
        }

        Context 'The policy is identifiable as test data' {

            It 'creates it with the test name' {
                InModuleScope TestEnvironment {
                    $null = New-ADTestGroupPolicy
                    Should-Invoke New-GPO -ParameterFilter {
                        $Name -eq 'ZZ-TEST-Deny Service Account Logon'
                    } -Times 1 -Exactly
                }
            }

            It 'stamps the marker into the comment, which teardown matches on' {
                InModuleScope TestEnvironment {
                    $setting = Get-ADTestPolicySetting -DomainDN 'DC=contoso,DC=com'
                    $setting | Should-HaveType 'ADTestPolicySetting'
                    $marker = $setting.Marker
                    $null = New-ADTestGroupPolicy
                    Should-Invoke New-GPO -ParameterFilter { $Comment -like "*$marker*" } -Times 1 -Exactly
                }
            }

            It 'returns one ADTestGroupPolicyResult naming the policy with -PassThru' {
                InModuleScope TestEnvironment {
                    $result = @(New-ADTestGroupPolicy -PassThru)

                    $result | Should-BeCollection -Count 1
                    $result[0] | Should-HaveType 'ADTestGroupPolicyResult'
                    $result[0].Name | Should-Be 'ZZ-TEST-Deny Service Account Logon'
                }
            }
        }

        Context 'Rights that are actually assigned' {

            It 'writes all three deny-logon rights' {
                InModuleScope TestEnvironment {
                    $null = New-ADTestGroupPolicy
                    Should-Invoke Set-ADTestPolicyUserRight -ParameterFilter {
                        $Right -contains 'SeDenyInteractiveLogonRight' -and
                        $Right -contains 'SeDenyRemoteInteractiveLogonRight' -and
                        $Right -contains 'SeDenyNetworkLogonRight'
                    } -Times 1 -Exactly
                }
            }

            It 'reports how many accounts were named' {
                InModuleScope TestEnvironment {
                    $result = New-ADTestGroupPolicy -PassThru
                    $result.AccountCount | Should-Be 2
                }
            }
        }

        Context 'Preconditions' {

            It 'does nothing when the link target OU is missing' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { $null }

                    $result = New-ADTestGroupPolicy -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke New-GPO
                    $result.Created | Should-BeFalse
                }
            }

            It 'does nothing when there are no service accounts to name' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }

                    $result = New-ADTestGroupPolicy -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke New-GPO
                    Should-NotInvoke Set-ADTestPolicyUserRight
                    $result.Created | Should-BeFalse
                }
            }

            It 'reuses an existing policy rather than creating a second one' {
                InModuleScope TestEnvironment {
                    Mock Get-GPO {
                        [PSCustomObject]@{
                            Id = [guid]'99999999-9999-9999-9999-999999999999'
                            Description = (Get-ADTestPolicySetting -DomainDN 'DC=contoso,DC=com').Comment
                        }
                    }

                    $null = New-ADTestGroupPolicy

                    Should-NotInvoke New-GPO
                    Should-Invoke Set-ADTestPolicyUserRight -Times 1 -Exactly -ParameterFilter {
                        $PolicyId -eq [guid]'99999999-9999-9999-9999-999999999999'
                    }
                }
            }

            It 'names the policy in a preview of a domain that has no seed yet, and warns of nothing' {
                # What if lines go to the host itself, which a transcript records and no redirection does.
                $transcriptPath = Join-Path -Path $TestDrive -ChildPath 'policy-preview.txt'
                InModuleScope TestEnvironment -Parameters @{ TranscriptPath = $transcriptPath } {
                    param($TranscriptPath)
                    Mock Get-ADOrganizationalUnit { }
                    Mock Get-ADUser { }

                    $null = Start-Transcript -LiteralPath $TranscriptPath -Force
                    try {
                        $result = New-ADTestGroupPolicy -PassThru -WhatIf
                    } finally {
                        $null = Stop-Transcript
                    }

                    # A transcript breaks a line at the width of the console.
                    $text = [System.IO.File]::ReadAllText($TranscriptPath) -replace '\s+', ' '
                    $text | Should-BeLikeString ('*"Create Group Policy object" on target ' +
                        '"ZZ-TEST-Deny Service Account Logon"*')
                    @($result.Warnings).Count | Should-Be 0
                    $result.Created | Should-BeFalse
                    Should-NotInvoke New-GPO
                }
            }

            It 'previews a policy that exists, and its link only when it has none: <Case>' -ForEach @(
                @{ Case = 'linked'; IsLinked = $true; HasUnit = $true; LinkLines = 0 }
                @{ Case = 'not linked'; IsLinked = $false; HasUnit = $true; LinkLines = 1 }
                @{ Case = 'without the unit to link it to'; IsLinked = $false; HasUnit = $false; LinkLines = 1 }
            ) {
                $case = @{
                    TranscriptPath = Join-Path -Path $TestDrive -ChildPath 'policy-there.txt'
                    IsLinked = $IsLinked; HasUnit = $HasUnit; LinkLines = $LinkLines
                }
                InModuleScope TestEnvironment -Parameters $case {
                    param($TranscriptPath, $IsLinked, $HasUnit, $LinkLines)
                    $setting = Get-ADTestPolicySetting -DomainDN 'DC=contoso,DC=com'
                    Mock Get-GPO { [PSCustomObject]@{ Id = [guid]::NewGuid(); Description = $setting.Comment } }
                    if (-not $HasUnit) { Mock Get-ADOrganizationalUnit { } }
                    $link = [PSCustomObject]@{ DisplayName = $setting.Name }
                    Mock Get-GPInheritance {
                        if (-not $HasUnit) { throw 'There is no such unit.' }
                        [PSCustomObject]@{ GpoLinks = @($link | Where-Object { $IsLinked }) }
                    }
                    Mock Write-TestInformation { }
                    Mock Write-TestMessage { }

                    $null = Start-Transcript -LiteralPath $TranscriptPath -Force
                    try {
                        $result = New-ADTestGroupPolicy -PassThru -WhatIf
                    } finally {
                        $null = Stop-Transcript
                    }

                    # A transcript breaks a line at the width of the console.
                    $text = [System.IO.File]::ReadAllText($TranscriptPath) -replace '\s+', ' '
                    [regex]::Matches($text, '"Link GPO ').Count | Should-Be $LinkLines
                    [regex]::Matches($text, '"Write deny-logon user rights"').Count | Should-Be 1
                    [regex]::Matches($text, '"Create Group Policy object"').Count | Should-Be 0
                    $result.Linked | Should-Be $IsLinked
                    @($result.Errors).Count | Should-Be 0
                    Should-NotInvoke New-GPLink
                    Should-NotInvoke Set-ADTestPolicyUserRight
                    # These say what a run has done.
                    Should-NotInvoke Write-TestInformation
                    Should-NotInvoke Write-TestMessage -ParameterFilter { $Message -like 'Denying logon to *' }
                }
            }

            It 'does not create the policy under -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = New-ADTestGroupPolicy -WhatIf

                    Should-NotInvoke New-GPO
                    Should-NotInvoke New-GPLink
                    Should-NotInvoke Set-ADTestPolicyUserRight
                }
            }
        }

        Context 'A policy of the seed name that this module did not create' {

            It 'is neither linked nor written, and is reported, under <Preference> with <Case>' -Tag 'Safety' -ForEach @(
                @{ Preference = 'Stop'; Case = 'another comment'; Description = 'Baseline for the file servers' }
                @{ Preference = 'Continue'; Case = 'another comment'; Description = 'Baseline for the file servers' }
                @{ Preference = 'Continue'; Case = 'no comment'; Description = $null }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference; Description = $Description } {
                    param($Preference, $Description)
                    $script:ForeignComment = $Description
                    Mock Get-GPO {
                        [PSCustomObject]@{
                            Id = [guid]'99999999-9999-9999-9999-999999999999'
                            Description = $script:ForeignComment
                        }
                    }
                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    $errorsSeen = $null
                    try {
                        $policyArgs = @{
                            PassThru = $true
                            ErrorAction = $Preference
                            ErrorVariable = 'errorsSeen'
                        }
                        # The errors are merged into the output, so the order is read from what arrived
                        # and none of them reaches the console of a run that passes.
                        New-ADTestGroupPolicy @policyArgs 2>&1 | ForEach-Object { $received.Add($_) }
                    } catch {
                        $caught = $_
                    }

                    Should-NotInvoke New-GPO
                    Should-NotInvoke New-GPLink
                    Should-NotInvoke Set-ADTestPolicyUserRight
                    $written = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                    $written | Should-BeCollection -Count 1
                    # The result came before any error.
                    $received[0] | Should-Be $written[0]
                    $received[0].Linked | Should-BeFalse
                    @($received[0].Errors) | Should-BeCollection -Count 1
                    $seen = if ($Preference -eq 'Stop') { @($caught) } else { @($errorsSeen) }
                    $seen | Should-BeCollection -Count 1
                    $seen[0].FullyQualifiedErrorId | Should-BeLikeString 'ADTestGroupPolicyNotOwned*'
                }
            }
        }

        Context 'A lookup that did not answer' {

            It 'creates, links and writes nothing when <Command> fails' -ForEach @(
                @{ Command = 'Get-GPO' }
                @{ Command = 'Get-ADOrganizationalUnit' }
                @{ Command = 'Get-ADUser' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                    param($Command)
                    # Reported without ending, as the cmdlets do, so the call needs Stop to see it.
                    Mock $Command { Write-Error 'the server is not operational' }

                    $result = New-ADTestGroupPolicy -PassThru -ErrorAction Continue 2>$null

                    Should-NotInvoke New-GPO
                    Should-NotInvoke New-GPLink
                    Should-NotInvoke Set-ADTestPolicyUserRight
                    @($result.Errors) | Should-BeCollection -Count 1
                    $result.Errors[0] | Should-BeLikeString '*the server is not operational*'
                    @($result.Warnings) | Should-BeCollection -Count 0
                }
            }

            It 'neither links nor writes the policy when the links cannot be read' {
                InModuleScope TestEnvironment {
                    Mock Get-GPInheritance { Write-Error 'the server is not operational' }

                    $result = New-ADTestGroupPolicy -PassThru -ErrorAction Continue 2>$null

                    Should-NotInvoke New-GPLink
                    $result.Linked | Should-BeFalse
                    @($result.Errors) | Should-BeCollection -Count 1
                }
            }

            It 'takes an error that says <Command> found nothing as nothing there' -ForEach @(
                @{ Command = 'Get-GPO'; Creates = 1; Warnings = 0 }
                @{ Command = 'Get-ADOrganizationalUnit'; Creates = 0; Warnings = 1 }
                @{ Command = 'Get-ADUser'; Creates = 0; Warnings = 1 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Command = $Command; Creates = $Creates; Expected = $Warnings } {
                    param($Command, $Creates, $Expected)
                    Mock $Command { Write-Error 'not found' -Category ObjectNotFound }

                    $result = New-ADTestGroupPolicy -PassThru -ErrorAction Continue -WarningAction SilentlyContinue

                    Should-Invoke New-GPO -Times $Creates -Exactly
                    @($result.Errors) | Should-BeCollection -Count 0
                    @($result.Warnings) | Should-BeCollection -Count $Expected
                }
            }
        }

        Context 'A policy that could not be written' {

            It 'writes its result and then one error, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                # The error was written in process and the result in end, so under Stop the
                # caller got the error and no result (#311).
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Set-ADTestPolicyUserRight { throw 'access denied to SYSVOL' }
                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    $errorsSeen = $null
                    try {
                        $policyArgs = @{
                            PassThru = $true
                            ErrorAction = $Preference
                            ErrorVariable = 'errorsSeen'
                        }
                        # The errors are merged into the output, so the order is read from what arrived
                        # and none of them reaches the console of a run that passes.
                        New-ADTestGroupPolicy @policyArgs 2>&1 | ForEach-Object { $received.Add($_) }
                    } catch {
                        $caught = $_
                    }

                    $written = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                    $written | Should-BeCollection -Count 1
                    # The result came before any error.
                    $received[0] | Should-Be $written[0]
                    $received[0].Linked | Should-BeTrue
                    @($received[0].Errors) | Should-BeCollection -Count 1
                    # The variable also holds the exception the step caught. Under Stop the
                    # step's own error ends the call and reaches the catch instead.
                    $seen = @($errorsSeen)
                    if ($Preference -eq 'Stop') {
                        $caught | Should-NotBeNull
                        $seen = @($seen) + @($caught)
                    } else {
                        $caught | Should-BeNull
                    }
                    $seen = @($seen |
                            Where-Object -Property FullyQualifiedErrorId -Like -Value 'ADTestGroupPolicyNotCreated*')
                    $seen | Should-BeCollection -Count 1
                    "$($seen[0])" | Should-BeLikeString '*access denied to SYSVOL'
                }
            }
        }
    }
}
