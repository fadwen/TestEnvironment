#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The password policy edge case. Its policy is the one edge case object outside the seed OU, so the
    tag in adminDescription is all that proves the module made it, and teardown deletes every policy
    that carries the tag. A tag or a subject on a policy that somebody else made is therefore the
    fault these tests look for, with the edge case itself and with any other.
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
            Mock New-ADTestEdgeUser { $true }
            Mock Get-ADGroup { }
            Mock New-ADGroup { }
            Mock Add-ADGroupMember { }
            Mock New-ADFineGrainedPasswordPolicy { }
            Mock Add-ADFineGrainedPasswordPolicySubject { }
            Mock Set-ADObject { }

            # What the domain holds, with a policy of the name the edge case uses when a test sets one.
            $script:PolicyDN = 'CN=EdgeCase Short Expiry,CN=Password Settings Container,CN=System,DC=contoso,DC=com'
            $script:ExistingPolicy = $null
            Mock Get-ADFineGrainedPasswordPolicy { $script:ExistingPolicy }
            Mock Get-ADObject {
                if ($Identity) { return $script:ExistingPolicy }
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
                $result.Errors | Should-BeCollection -Count 0
                @($result.Created) | Should-BeCollection -Count 1
            }
        }

        It 'uses the policy of an earlier run again' {
            InModuleScope TestEnvironment {
                $script:ExistingPolicy = [PSCustomObject]@{
                    DistinguishedName = $script:PolicyDN; adminDescription = 'ZZ-TEST-seed'
                }
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction Stop

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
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
                Mock Get-ADFineGrainedPasswordPolicy { throw 'The server is not operational.' }
                $caseArgs = @{ EdgeCase = 'FineGrainedPolicy'; PassThru = $true; Confirm = $false }
                $result = New-ADTestEdgeCase @caseArgs -ErrorAction Stop

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                $result.Errors | Should-BeCollection -Count 1
                $result.Errors[0] | Should-Be 'FineGrainedPolicy: The server is not operational.'
            }
        }
    }
}
