#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Fine-grained password policies. A policy object lives in the Password Settings Container
    rather than under the seeded organisational units, so it is outside everything a recursive
    delete of those can reach, and the only thing that claims one at teardown is the seed tag.
    What is pinned: the prefix on the name, the tag in adminDescription, protection from
    accidental deletion off so the module can remove what it made, the settings carried
    through as the directory stores them - a zero really meaning never - and each policy
    applied to a seeded group, with a missing group reported rather than passed over.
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
            'Applied', 'ForeignTag', 'PolicyTag', 'TestCreated'
        )
    }
}


Describe 'New-ADTestPasswordPolicy' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            $script:Applied = [System.Collections.Generic.List[object]]::new()

            Mock Get-ADFineGrainedPasswordPolicy { $null }
            # Captured by name: a Pester mock body receives the bound parameters as
            # variables, and $PSBoundParameters inside one is not populated from them.
            Mock New-ADFineGrainedPasswordPolicy {
                $script:TestCreated.Add(@{
                        Name = $Name
                        Precedence = $Precedence
                        MinPasswordLength = $MinPasswordLength
                        MaxPasswordAge = $MaxPasswordAge
                        MinPasswordAge = $MinPasswordAge
                        HistoryCount = $PasswordHistoryCount
                        Complexity = $ComplexityEnabled
                        Reversible = $ReversibleEncryptionEnabled
                        LockoutThreshold = $LockoutThreshold
                        Protected = $ProtectedFromAccidentalDeletion
                        OtherAttributes = $OtherAttributes
                        Description = $Description
                    })
            }
            Mock Set-ADFineGrainedPasswordPolicy { }
            Mock Get-ADGroup { [PSCustomObject]@{ Name = $Filter; DistinguishedName = "CN=group,DC=contoso,DC=com" } }
            Mock Add-ADFineGrainedPasswordPolicySubject { $script:Applied.Add(@{ Identity = $Identity; Subjects = $Subjects }) }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses an unknown name' {
            InModuleScope TestEnvironment {
                { New-ADTestPasswordPolicy -PolicyName nope -WhatIf } | Should-Throw -ExceptionMessage '*nope*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-ADTestPasswordPolicy -WhatIf
                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                Should-NotInvoke Add-ADFineGrainedPasswordPolicySubject
            }
        }

        It 'says in a preview that it would <Expected> when <Case>' -ForEach @(
            @{ Case = 'no policy is there'; Tag = $null; Expected = 'Create AD fine-grained password policy' }
            @{ Case = 'the policy is there'; Tag = 'ZZ-TEST-seed'; Expected = 'Update AD fine-grained password policy' }
        ) {
            # The host prints the line of a preview, and a transcript is the one place it can be read from.
            $transcript = Join-Path -Path $TestDrive -ChildPath "$(New-Guid).txt"
            InModuleScope TestEnvironment -Parameters @{ Tag = $Tag; Transcript = $transcript } {
                param($Tag, $Transcript)
                $script:PolicyTag = $Tag
                Mock Get-ADFineGrainedPasswordPolicy {
                    if ($script:PolicyTag) {
                        [PSCustomObject]@{ DistinguishedName = 'CN=policy'; adminDescription = $script:PolicyTag }
                    }
                }
                $null = Start-Transcript -LiteralPath $Transcript
                try {
                    $null = New-ADTestPasswordPolicy -PolicyName contractors -WhatIf -ErrorAction Stop
                } finally {
                    $null = Stop-Transcript
                }

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                Should-NotInvoke Set-ADFineGrainedPasswordPolicy
                Should-NotInvoke Add-ADFineGrainedPasswordPolicySubject
            }
            $lines = @(Get-Content -LiteralPath $transcript | Where-Object { $_ -like 'What if:*' })
            $lines | Should-BeCollection -Count 1
            $lines[0] | Should-BeLikeString "*`"$Expected`"*ZZ-TEST-contractors*"
        }

        It 'creates each policy with the prefix, the tag, and protection off so teardown can remove it' {
            InModuleScope TestEnvironment {
                $r = New-ADTestPasswordPolicy -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestPasswordPolicyResult'

                $r.TotalPolicies | Should-Be 3
                $r.CreatedPolicies | Should-Be 3
                $r.SubjectsApplied | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0

                @($script:TestCreated | ForEach-Object { $_.Name }) |
                    Should-BeCollection @('ZZ-TEST-executives', 'ZZ-TEST-privileged', 'ZZ-TEST-contractors')
                foreach ($policy in $script:TestCreated) {
                    $policy.OtherAttributes['adminDescription'] | Should-Be 'ZZ-TEST-seed'
                    # A protected object cannot be deleted without clearing the flag first.
                    $policy.Protected | Should-BeFalse
                    $policy.Description | Should-NotBe ''
                }
            }
        }

        It 'carries the settings through as the directory stores them, with a zero meaning never' {
            InModuleScope TestEnvironment {
                $null = New-ADTestPasswordPolicy -Confirm:$false

                $strict = ($script:TestCreated | Where-Object { $_.Name -eq 'ZZ-TEST-executives' })
                $strict.Precedence | Should-Be 50
                $strict.MinPasswordLength | Should-Be 16
                $strict.MaxPasswordAge | Should-Be ([TimeSpan]::FromDays(60))
                $strict.Complexity | Should-BeTrue
                $strict.Reversible | Should-BeFalse

                # Never expires and never locks out, which is the shape a review flags.
                $privileged = ($script:TestCreated | Where-Object { $_.Name -eq 'ZZ-TEST-privileged' })
                $privileged.MaxPasswordAge | Should-Be ([TimeSpan]::Zero)
                $privileged.LockoutThreshold | Should-Be 0

                # The weakest, and the only one with either of the two settings a review should
                # never find enabled.
                $weak = ($script:TestCreated | Where-Object { $_.Name -eq 'ZZ-TEST-contractors' })
                $weak.Complexity | Should-BeFalse
                $weak.Reversible | Should-BeTrue
                $weak.Precedence | Should-Be 200
                @($script:TestCreated | Where-Object { $_.Reversible }).Count | Should-Be 1
            }
        }

        It 'applies each policy to its seeded group, by the prefixed name' {
            InModuleScope TestEnvironment {
                $null = New-ADTestPasswordPolicy -Confirm:$false
                @($script:Applied | ForEach-Object { $_.Identity }) |
                    Should-BeCollection @('ZZ-TEST-executives', 'ZZ-TEST-privileged', 'ZZ-TEST-contractors')
                Should-Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter { $Filter -like "*ZZ-TEST-Executives*" }
            }
        }

        It 'modifies a policy that already exists rather than creating a second' {
            InModuleScope TestEnvironment {
                Mock Get-ADFineGrainedPasswordPolicy {
                    [PSCustomObject]@{
                        Name = 'ZZ-TEST-contractors'
                        DistinguishedName = 'CN=ZZ-TEST-contractors,CN=Password Settings Container,DC=contoso,DC=com'
                        # Not in the default set, so the directory leaves it out unless asked.
                        adminDescription = if ($Properties -contains 'adminDescription') { 'ZZ-TEST-seed' } else { $null }
                    }
                }
                $r = New-ADTestPasswordPolicy -PolicyName contractors -PassThru -Confirm:$false
                $r.UpdatedPolicies | Should-Be 1
                $r.CreatedPolicies | Should-Be 0
                Should-Invoke Set-ADFineGrainedPasswordPolicy -Times 1 -Exactly
                Should-NotInvoke New-ADFineGrainedPasswordPolicy
            }
        }
    }

    Context 'Error Handling' {

        It 'neither changes nor applies a policy of that name that <Case>, and goes on, under <Preference>' -ForEach @(
            foreach ($preference in 'Stop', 'Continue') {
                @{ Case = 'has no tag'; Tag = $null; Preference = $preference }
                @{ Case = 'has another tag'; Tag = 'somebody else'; Preference = $preference }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Tag = $Tag; Preference = $Preference } {
                param($Tag, $Preference)
                $script:ForeignTag = $Tag
                Mock Get-ADFineGrainedPasswordPolicy {
                    # adminDescription is not in the default set, so it is there only when asked for.
                    $policy = [PSCustomObject]@{ Name = 'ZZ-TEST-executives'; DistinguishedName = 'CN=foreign' }
                    if ($Properties -contains 'adminDescription') {
                        $policy | Add-Member -NotePropertyName adminDescription -NotePropertyValue $script:ForeignTag
                    }
                    $policy
                } -ParameterFilter { $Filter -like '*executives*' }
                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-ADTestPasswordPolicy -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                Should-NotInvoke Set-ADFineGrainedPasswordPolicy
                $script:TestCreated | Should-BeCollection -Count 2
                $script:Applied | Should-BeCollection -Count 2
                @($script:Applied | Where-Object { $_.Identity -like '*executives' }) | Should-BeCollection -Count 0
                $received | Should-BeCollection -Count 2
                @($received[0].Errors) | Should-BeCollection -Count 1
                @($received[0].Policies) | Should-BeCollection -Count 2
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestPasswordPolicyNotOwned*'
                "$($received[1])" | Should-BeLikeString "*'ZZ-TEST-executives' already exists*Leaving it alone."
            }
        }

        It 'names a policy that is not the seed''s in a preview too, and asks about none' {
            $transcript = Join-Path -Path $TestDrive -ChildPath "$(New-Guid).txt"
            InModuleScope TestEnvironment -Parameters @{ Transcript = $transcript } {
                param($Transcript)
                Mock Get-ADFineGrainedPasswordPolicy {
                    [PSCustomObject]@{ DistinguishedName = 'CN=foreign'; adminDescription = 'somebody else' }
                }
                $null = Start-Transcript -LiteralPath $Transcript
                try {
                    $output = @(New-ADTestPasswordPolicy -PolicyName contractors -WhatIf -ErrorAction Continue 2>&1)
                } finally {
                    $null = Stop-Transcript
                }

                $output | Should-BeCollection -Count 1
                $output[0].FullyQualifiedErrorId | Should-BeLikeString 'ADTestPasswordPolicyNotOwned*'
            }
            @(Get-Content -LiteralPath $transcript | Where-Object { $_ -like 'What if:*' }) |
                Should-BeCollection -Count 0
        }

        It 'says that a policy was not updated when the directory refused that, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-ADFineGrainedPasswordPolicy {
                    [PSCustomObject]@{ DistinguishedName = 'CN=policy'; adminDescription = 'ZZ-TEST-seed' }
                }
                Mock Set-ADFineGrainedPasswordPolicy { throw 'access denied' }
                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    $policyArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                    New-ADTestPasswordPolicy @policyArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                # Every policy is tried, whatever the caller wants done with the first error.
                Should-Invoke Set-ADFineGrainedPasswordPolicy -Times 3 -Exactly
                Should-NotInvoke Add-ADFineGrainedPasswordPolicySubject
                $received.Count | Should-BeGreaterThan 1
                @($received[0].Errors) | Should-BeCollection -Count 3
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestPasswordPolicyNotUpdated*'
                "$($received[1])" |
                    Should-Be "Failed to update password policy 'ZZ-TEST-executives': access denied"
            }
        }

        It 'does not read a lookup that failed as a policy that is not there' {
            InModuleScope TestEnvironment {
                # Written as the cmdlet writes it: non-terminating, which -ErrorAction Stop raises.
                Mock Get-ADFineGrainedPasswordPolicy { Write-Error 'The server is not operational.' }

                $policyArgs = @{ PolicyName = 'contractors'; PassThru = $true; Confirm = $false }
                $output = @(New-ADTestPasswordPolicy @policyArgs -ErrorAction Continue 2>&1)

                Should-NotInvoke New-ADFineGrainedPasswordPolicy
                Should-NotInvoke Add-ADFineGrainedPasswordPolicySubject
                $output | Should-BeCollection -Count 2
                @($output[0].Errors) | Should-BeCollection -Count 1
                "$($output[1])" |
                    Should-BeLikeString "Failed to look up password policy 'ZZ-TEST-contractors'*is not operational*"
            }
        }

        It 'reports a policy whose group is missing rather than leaving it applied to nobody in silence' {
            InModuleScope TestEnvironment {
                Mock Get-ADGroup { $null }
                $r = New-ADTestPasswordPolicy -PolicyName contractors -PassThru -Confirm:$false -ErrorAction SilentlyContinue
                $r.CreatedPolicies | Should-Be 1
                $r.SubjectsApplied | Should-Be 0
                @($r.Errors).Count | Should-Be 1
                # Asked for under the seed's unit alone, so that is all the message says.
                Should-Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter {
                    $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                }
                $r.Errors[0] | Should-Be ("Password policy 'ZZ-TEST-contractors' names the group " +
                    "'ZZ-TEST-All Contractors', which is not under OU=ZZ-TEST-TestData,DC=contoso,DC=com. " +
                    'Applied to nobody.')
            }
        }

        It 'says a policy exists and was not applied when <Case>, under <Preference>' -ForEach @(
            foreach ($preference in 'Stop', 'Continue') {
                @{ Case = 'the group refused it'; Command = 'Add-ADFineGrainedPasswordPolicySubject'; Preference = $preference }
                @{ Case = 'the group lookup failed'; Command = 'Get-ADGroup'; Preference = $preference }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command; Preference = $Preference } {
                param($Command, $Preference)
                Mock $Command { throw 'access denied' }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    $policyArgs = @{ PolicyName = 'contractors'; PassThru = $true; Confirm = $false }
                    New-ADTestPasswordPolicy @policyArgs -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                if ($Preference -eq 'Stop') {
                    $caught | Should-NotBeNull
                    $received.Add($caught)
                }
                $received | Should-BeCollection -Count 2
                $received[0].CreatedPolicies | Should-Be 1
                $received[0].SubjectsApplied | Should-Be 0
                @($received[0].Policies) | Should-BeCollection -Count 1
                $received[0].Policies[0].Name | Should-Be 'ZZ-TEST-contractors'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADTestPasswordPolicyNotApplied*'
                "$($received[1])" |
                    Should-BeLikeString "*'ZZ-TEST-contractors' exists*'ZZ-TEST-All Contractors': access denied"
            }
        }

        It 'creates the other policies and writes its result before the error, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            # Under Stop an error written in the loop ended the step at the first refused row: the
            # policies after it were not created and the orchestrator got no result (#311).
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-ADFineGrainedPasswordPolicy {
                    if ($Name -like '*executives') { throw 'precedence already in use' }
                    $script:TestCreated.Add(@{ Name = $Name })
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                $errorsSeen = $null
                try {
                    $policyArgs = @{
                        PassThru = $true
                        Confirm = $false
                        ErrorAction = $Preference
                        ErrorVariable = 'errorsSeen'
                    }
                    # The errors are merged into the output, so the order is read from what arrived
                    # and none of them reaches the console of a run that passes.
                    New-ADTestPasswordPolicy @policyArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $script:TestCreated | Should-BeCollection -Count 2
                $written = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $written | Should-BeCollection -Count 1
                # The result came before any error.
                $received[0] | Should-Be $written[0]
                $received[0].CreatedPolicies | Should-Be 2
                @($received[0].Errors) | Should-BeCollection -Count 1
                # The variable also holds the exception the step caught from the cmdlet. Under
                # Stop the step's own error ends the call and reaches the catch instead.
                $seen = @($errorsSeen)
                if ($Preference -eq 'Stop') {
                    $caught | Should-NotBeNull
                    $seen = @($seen) + @($caught)
                } else {
                    $caught | Should-BeNull
                }
                $seen = @($seen | Where-Object { $_.FullyQualifiedErrorId -like 'ADTestPasswordPolicy*' })
                $seen | Should-BeCollection -Count 1
                $seen[0].FullyQualifiedErrorId | Should-BeLikeString 'ADTestPasswordPolicyNotCreated*'
                "$($seen[0])" | Should-BeLikeString "*'ZZ-TEST-executives'*precedence already in use"
            }
        }
    }
}
