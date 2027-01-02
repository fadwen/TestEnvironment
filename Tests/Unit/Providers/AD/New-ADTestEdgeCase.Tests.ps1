#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What the edge cases take for their own. Their policy is the one object outside the seed OU, so the
    tag in adminDescription is all that proves the module made it, and teardown deletes every policy
    that carries the tag. Everything else is found by an account name that is unique in the domain,
    so a group, user or computer of that name outside OU=EdgeCases is somebody else's. A tag, a member
    or an attribute written to an object of somebody else is the fault these tests look for.
#>

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs. .NET makes a security identifier
    # on Windows only, and nothing can stand in for the type.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
    $script:RefusedCase = @(
        @{ EdgeCase = 'AclDelegation'; Command = 'Get-Acl' }
        @{ EdgeCase = 'AclDelegation'; Command = 'Set-Acl' }
        @{ EdgeCase = 'OrphanedSid'; Command = 'Get-Acl' }
        @{ EdgeCase = 'OrphanedSid'; Command = 'Set-Acl' }
    )
}

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Stubs/Add-ADTestStubPath.ps1')

    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ExistingPolicy', 'Holder', 'PolicyDN', 'RefusedArgument'
        )
    }
}


Describe 'New-ADTestEdgeCase' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            # The seed's own OU is there, and the ones the edge cases ask for are not.
            Mock Get-ADOrganizationalUnit {
                if ("$Filter" -eq "DistinguishedName -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'") {
                    [PSCustomObject]@{ DistinguishedName = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                }
            }
            Mock New-ADOrganizationalUnit { }
            Mock Get-ADDomain { [PSCustomObject]@{ DomainSID = [PSCustomObject]@{ Value = 'S-1-5-21-1-2-3' } } }
            Mock Get-ADComputer { [PSCustomObject]@{ DistinguishedName = "CN=$Identity,OU=EdgeCases" } }
            Mock Get-ADUser {
                [PSCustomObject]@{ DistinguishedName = "CN=$Identity,OU=EdgeCases"; userAccountControl = 512 }
            }
            Mock Get-Acl {
                [PSCustomObject]@{ } | Add-Member -MemberType ScriptMethod -Name AddAccessRule -Value { } -PassThru
            }
            Mock Set-Acl { }
            Mock New-ADObject { }
            Mock New-ADUser { }
            Mock Set-ADUser { }
            Mock Get-ADGroup {
                [PSCustomObject]@{
                    Name = 'A group'; DistinguishedName = "CN=$Identity,OU=EdgeCases"
                    SID = 'S-1-5-21-1-2-3-1105'; member = @()
                }
            }
            Mock Set-ADGroup { }
            Mock New-ADComputer { }
            Mock New-ADGroup { }
            Mock Add-ADGroupMember { }
            Mock New-ADFineGrainedPasswordPolicy { }
            Mock Add-ADFineGrainedPasswordPolicySubject { }
            Mock Set-ADObject { }

            # What the domain holds, with a policy of the name the edge case uses when a test sets one.
            $script:PolicyDN = 'CN=EdgeCase Short Expiry,CN=Password Settings Container,CN=System,DC=contoso,DC=com'
            $script:ExistingPolicy = $null
            Mock Get-ADFineGrainedPasswordPolicy { $script:ExistingPolicy }

            # The objects that hold one of the account names, as account name and distinguished name.
            $script:Holder = @{}
            Mock Get-ADObject {
                if ($Identity) { return $script:ExistingPolicy }
                if ("$Filter" -match "^SamAccountName -eq '(.+)'$") {
                    $dn = $script:Holder[$Matches[1]]
                    if ($dn) { return [PSCustomObject]@{ DistinguishedName = $dn } }
                    return
                }
                # The contact, which no earlier run has made.
                if ("$Filter" -like 'DistinguishedName -eq*') { return }
                [PSCustomObject]@{
                    DistinguishedName = 'CN=EdgeCase User,OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                    adminDescription = $null
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the policy with the seed tag on it, applies it and returns no error' {
            InModuleScope TestEnvironment {
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction Stop

                Should-Invoke New-ADFineGrainedPasswordPolicy -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'EdgeCase Short Expiry' -and $OtherAttributes.adminDescription -eq 'ZZ-TEST-seed'
                }
                Should-Invoke Add-ADFineGrainedPasswordPolicySubject -Times 1 -Exactly -ParameterFilter {
                    $Identity -eq 'EdgeCase Short Expiry' -and $Subjects -eq 'EdgeCaseFgppSubjects'
                }
                Should-Invoke New-ADGroup -Times 1 -Exactly -ParameterFilter {
                    $SamAccountName -eq 'EdgeCaseFgppSubjects' -and $GroupScope -eq 'Global' -and
                    $Path -eq 'OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                }
                $result.Errors | Should-BeCollection -Count 0
                @($result.Created) | Should-BeCollection -Count 1
            }
        }

        It 'uses the policy, the group and the user of an earlier run again' {
            InModuleScope TestEnvironment {
                $edgeRoot = 'OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                $script:Holder['EdgeCaseFgppSubjects'] = "CN=EdgeCase FGPP Subjects,$edgeRoot"
                $script:Holder['EdgeCaseFgppUser'] = "CN=EdgeCase FGPP User,$edgeRoot"
                $script:ExistingPolicy = [PSCustomObject]@{
                    DistinguishedName = $script:PolicyDN; adminDescription = 'ZZ-TEST-seed'
                }
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction Stop

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                Should-NotInvoke New-ADGroup
                Should-NotInvoke New-ADUser
                Should-Invoke Add-ADFineGrainedPasswordPolicySubject -Times 1 -Exactly
                $result.Errors | Should-BeCollection -Count 0
            }
        }

        It 'still tags what it made under the edge case OU' {
            InModuleScope TestEnvironment {
                New-ADTestEdgeCase -EdgeCase 'MissingUpn' -Confirm:$false -ErrorAction Stop

                Should-Invoke Get-ADObject -Times 1 -Exactly -ParameterFilter {
                    $SearchBase -eq 'OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                }
                Should-Invoke Set-ADObject -Times 1 -Exactly -ParameterFilter {
                    $Identity -like 'CN=EdgeCase User,*' -and $Replace.adminDescription -eq 'ZZ-TEST-seed'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'leaves a policy without the tag alone and reports it, under <Preference>' -ForEach @(
            @{ Preference = 'Stop'; Throws = $true; Written = 0 }
            @{ Preference = 'Continue'; Throws = $false; Written = 1 }
            @{ Preference = 'SilentlyContinue'; Throws = $false; Written = 0 }
        ) {
            $case = @{ Preference = $Preference; Throws = $Throws; Written = $Written }
            InModuleScope TestEnvironment -Parameters $case {
                param($Preference, $Throws, $Written)
                $script:ExistingPolicy = [PSCustomObject]@{
                    DistinguishedName = $script:PolicyDN; adminDescription = 'made by the help desk'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                $caseArgs = @{
                    EdgeCase = 'FineGrainedPolicy', 'MissingUpn'
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = $Preference
                }
                try {
                    New-ADTestEdgeCase @caseArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                Should-NotInvoke Add-ADFineGrainedPasswordPolicySubject
                Should-NotInvoke New-ADGroup
                Should-NotInvoke Set-ADObject -ParameterFilter { $Identity -eq $script:PolicyDN }

                # The result comes first, with the other edge case in it, and then the one error.
                ($null -ne $caught) | Should-Be $Throws
                if ($Throws) {
                    $caught.FullyQualifiedErrorId | Should-BeLikeString 'ADTestPasswordPolicyNotOwned*'
                }
                $received[0] | Should-HaveType 'ADTestEdgeCaseResult'
                @($received[0].Created | ForEach-Object { $_.EdgeCase }) | Should-ContainCollection 'MissingUpn'
                $received[0].Errors | Should-BeCollection -Count 1
                $received[0].Errors[0] | Should-BeLikeString 'FineGrainedPolicy: *does not carry ZZ-TEST-seed*'
                $errors = @($received | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count $Written
            }
        }

        It 'neither tags nor looks for that policy when another edge case is asked for' {
            InModuleScope TestEnvironment {
                $script:ExistingPolicy = [PSCustomObject]@{
                    DistinguishedName = $script:PolicyDN; adminDescription = $null
                }
                New-ADTestEdgeCase -EdgeCase 'MissingUpn' -Confirm:$false -ErrorAction Stop

                Should-NotInvoke Get-ADFineGrainedPasswordPolicy
                Should-NotInvoke Set-ADObject -ParameterFilter { $Identity -eq $script:PolicyDN }
            }
        }

        It 'makes no policy, and says why, when the policies could not be read' {
            InModuleScope TestEnvironment {
                Mock Get-ADFineGrainedPasswordPolicy { Write-Error 'The server is not operational.' }
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction SilentlyContinue

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                $result.Errors | Should-BeCollection -Count 1
                $result.Errors[0] | Should-Be 'FineGrainedPolicy: The server is not operational.'
            }
        }

        It 'makes every edge case with nothing in the way, and reports none' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $result = New-ADTestEdgeCase -PassThru -Confirm:$false -ErrorAction Stop

                $result.Errors | Should-BeCollection -Count 0
                @($result.Created | ForEach-Object { $_.EdgeCase } | Select-Object -Unique) |
                    Should-BeCollection -Count 11
            }
        }

        It 'reports <EdgeCase> as failed, and does not list <Lost> as created, when <Command> is refused' -ForEach @(
            @{ EdgeCase = 'FineGrainedPolicy'; Command = 'New-ADFineGrainedPasswordPolicy' }
            @{ EdgeCase = 'FineGrainedPolicy'; Command = 'Add-ADFineGrainedPasswordPolicySubject' }
            @{ EdgeCase = 'FineGrainedPolicy'; Command = 'New-ADGroup' }
            @{ EdgeCase = 'FineGrainedPolicy'; Command = 'New-ADUser' }
            @{ EdgeCase = 'FineGrainedPolicy'; Command = 'Add-ADGroupMember' }
            @{ EdgeCase = 'AclDelegation'; Command = 'Get-ADGroup' }
            @{ EdgeCase = 'OrphanedSid'; Command = 'Get-ADDomain' }
            @{ EdgeCase = 'OrphanedSid'; Command = 'Get-ADGroup' }
            @{ EdgeCase = 'LegacyEncryption'; Command = 'Set-ADUser'; Target = 'EdgeCaseKerbRc4' }
            # The five accounts before this one were made, and are listed.
            @{ EdgeCase = 'LegacyEncryption'; Command = 'Get-ADUser'; Lost = 'EdgeCaseKerbDesOnly' }
            @{
                EdgeCase = 'LegacyEncryption'; Command = 'Set-ADUser'
                Target = 'EdgeCaseKerbDesOnly'; Lost = 'EdgeCaseKerbDesOnly'
            }
            @{ EdgeCase = 'CommaName'; Command = 'Add-ADGroupMember'; Target = 'EdgeCaseCommaUser' }
            @{ EdgeCase = 'CommaName'; Command = 'Add-ADGroupMember'; Target = 'EdgeCaseCommaChild' }
            @{ EdgeCase = 'MixedMembership'; Command = 'New-ADComputer' }
            @{ EdgeCase = 'MixedMembership'; Command = 'New-ADObject' }
            @{ EdgeCase = 'MixedMembership'; Command = 'Get-ADObject'; Target = 'EdgeCase Contact' }
            @{ EdgeCase = 'MixedMembership'; Command = 'Get-ADComputer' }
            @{ EdgeCase = 'MixedMembership'; Command = 'Get-ADUser' }
            @{ EdgeCase = 'MixedMembership'; Command = 'Add-ADGroupMember' }
            @{ EdgeCase = 'MixedMembership'; Command = 'Get-ADGroup' }
            @{ EdgeCase = 'MixedMembership'; Command = 'Set-ADObject'; Target = 'EdgeCaseMixedMembers' }
            @{ EdgeCase = 'GovernanceAttribute'; Command = 'Set-ADGroup' }
        ) {
            $case = @{ EdgeCase = $EdgeCase; Command = $Command; Target = "$Target"; Lost = "$Lost" }
            InModuleScope TestEnvironment -Parameters $case {
                param($EdgeCase, $Command, $Target, $Lost)
                # Only the call whose arguments name the target is refused; without one, every call.
                $script:RefusedArgument = $Target
                Mock $Command { Write-Error 'Access is denied.' } -ParameterFilter {
                    "$($PesterBoundParameters.Values)".Contains($script:RefusedArgument)
                }
                $result = New-ADTestEdgeCase -EdgeCase $EdgeCase -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                $result.Errors | Should-BeCollection -Count 1
                $result.Errors[0] | Should-Be "${EdgeCase}: Access is denied."
                @($result.Created | Where-Object { $_.Detail.Contains($Lost) }) | Should-BeCollection -Count 0
            }
        }

        It 'reports <EdgeCase> as failed, and not as created, when <Command> is refused' -ForEach (
            $script:RefusedCase
        ) -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment -Parameters @{ EdgeCase = $EdgeCase; Command = $Command } {
                param($EdgeCase, $Command)
                Mock $Command { Write-Error 'Access is denied.' }
                $runArgs = @{
                    EdgeCase = $EdgeCase; PassThru = $true; Confirm = $false; ErrorAction = 'SilentlyContinue'
                }
                $result = New-ADTestEdgeCase @runArgs

                $result.Errors | Should-BeCollection -Count 1
                $result.Errors[0] | Should-Be "${EdgeCase}: Access is denied."
                $result.Created | Should-BeCollection -Count 0
            }
        }

        It 'reports <EdgeCase> as failed, not as created, when OU=<Unit> cannot be <Case>' -ForEach @(
            foreach ($case in @(
                    @{ Case = 'made'; Command = 'New-ADOrganizationalUnit' }
                    @{ Case = 'looked up'; Command = 'Get-ADOrganizationalUnit' }
                )) {
                foreach ($pair in @(
                        @{ EdgeCase = 'AclDelegation'; Unit = 'Delegated' }
                        @{ EdgeCase = 'OrphanedSid'; Unit = 'Orphaned' }
                        @{ EdgeCase = 'LegacyEncryption'; Unit = 'Kerberos' }
                        @{ EdgeCase = 'PasswordExpiry'; Unit = 'PasswordPolicy' }
                        @{ EdgeCase = 'AmbiguousName'; Unit = 'Ambiguous' }
                        @{ EdgeCase = 'MoveTarget'; Unit = 'MoveTarget' }
                        @{ EdgeCase = 'CommaName'; Unit = 'CommaNames' }
                        @{ EdgeCase = 'MixedMembership'; Unit = 'MixedMembership' }
                        @{ EdgeCase = 'GovernanceAttribute'; Unit = 'Governance' }
                    )) {
                    $case + $pair
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ EdgeCase = $EdgeCase; Unit = $Unit; Command = $Command } {
                param($EdgeCase, $Unit, $Command)
                $script:RefusedArgument = $Unit
                Mock $Command { Write-Error 'Access is denied.' } -ParameterFilter {
                    "$($PesterBoundParameters.Values)".Contains($script:RefusedArgument)
                }

                $received = @(New-ADTestEdgeCase -EdgeCase $EdgeCase -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                # One error, the step's own, and none from the function that makes the unit.
                $received | Should-BeCollection -Count 2
                $received[0].Errors | Should-BeCollection -Count 1
                $said = if ($Command -eq 'New-ADOrganizationalUnit') {
                    "Failed to create OU '$Unit'"
                } else {
                    "Could not look up OU '$Unit', so it is not known whether it exists"
                }
                $received[0].Errors[0] | Should-Be "${EdgeCase}: ${said}: Access is denied"
                @($received[0].Created) | Should-BeCollection -Count 0
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestEdgeOUNotCreated*'
            }
        }

        It 'makes nothing and ends when the OU that holds them all is refused, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-ADOrganizationalUnit { Write-Error 'Access is denied.' }
                $caseArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }

                { New-ADTestEdgeCase @caseArgs } |
                    Should-Throw -ExceptionMessage "*Failed to create OU 'EdgeCases': Access is denied*"

                Should-Invoke New-ADOrganizationalUnit -Times 1 -Exactly
                Should-NotInvoke New-ADGroup
                Should-NotInvoke New-ADUser
                Should-NotInvoke New-ADComputer
                Should-NotInvoke New-ADObject
                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                Should-NotInvoke Set-ADObject
            }
        }

        It 'names each edge case that was asked for in a preview, and says <Said> when the unit <Case>' -ForEach @(
            @{ Case = 'is not there'; IsThere = $false; Said = 'Create edge case OU structure' }
            @{ Case = 'is there'; IsThere = $true; Said = 'Create or refresh the edge cases in it' }
        ) {
            # What if lines go to the host itself, which a transcript records and no redirection does.
            $transcriptPath = Join-Path -Path $TestDrive -ChildPath 'edge-preview.txt'
            $case = @{ TranscriptPath = $transcriptPath; IsThere = $IsThere; Said = $Said }
            InModuleScope TestEnvironment -Parameters $case {
                param($TranscriptPath, $IsThere, $Said)
                if ($IsThere) {
                    Mock Get-ADOrganizationalUnit { [PSCustomObject]@{ DistinguishedName = 'OU=There' } }
                }
                $named = foreach ($asked in @('All'), @('MoveTarget', 'CommaName')) {
                    $null = Start-Transcript -LiteralPath $TranscriptPath -Force
                    try {
                        New-ADTestEdgeCase -EdgeCase $asked -WhatIf
                    } finally {
                        $null = Stop-Transcript
                    }
                    # A transcript breaks a line at the width of the console.
                    $text = [System.IO.File]::ReadAllText($TranscriptPath) -replace '\s+', ' '
                    @([regex]::Matches($text, '"([^"]+)" on target "OU=EdgeCases,') |
                            ForEach-Object { $_.Groups[1].Value }) | Should-BeCollection @($Said)
                    @([regex]::Matches($text, '"Create or refresh edge case" on target "(\w+)"') |
                            ForEach-Object { $_.Groups[1].Value }) -join ','
                }

                $named[0] | Should-Be ('AclDelegation,OrphanedSid,LegacyEncryption,PasswordExpiry,AmbiguousName,' +
                    'MoveTarget,CommaName,MissingUpn,MixedMembership,FineGrainedPolicy,GovernanceAttribute')
                $named[1] | Should-Be 'MoveTarget,CommaName'
            }
        }

        It 'ends when there is no seed OU, and only says so in a seed: <Case>' -ForEach @(
            @{ Case = 'in a seed'; Preview = $false }
            @{ Case = 'not in a preview'; Preview = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preview = $Preview } {
                param($Preview)
                Mock Get-ADOrganizationalUnit { }
                $call = { New-ADTestEdgeCase -PassThru -Confirm:$false -WhatIf:$Preview -ErrorAction Stop }

                if ($Preview) {
                    $result = & $call
                    $result | Should-HaveType 'ADTestEdgeCaseResult'
                    @($result.Created).Count | Should-Be 0
                    @($result.Errors).Count | Should-Be 0
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -like 'Would create or refresh edge cases under OU=EdgeCases,*'
                    }
                } else {
                    $call | Should-Throw -ExceptionMessage '*Test OU structure not found at*'
                }
                Should-NotInvoke New-ADOrganizationalUnit
            }
        }

        It 'does not say that the seed OU is missing when it could not be looked up' {
            InModuleScope TestEnvironment {
                Mock Get-ADOrganizationalUnit { Write-Error 'The server is not operational.' }

                { New-ADTestEdgeCase -Confirm:$false -ErrorAction Continue } |
                    Should-Throw -ExceptionMessage '*The server is not operational.*'

                Should-NotInvoke New-ADOrganizationalUnit
            }
        }

        It 'reports it, after the result, when the tag sweep <Case>, under <Preference>' -ForEach @(
            foreach ($preference in 'Stop', 'Continue') {
                @{
                    Case = 'cannot search'; Command = 'Get-ADObject'; Target = 'OU=EdgeCases,OU='
                    Preference = $preference; Id = 'ADTestSeedTagNotSearched'
                    Message = 'SeedTag: Could not search OU=EdgeCases,*: Access is denied*'
                }
                @{
                    Case = 'cannot write one'; Command = 'Set-ADObject'; Target = 'EdgeCase User'
                    Preference = $preference; Id = 'ADTestSeedTagNotSet'
                    Message = 'SeedTag: Could not stamp the seed tag on CN=EdgeCase User,*: Access is denied*'
                }
            }
        ) {
            $case = @{
                Command = $Command; Target = $Target; Preference = $Preference; Id = $Id; Message = $Message
            }
            InModuleScope TestEnvironment -Parameters $case {
                param($Command, $Target, $Preference, $Id, $Message)
                $script:RefusedArgument = $Target
                Mock $Command { Write-Error 'Access is denied.' } -ParameterFilter {
                    "$($PesterBoundParameters.Values)".Contains($script:RefusedArgument)
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    New-ADTestEdgeCase -EdgeCase MissingUpn -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $received[0] | Should-HaveType 'ADTestEdgeCaseResult'
                $received[0].Errors | Should-BeCollection -Count 1
                $received[0].Errors[0] | Should-BeLikeString $Message
                $written = if ($Preference -eq 'Stop') { $caught } else { $received[1] }
                $written.FullyQualifiedErrorId | Should-BeLikeString "$Id*"
            }
        }

        It 'writes nothing to a <Type> of somebody else named <Holder>, in <EdgeCase>' -ForEach @(
            @{ EdgeCase = 'FineGrainedPolicy'; Holder = 'EdgeCaseFgppSubjects'; Type = 'group' }
            @{ EdgeCase = 'FineGrainedPolicy'; Holder = 'EdgeCaseFgppUser'; Type = 'user' }
            @{ EdgeCase = 'LegacyEncryption'; Holder = 'EdgeCaseKerbRc4'; Type = 'user' }
            @{ EdgeCase = 'GovernanceAttribute'; Holder = 'EdgeCaseGovPayroll'; Type = 'group' }
            @{ EdgeCase = 'CommaName'; Holder = 'EdgeCaseCommaGroup'; Type = 'group' }
            @{ EdgeCase = 'CommaName'; Holder = 'EdgeCaseCommaUser'; Type = 'user' }
            @{ EdgeCase = 'MixedMembership'; Holder = 'EdgeCaseMixedMembers'; Type = 'group' }
            @{ EdgeCase = 'MixedMembership'; Holder = 'EDGECASE-PC01$'; Type = 'computer' }
            @{ EdgeCase = 'AclDelegation'; Holder = 'EdgeCaseDelegatedAdmins'; Type = 'group' }
            @{ EdgeCase = 'OrphanedSid'; Holder = 'EdgeCaseOrphanHost1'; Type = 'group' }
            @{ EdgeCase = 'AmbiguousName'; Holder = 'EdgeCaseAmbiguousA'; Type = 'group' }
            @{ EdgeCase = 'PasswordExpiry'; Holder = 'EdgeCasePwExpires'; Type = 'user' }
            @{ EdgeCase = 'MissingUpn'; Holder = 'EdgeCaseNoUpn'; Type = 'user' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ EdgeCase = $EdgeCase; Holder = $Holder } {
                param($EdgeCase, $Holder)
                # Beside the edge case OU, with a name that ends like it.
                $script:Holder[$Holder] = 'CN=x,OU=Other EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                Mock Set-Acl { }
                $received = @(New-ADTestEdgeCase -EdgeCase $EdgeCase -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                Should-NotInvoke Add-ADGroupMember
                Should-NotInvoke Add-ADFineGrainedPasswordPolicySubject
                Should-NotInvoke Set-ADUser
                Should-NotInvoke Set-ADGroup
                Should-NotInvoke Set-Acl
                Should-NotInvoke Set-ADObject -ParameterFilter { $Add }
                $received | Should-BeCollection -Count 2
                @($received[0].Created) | Should-BeCollection -Count 0
                $received[0].Errors | Should-BeCollection -Count 1
                $received[0].Errors[0] | Should-BeLikeString "${EdgeCase}: '$Holder' already exists as 'CN=x,*"
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestEdgeObjectNotOwned*'
            }
        }

        It 'writes one error for each edge case that failed, after the result, under <Preference>' -ForEach @(
            @{ Preference = 'Stop'; Throws = $true }
            @{ Preference = 'Continue'; Throws = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference; Throws = $Throws } {
                param($Preference, $Throws)
                Mock New-ADUser { Write-Error 'Access is denied.' } -ParameterFilter {
                    $SamAccountName -in 'EdgeCaseNoUpn', 'EdgeCasePwExpires'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                $caseArgs = @{
                    EdgeCase = 'PasswordExpiry', 'MissingUpn', 'FineGrainedPolicy'
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = $Preference
                }
                try {
                    New-ADTestEdgeCase @caseArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $received[0] | Should-HaveType 'ADTestEdgeCaseResult'
                $received[0].Errors | Should-BeCollection -Count 2
                @($received[0].Created | ForEach-Object { $_.EdgeCase }) | Should-BeCollection @('FineGrainedPolicy')
                if ($Throws) {
                    $caught.Exception.Message | Should-Be 'PasswordExpiry: Access is denied.'
                } else {
                    $received | Should-BeCollection -Count 3
                    $received[1].Exception.Message | Should-Be 'PasswordExpiry: Access is denied.'
                    $received[2].Exception.Message | Should-Be 'MissingUpn: Access is denied.'
                }
            }
        }

        It 'makes nothing when the account names could not be looked up' {
            InModuleScope TestEnvironment {
                Mock Get-ADObject { Write-Error 'The server is not operational.' } -ParameterFilter {
                    "$Filter" -like 'SamAccountName*'
                }
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction SilentlyContinue

                Should-NotInvoke New-ADGroup
                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                $result.Errors[0] | Should-Be 'FineGrainedPolicy: The server is not operational.'
            }
        }
    }
}
