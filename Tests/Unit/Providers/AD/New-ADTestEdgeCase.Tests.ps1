#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    What the edge cases take for their own. Their policy is the one object outside the seed OU, so the
    tag in adminDescription is all that proves the module made it, and teardown deletes every policy
    that carries the tag. Everything else is found by an account name that is unique in the domain,
    so a group, user or computer of that name outside OU=EdgeCases is somebody else's. A tag, a member
    or an attribute written to an object of somebody else is the fault these tests look for.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Stubs/Add-ADTestStubPath.ps1')

    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'New-ADTestEdgeCase' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-Host { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            Mock Get-ADOrganizationalUnit { [PSCustomObject]@{ DistinguishedName = 'OU=ZZ-TEST-TestData' } }
            Mock New-ADTestOU { [PSCustomObject]@{ DistinguishedName = "OU=$Name,$Path" } }
            Mock New-ADUser { }
            Mock Set-ADUser { }
            Mock Get-ADGroup { }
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

        It 'reports the policy as failed, not as created, when <Command> is refused' -ForEach @(
            @{ Command = 'New-ADFineGrainedPasswordPolicy' }
            @{ Command = 'Add-ADFineGrainedPasswordPolicySubject' }
            @{ Command = 'New-ADGroup' }
            @{ Command = 'New-ADUser' }
            @{ Command = 'Add-ADGroupMember' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                param($Command)
                Mock $Command { Write-Error 'Access is denied.' }
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction SilentlyContinue

                $result.Errors | Should-BeCollection -Count 1
                $result.Errors[0] | Should-Be 'FineGrainedPolicy: Access is denied.'
                @($result.Created) | Should-BeCollection -Count 0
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
