#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Regression tests for the two most dangerous defects found in this module.

    1. -Force defeated -WhatIf.

       Every guard read "if ($Force -or $manuallyConfirmed -or $PSCmdlet.ShouldProcess(...))".
       -or short-circuits, so with -Force the ShouldProcess call - the only thing that
       honours -WhatIf - was never reached. "Remove-ADEnvironment -RemoveOUs -Force
       -WhatIf" really deleted the directory. There is no error message for that; the only
       way to catch it is a test that asserts nothing was removed.

    2. The group sweep searched OU=Groups rather than OU=TestData.

       Groups created anywhere else - the edge case tree, for instance - survived a teardown
       that reported success.

    Everything is mocked. These tests must never touch a directory, which is also what makes
    them safe to run against a workstation.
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
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'BrokenModule', 'ConfirmSeen', 'DnsAnswers', 'ExpectedLine', 'FailingBase',
            'ImportFailure', 'LinkFailure', 'NewLookupError', 'NewOwned', 'OtherLine', 'OwnPassword',
            'PolicyMarker', 'PolicySetting', 'RecordError', 'SeedTag', 'SeedZones', 'TeardownRoot',
            'TestPolicyName', 'UnlinkFails', 'ZoneTag'
        )
    }
}


Describe 'Remove-ADEnvironment' -Tag 'Unit', 'Public', 'Destructive', 'Safety' {

    # The command renders its progress and its summary with Write-TestMessage and Write-TestInformation.
    # Both are mocked for every test here, so a run prints the result of the tests and not the
    # console output of the command.
    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            # An error with a category, as the real cmdlets raise it: read on a domain controller,
            # each of them gives ObjectNotFound for what is not there and another category for a
            # server that cannot answer.
            $script:NewLookupError = {
                param([System.Management.Automation.ErrorCategory]$Category, [string]$Message)
                [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($Message), 'LookupFailed', $Category, $null)
            }
            # The teardown asks about the vault only when one is registered. Every test here
            # finds one, so the step runs as it would on a lab machine, unless a context says
            # otherwise; none reads the real vault registry.
            Mock Get-SecretVault {
                # No vault until the reset has run, so a missing reset fails a check
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return $null }
                [PSCustomObject]@{ Name = 'ADTestEnvironment' }
            }
        }
    }

    Context 'Core Functionality' {

        # The companion GPO is the one object teardown removes that lives outside OU=TestData,
        # and deleting a GPO cannot be undone. These pin the guard that stops a teardown
        # removing a real policy that happens to carry the same name.
        Context 'Group Policy teardown' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Import-Module { }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Get-GPInheritance { [PSCustomObject]@{ GpoLinks = @() } }
                    Mock Remove-GPLink { }
                    Mock Remove-GPO { }

                    $script:TestPolicyName = (Get-ADTestPolicySetting -DomainDN 'DC=contoso,DC=com').Name
                    $script:PolicyMarker = (Get-ADTestPolicySetting -DomainDN 'DC=contoso,DC=com').Marker
                }
            }

            It 'removes the policy this module created' {
                InModuleScope TestEnvironment {
                    Mock Get-GPO {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        [PSCustomObject]@{
                            Id = [guid]'11111111-2222-3333-4444-555555555555'
                            DisplayName = $script:TestPolicyName
                            Description = $script:PolicyMarker
                        }
                    }

                    $null = Remove-ADEnvironment -Force

                    Should-Invoke Remove-GPO -Times 1 -Exactly
                }
            }

            It 'says <Expected> and still removes the policy when the unlink <Case>' -ForEach @(
                @{ Case = 'worked'; Fails = $false; Expected = 'Unlinked from*'; Other = 'Could not unlink from*' }
                @{ Case = 'failed'; Fails = $true; Expected = 'Could not unlink from*Access is denied*'; Other = 'Unlinked from*' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Fails = $Fails; Expected = $Expected; Other = $Other } {
                    param($Fails, $Expected, $Other)

                    Mock Write-Verbose { }
                    Mock Get-GPO {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        [PSCustomObject]@{
                            Id = [guid]'11111111-2222-3333-4444-555555555555'
                            DisplayName = $script:TestPolicyName
                            Description = $script:PolicyMarker
                        }
                    }
                    Mock Get-GPInheritance {
                        [PSCustomObject]@{ GpoLinks = @([PSCustomObject]@{ DisplayName = $script:TestPolicyName }) }
                    }
                    # Module scope, because a mock's body and filter run in scopes of their own.
                    $script:UnlinkFails = $Fails
                    $script:ExpectedLine = $Expected
                    $script:OtherLine = $Other
                    Mock Remove-GPLink {
                        if ($script:UnlinkFails) { Write-Error 'Access is denied.' }
                    }

                    $null = Remove-ADEnvironment -Force

                    Should-Invoke Remove-GPLink -Times 1 -Exactly
                    Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter { "$Message" -like $script:ExpectedLine }
                    Should-NotInvoke Write-Verbose -ParameterFilter { "$Message" -like $script:OtherLine }
                    Should-Invoke Remove-GPO -Times 1 -Exactly
                }
            }

            It 'leaves a same-named policy alone when the marker is absent' {
                InModuleScope TestEnvironment {
                    Mock Get-GPO {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        [PSCustomObject]@{
                            Id = [guid]'11111111-2222-3333-4444-555555555555'
                            DisplayName = $script:TestPolicyName
                            Description = 'A real production policy that happens to share the name'
                        }
                    }

                    $null = Remove-ADEnvironment -Force -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-GPO
                }
            }

            It 'does nothing when no such policy exists' {
                InModuleScope TestEnvironment {
                    Mock Get-GPO { $null }

                    $null = Remove-ADEnvironment -Force

                    Should-NotInvoke Remove-GPO
                }
            }

            It 'removes the policy when <Case>' -ForEach @(
                @{ Case = 'the unit it was linked to is gone'; Code = -2147016656; Warnings = 0 }
                @{ Case = 'its links could not be read, with a warning'; Code = -2147023174; Warnings = 1 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Code = $Code; Warnings = $Warnings } {
                    param($Code, $Warnings)
                    Mock Get-GPO {
                        if ($ConfirmPreference -ne 'None') { return }
                        [PSCustomObject]@{
                            Id = [guid]'11111111-2222-3333-4444-555555555555'
                            DisplayName = $script:TestPolicyName
                            Description = $script:PolicyMarker
                        }
                    }
                    # The real cmdlet throws a COM exception without a category, whatever -ErrorAction
                    # says: 0x80072030 for a target that does not exist, 0x800706BA for a dead server.
                    $script:LinkFailure = [System.Management.Automation.ErrorRecord]::new(
                        [System.Runtime.InteropServices.COMException]::new('The link read failed', $Code),
                        'LinkReadFailed', 'NotSpecified', $null)
                    Mock Get-GPInheritance { throw $script:LinkFailure }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningVariable warned -WarningAction SilentlyContinue

                    Should-Invoke Remove-GPO -Times 1 -Exactly
                    $result.GroupPoliciesRemoved | Should-Be 1
                    @($result.Errors) | Should-BeCollection -Count 0
                    @($warned) | Should-BeCollection -Count $Warnings
                }
            }

            It 'does not remove the policy during a preview' {
                InModuleScope TestEnvironment {
                    Mock Get-GPO {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        [PSCustomObject]@{
                            Id = [guid]'11111111-2222-3333-4444-555555555555'
                            DisplayName = $script:TestPolicyName
                            Description = $script:PolicyMarker
                        }
                    }

                    $null = Remove-ADEnvironment -Force -WhatIf

                    Should-NotInvoke Remove-GPO
                }
            }
        }

        Context 'WhatIf must win over Force' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        # u1 is a person, so OU=ServiceAccounts does not hold it.
                        if ($SearchBase -like "OU=ServiceAccounts,*") { return }
                        @([PSCustomObject]@{ Name = 'u1'; DistinguishedName = 'CN=u1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADComputer {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'c1'; DistinguishedName = 'CN=c1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADGroup {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'g1'; DistinguishedName = 'CN=g1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADOrganizationalUnit {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ DistinguishedName = 'OU=X,OU=ZZ-TEST-TestData,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADUser { }
                    Mock Remove-ADComputer { }
                    Mock Remove-ADGroup { }
                    Mock Remove-ADOrganizationalUnit { }
                    Mock Set-ADOrganizationalUnit { }
                    Mock Remove-ADFineGrainedPasswordPolicy { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Confirm-TestTeardown { throw 'A preview must not ask.' }
                }
            }

            It 'deletes no users with -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force -WhatIf
                    Should-NotInvoke Remove-ADUser
                }
            }

            It 'deletes no computers with -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force -WhatIf
                    Should-NotInvoke Remove-ADComputer
                }
            }

            It 'deletes no groups with -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force -WhatIf
                    Should-NotInvoke Remove-ADGroup
                }
            }

            It 'deletes no OUs with -RemoveOUs -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -RemoveOUs -Force -WhatIf
                    Should-NotInvoke Remove-ADOrganizationalUnit
                }
            }

            It 'does not strip accidental-deletion protection during a preview' {
                # A quieter symptom of the same bug: the protection flag was cleared on the way
                # to a delete that -WhatIf then skipped, leaving OUs unprotected afterwards.
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -RemoveOUs -Force -WhatIf
                    Should-NotInvoke Set-ADOrganizationalUnit
                }
            }

            It 'does not touch the secret vault during a preview' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force -WhatIf
                    Should-NotInvoke Remove-ADTestSecretVault
                }
            }

            It 'reports nothing removed' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -RemoveOUs -Force -WhatIf -PassThru
                    $result.TotalRemoved | Should-Be 0
                }
            }

            It 'does not prompt during a preview' {
                # Asking someone to confirm before being shown what would happen made
                # -WhatIf unusable from anything non-interactive.
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -WhatIf
                    Should-NotInvoke Confirm-TestTeardown
                }
            }
        }

        Context 'Force actually removes' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }

                    Mock Get-ADUser {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        # u1 is a person, so OU=ServiceAccounts does not hold it.
                        if ($SearchBase -like "OU=ServiceAccounts,*") { return }
                        @([PSCustomObject]@{ Name = 'u1'; DistinguishedName = 'CN=u1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'g1'; DistinguishedName = 'CN=g1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADUser { }
                    Mock Remove-ADGroup { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }
            }

            It 'removes users when -Force is given without -WhatIf' {
                # The counterpart to the tests above: proving -WhatIf is honoured is worthless
                # if the real path stopped working too.
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force
                    Should-Invoke Remove-ADUser -Times 1 -Exactly
                }
            }

            It 'removes groups when -Force is given without -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force
                    Should-Invoke Remove-ADGroup -Times 1 -Exactly
                }
            }
        }

        Context 'A refused confirmation actually stops the run' {
            # The gate used to be a `return` inside begin{}, which ends the begin block and
            # nothing else: process{} ran anyway and emptied the directory. A live teardown
            # printed "Operation cancelled by user", removed all 1,120 seeded objects, reported no
            # errors and handed back Cancelled = $true. The question is now Confirm-TestTeardown's,
            # whose own suite pins that a session that cannot answer is a refusal; here a refusal
            # is its $false.

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }

                    Mock Get-ADUser {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        # u1 is a person, so OU=ServiceAccounts does not hold it.
                        if ($SearchBase -like "OU=ServiceAccounts,*") { return }
                        @([PSCustomObject]@{ Name = 'u1'; DistinguishedName = 'CN=u1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'g1'; DistinguishedName = 'CN=g1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADUser { }
                    Mock Remove-ADGroup { }
                    Mock Remove-ADComputer { }
                    Mock Remove-ADOrganizationalUnit { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Confirm-TestTeardown { $false }
                }
            }

            It 'deletes no users when the operator does not confirm' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment
                    Should-NotInvoke Remove-ADUser
                }
            }

            It 'deletes no groups when the operator does not confirm' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment
                    Should-NotInvoke Remove-ADGroup
                }
            }

            It 'touches nothing at all, not even the secret vault' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment
                    Should-NotInvoke Remove-ADComputer
                    Should-NotInvoke Remove-ADOrganizationalUnit
                    Should-NotInvoke Remove-ADTestSecretVault
                }
            }

            It 'asks once, through Confirm-TestTeardown, naming the domain and the OU removal' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -RemoveOUs
                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly -ParameterFilter {
                        $null -ne $Cmdlet -and $Question -like '*contoso.com*' -and $Question -like '*-RemoveOUs*'
                    }
                }
            }

            It 'says in the question that -ResetSecretStore deletes every secret, and only when it is passed' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -ResetSecretStore
                    $null = Remove-ADEnvironment

                    Should-Invoke Confirm-TestTeardown -Times 2 -Exactly
                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly -ParameterFilter {
                        $Question -like '*-ResetSecretStore also deletes every secret in your SecretStore*'
                    }
                }
            }

            It 'does not ask under -Force, and removes' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force
                    Should-NotInvoke Confirm-TestTeardown
                    Should-Invoke Remove-ADUser -Times 1 -Exactly
                }
            }

            It 'reports the cancellation, with nothing removed' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -PassThru
                    $result | Should-HaveType 'ADTeardownResult'
                    $result.Cancelled | Should-BeTrue
                    $result.TotalRemoved | Should-Be 0
                }
            }

            It 'reports Cancelled as false on a run that was not cancelled' {
                # The flag lives on both shapes, so a caller can branch on it without first
                # working out which one it was handed.
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Force -PassThru
                    $result | Should-HaveType 'ADTeardownResult'
                    $result.Cancelled | Should-BeFalse
                }
            }

            It 'does not carry a cancellation over into the next run in the same session' {
                # The flag belongs to one call. Kept anywhere that outlives it, a refusal would cancel
                # every later run too.
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment
                    $second = Remove-ADEnvironment -Force -PassThru
                    $second.Cancelled | Should-BeFalse
                    Should-Invoke Remove-ADUser -Times 1 -Exactly
                }
            }
        }

        Context 'Sweep scope' {

            It 'searches all of OU=TestData for groups, not only OU=Groups' {
                # Groups under OU=EdgeCases were surviving teardown because the sweep was scoped
                # to OU=Groups.
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Get-ADGroup { @() }

                    $null = Remove-ADEnvironment -Force

                    Should-Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter {
                        $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                    }
                }
            }
        }

        Context 'Fine-grained password policy cleanup' {

            It 'removes a tagged password settings object, which lives outside OU=TestData' {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Get-ADFineGrainedPasswordPolicy {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{
                                Name = 'ZZ-TEST-contractors'
                                adminDescription = 'ZZ-TEST-seed'
                                DistinguishedName = ('CN=ZZ-TEST-contractors,' +
                                    'CN=Password Settings Container,CN=System,DC=contoso,DC=com')
                            })
                    }
                    Mock Remove-ADFineGrainedPasswordPolicy { }

                    $null = Remove-ADEnvironment -Force

                    Should-Invoke Remove-ADFineGrainedPasswordPolicy -Times 1 -Exactly
                }
            }

            It 'refuses a password settings object that looks like ours but carries no tag' {
                # This used to match 'EdgeCase*' and delete whatever came back, so a policy an
                # administrator named 'EdgeCase Quarterly Review' was deleted by a test teardown.
                # The tag is the only thing that claims one now.
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Write-Warning { }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Get-ADFineGrainedPasswordPolicy {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{
                                Name = 'EdgeCase Quarterly Review'
                                adminDescription = $null
                                DistinguishedName = ('CN=EdgeCase Quarterly Review,' +
                                    'CN=Password Settings Container,CN=System,DC=contoso,DC=com')
                            })
                    }
                    Mock Remove-ADFineGrainedPasswordPolicy { }

                    $null = Remove-ADEnvironment -Force

                    Should-NotInvoke Remove-ADFineGrainedPasswordPolicy
                    Should-Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*EdgeCase Quarterly Review*' }
                }
            }

            It 'leaves out what -Keep names, and every other provider has that parameter too' {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'ZZ-TEST-x'; SamAccountName = 'x'; adminDescription = 'ZZ-TEST-seed'; DistinguishedName = 'CN=x,DC=contoso,DC=com' })
                    }
                    Mock Get-ADComputer {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'ZZ-TEST-c'; adminDescription = 'ZZ-TEST-seed'; DistinguishedName = 'CN=c,DC=contoso,DC=com' })
                    }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Remove-ADUser { }
                    Mock Remove-ADComputer { }

                    # Both, because a service account is a user object and that sweep would
                    # otherwise account for the call.
                    $null = Remove-ADEnvironment -Force -Keep Users, ServiceAccounts

                    Should-NotInvoke Remove-ADUser
                    Should-Invoke Remove-ADComputer -Times 1 -Exactly
                }
            }
        }

        Context 'Service accounts are removed by their own step' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TeardownRoot = "OU=$($script:ADTestRootName),DC=contoso,DC=com"
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    # Answers as the directory would: the whole seed root holds the person and the
                    # service account, and OU=ServiceAccounts holds the service account alone.
                    Mock Get-ADUser {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        $serviceAccount = [PSCustomObject]@{
                            Name = 'ZZ-TEST-svc'
                            adminDescription = 'ZZ-TEST-seed'
                            DistinguishedName = "CN=ZZ-TEST-svc,OU=ServiceAccounts,$script:TeardownRoot"
                        }
                        if ($SearchBase -eq "OU=ServiceAccounts,$script:TeardownRoot") {
                            return $serviceAccount
                        }
                        [PSCustomObject]@{
                            Name = 'ZZ-TEST-person'
                            adminDescription = 'ZZ-TEST-seed'
                            DistinguishedName = "CN=ZZ-TEST-person,OU=Users,$script:TeardownRoot"
                        }
                        $serviceAccount
                    }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADUser { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }
            }

            It 'keeps a service account under -Keep ServiceAccounts while it removes the users' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Force -Keep ServiceAccounts -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADUser -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq "CN=ZZ-TEST-person,OU=Users,$script:TeardownRoot"
                    }
                    Should-NotInvoke Remove-ADUser -ParameterFilter { $Identity -like 'CN=ZZ-TEST-svc,*' }
                    $result.UsersRemoved | Should-Be 1
                }
            }

            It 'leaves the vault alone under -Keep ServiceAccounts, <Mode>' -ForEach @(
                @{ Mode = 'in a run'; Preview = $false }
                @{ Mode = 'and does not name it in a preview'; Preview = $true }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preview = $Preview } {
                    param($Preview)
                    Mock Get-TestSecretVault { [PSCustomObject]@{ Name = 'ADTestEnvironment' } }
                    $keepArgs = @{ Keep = 'ServiceAccounts'; Force = $true; WhatIf = $Preview; PassThru = $true }

                    $result = Remove-ADEnvironment @keepArgs -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADTestSecretVault
                    Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter {
                        "$MessageData" -like "*vault 'ADTestEnvironment' is left alone*"
                    }
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'refuses -ResetSecretStore with -Keep ServiceAccounts before it removes anything' {
                InModuleScope TestEnvironment {
                    $keepArgs = @{ Keep = 'Users', 'ServiceAccounts'; ResetSecretStore = $true; Force = $true }

                    { Remove-ADEnvironment @keepArgs } |
                        Should-Throw -FullyQualifiedErrorId 'ADTestKeepAndResetSecretStore,*'

                    Should-NotInvoke Remove-ADUser
                    Should-NotInvoke Remove-ADTestSecretVault
                }
            }

            It 'removes each service account once, and counts it once' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADUser -Times 1 -Exactly -ParameterFilter { $Identity -like 'CN=ZZ-TEST-svc,*' }
                    Should-Invoke Remove-ADUser -Times 2 -Exactly
                    $result.UsersRemoved | Should-Be 2
                }
            }

            It 'removes the service accounts under -Keep Users' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Force -Keep Users -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADUser -Times 1 -Exactly
                    Should-Invoke Remove-ADUser -Times 1 -Exactly -ParameterFilter { $Identity -like 'CN=ZZ-TEST-svc,*' }
                }
            }
        }

        Context 'An organisational unit that holds a kept object stays' {
            # -RemoveOUs deletes each container with -Recursive. A kept object carries the tag, so the
            # ownership check before that delete let it through, and -Keep lost to -RemoveOUs.

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TeardownRoot = "OU=$($script:ADTestRootName),DC=contoso,DC=com"
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    # Every container on the list exists; none is found by a search, so the list is
                    # the fixed one.
                    Mock Get-ADOrganizationalUnit {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($null -ne $Identity) {
                            [PSCustomObject]@{ DistinguishedName = [string]$Identity; adminDescription = 'ZZ-TEST-seed' }
                        }
                    }
                    # What is still inside, as the directory would answer for each container: a
                    # seeded service account and a seeded group, the sweeps having kept both.
                    Mock Get-ADObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($Filter -ne '*') { return }
                        @(
                            [PSCustomObject]@{ ObjectClass = 'user'; adminDescription = 'ZZ-TEST-seed'
                                DistinguishedName = "CN=ZZ-TEST-svc,OU=ServiceAccounts,$script:TeardownRoot"
                            }
                            [PSCustomObject]@{ ObjectClass = 'group'; adminDescription = 'ZZ-TEST-seed'
                                DistinguishedName = "CN=ZZ-TEST-Finance,OU=Department,OU=Groups,$script:TeardownRoot"
                            }
                        ) | Where-Object { $_.DistinguishedName.EndsWith(",$SearchBase") }
                    }
                    Mock Set-ADOrganizationalUnit { }
                    Mock Remove-ADOrganizationalUnit { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }
            }

            It 'keeps the service accounts and every container above them under -Keep ServiceAccounts' {
                InModuleScope TestEnvironment {
                    $warnings = @()
                    $params = @{ Keep = 'ServiceAccounts'; RemoveOUs = $true; Force = $true }
                    $null = Remove-ADEnvironment @params -WarningVariable warnings -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADOrganizationalUnit -ParameterFilter {
                        $Identity -eq "OU=ServiceAccounts,$script:TeardownRoot" -or $Identity -eq $script:TeardownRoot
                    }
                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq "OU=Department,OU=Groups,$script:TeardownRoot"
                    }
                    ($warnings -join ' ') | Should-MatchString 'Not removing OU=ServiceAccounts'
                }
            }

            It 'keeps the groups and every container above them under -Keep Groups' {
                InModuleScope TestEnvironment {
                    $params = @{ Keep = 'Groups'; RemoveOUs = $true; Force = $true }
                    $null = Remove-ADEnvironment @params -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADOrganizationalUnit -ParameterFilter {
                        $Identity -in @("OU=Department,OU=Groups,$script:TeardownRoot", "OU=Groups,$script:TeardownRoot",
                            $script:TeardownRoot)
                    }
                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq "OU=ServiceAccounts,$script:TeardownRoot"
                    }
                }
            }

            It 'removes every container when nothing is kept' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -RemoveOUs -Force -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq "OU=ServiceAccounts,$script:TeardownRoot"
                    }
                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq $script:TeardownRoot
                    }
                }
            }
        }

        Context 'A preview lists only the organisational units a run would remove' {
            # The list of containers is fixed, and each was put to ShouldProcess before the lookup, so
            # a preview named units that do not exist, and units the run leaves standing.

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TeardownRoot = "OU=$($script:ADTestRootName),DC=contoso,DC=com"
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    # A domain seeded with groups and service accounts only. The real cmdlet throws
                    # for an identity that does not exist, whatever -ErrorAction says.
                    Mock Get-ADOrganizationalUnit {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        if ($null -eq $Identity) { return }
                        $present = @("OU=ServiceAccounts,$script:TeardownRoot", "OU=Groups,$script:TeardownRoot",
                            $script:TeardownRoot)
                        if ($present -notcontains [string]$Identity) {
                            throw (& $script:NewLookupError 'ObjectNotFound' 'Directory object not found')
                        }
                        [PSCustomObject]@{ DistinguishedName = [string]$Identity; adminDescription = 'ZZ-TEST-seed' }
                    }
                    Mock Get-ADObject { @() }
                    Mock Set-ADOrganizationalUnit { }
                    Mock Remove-ADOrganizationalUnit { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }

                # The host writes the "What if:" lines itself, so no stream or mock holds them. A
                # transcript does.
                $script:ReadPreview = {
                    param([hashtable]$Argument = @{})
                    $values = @{ TranscriptFolder = $TestDrive; Argument = $Argument }
                    InModuleScope TestEnvironment -Parameters $values {
                        $transcriptPath = Join-Path -Path $TranscriptFolder -ChildPath 'preview.txt'
                        $preview = @{
                            RemoveOUs = $true
                            Force = $true
                            WhatIf = $true
                            WarningVariable = 'previewWarning'
                            WarningAction = 'SilentlyContinue'
                        }
                        $null = Start-Transcript -LiteralPath $transcriptPath -Force
                        try {
                            $null = Remove-ADEnvironment @preview @Argument
                        } finally {
                            $null = Stop-Transcript
                        }
                        $pattern = '"Remove AD Organizational Unit" on target "(.+)"'
                        [PSCustomObject]@{
                            Named = @(
                                Get-Content -LiteralPath $transcriptPath |
                                    Where-Object { $_ -match $pattern } |
                                    ForEach-Object { [regex]::Match($_, $pattern).Groups[1].Value }
                            ) -join '; '
                            Warnings = $previewWarning -join ' '
                        }
                    }
                }
                $script:SeedRootDn = InModuleScope TestEnvironment { $script:TeardownRoot }
            }

            It 'names the units that exist, children first, and no other' {
                $preview = & $script:ReadPreview

                $preview.Named | Should-Be "OU=Groups,$script:SeedRootDn; OU=ServiceAccounts,$script:SeedRootDn; $script:SeedRootDn"
                Should-NotInvoke Remove-ADOrganizationalUnit -ModuleName TestEnvironment
                Should-NotInvoke Set-ADOrganizationalUnit -ModuleName TestEnvironment
            }

            It 'warns about a unit that holds something unowned instead of naming it' {
                InModuleScope TestEnvironment {
                    Mock Get-ADObject {
                        if ($Filter -ne '*') { return }
                        @(
                            [PSCustomObject]@{ ObjectClass = 'group'; adminDescription = $null
                                DistinguishedName = "CN=Payroll,OU=Groups,$script:TeardownRoot"
                            }
                        ) | Where-Object { $_.DistinguishedName.EndsWith(",$SearchBase") }
                    }
                }

                $preview = & $script:ReadPreview

                $preview.Named | Should-Be "OU=ServiceAccounts,$script:SeedRootDn"
                $preview.Warnings | Should-MatchString 'Not removing OU=Groups'
            }

            It 'warns about a unit that holds what -Keep names instead of naming it' {
                InModuleScope TestEnvironment {
                    Mock Get-ADObject {
                        if ($Filter -ne '*') { return }
                        @(
                            [PSCustomObject]@{ ObjectClass = 'group'; adminDescription = 'ZZ-TEST-seed'
                                DistinguishedName = "CN=ZZ-TEST-Finance,OU=Groups,$script:TeardownRoot"
                            }
                        ) | Where-Object { $_.DistinguishedName.EndsWith(",$SearchBase") }
                    }
                }

                $kept = & $script:ReadPreview @{ Keep = 'Groups' }
                $nothingKept = & $script:ReadPreview

                $kept.Named | Should-Be "OU=ServiceAccounts,$script:SeedRootDn"
                $kept.Warnings | Should-MatchString 'Not removing OU=Groups'
                # A preview removes nothing first, so the seeded contents are still there. They do not
                # hold the unit back.
                $nothingKept.Named | Should-Be "OU=Groups,$script:SeedRootDn; OU=ServiceAccounts,$script:SeedRootDn; $script:SeedRootDn"
            }

            It 'leaves an untagged unit and every unit above it, in the preview and in the run' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        $users = "OU=Users,$script:TeardownRoot"
                        $units = @{ "OU=RealTeam,$users" = $null }
                        foreach ($seeded in $users, "OU=Groups,$script:TeardownRoot", $script:TeardownRoot) {
                            $units[$seeded] = 'ZZ-TEST-seed'
                        }
                        $wanted = if ($null -ne $Identity) { [string]$Identity } elseif ($SearchBase -eq $users) {
                            "OU=RealTeam,$users"
                        }
                        if (-not $wanted) { return }
                        if (-not $units.ContainsKey($wanted)) {
                            throw (& $script:NewLookupError 'ObjectNotFound' 'Directory object not found')
                        }
                        [PSCustomObject]@{ DistinguishedName = $wanted; adminDescription = $units[$wanted] }
                    }
                    Mock Get-ADObject {
                        if ($Filter -ne '*') { return }
                        @(
                            [PSCustomObject]@{ ObjectClass = 'organizationalUnit'; adminDescription = $null
                                DistinguishedName = "OU=RealTeam,OU=Users,$script:TeardownRoot"
                            }
                        ) | Where-Object { $_.DistinguishedName.EndsWith($SearchBase) }
                    }
                }

                $preview = & $script:ReadPreview
                $preview.Named | Should-Be "OU=Groups,$script:SeedRootDn"
                $preview.Warnings | Should-MatchString "organisational unit 'OU=RealTeam"

                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -RemoveOUs -Force -PassThru -WarningAction SilentlyContinue

                    $result.OUsRemoved | Should-Be 1
                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly
                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        $Identity -eq "OU=Groups,$script:TeardownRoot"
                    }
                }
            }

            It 'removes the units that exist and reports no error for the others' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -RemoveOUs -Force -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADOrganizationalUnit -Times 3 -Exactly
                    $result.OUsRemoved | Should-Be 3
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }
        }

        Context 'Ownership is proved before anything is deleted' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Remove-ADUser { }
                    Mock Remove-ADGroup { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Get-GPO { $null }
                }
            }

            It 'leaves an untagged object alone even though it sits in the container' {
                # The gap this closes. The sweeps find objects by SearchBase, which says where a
                # thing is and nothing about who put it there. A real group moved into
                # OU=ZZ-TEST-TestData was being deleted without comment.
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'Finance Payroll Admins'
                                DistinguishedName = 'CN=Finance Payroll Admins,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                            })
                    }

                    Remove-ADEnvironment -Force -WarningAction SilentlyContinue | Out-Null

                    Should-NotInvoke Remove-ADGroup
                }
            }

            It 'names what it declined to delete, rather than silently skipping it' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'Finance Payroll Admins'
                                DistinguishedName = 'CN=Finance Payroll Admins,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                            })
                    }

                    $warnings = @()
                    Remove-ADEnvironment -Force -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null

                    ($warnings -join ' ') | Should-MatchString 'Finance Payroll Admins'
                    ($warnings -join ' ') | Should-MatchString 'cannot prove it created it'
                }
            }

            It 'still deletes an object that carries the tag' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ Name = 'ZZ-TEST-Engineering'
                                DistinguishedName = 'CN=ZZ-TEST-Engineering,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                                adminDescription = 'ZZ-TEST-seed'
                            })
                    }

                    Remove-ADEnvironment -Force -WarningAction SilentlyContinue | Out-Null

                    Should-Invoke Remove-ADGroup -Times 1 -Exactly
                }
            }

            It 'reports a tagged object that has been moved out of the container' {
                # An object of ours outside the tree is invisible to every SearchBase sweep. It is
                # reported rather than removed, because the typed sweeps are what know how to delete
                # each class - this only has to make sure nobody has to find it by hand.
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ ObjectClass = 'group'
                                DistinguishedName = 'CN=ZZ-TEST-Stray,CN=Users,DC=contoso,DC=com'
                            })
                    }

                    $warnings = @()
                    Remove-ADEnvironment -Force -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null

                    ($warnings -join ' ') | Should-MatchString 'ZZ-TEST-Stray'
                    ($warnings -join ' ') | Should-MatchString 'outside'
                }
            }

            It 'names only the object that was moved, not what is in the seed OU or the password policies' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADObject {
                        if ($SearchBase -ne 'DC=contoso,DC=com') { return }
                        $policies = 'CN=Password Settings Container,CN=System,DC=contoso,DC=com'
                        $seedGroups = 'OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                        foreach ($name in "CN=ZZ-TEST-executives,$policies", 'CN=ZZ-TEST-Stray,CN=Users,DC=contoso,DC=com',
                            "CN=EdgeCase Short Expiry,$policies", "CN=ZZ-TEST-Sales,$seedGroups") {
                            [PSCustomObject]@{ ObjectClass = 'top'; DistinguishedName = $name }
                        }
                    }

                    Remove-ADEnvironment -Force -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null

                    @($warnings) | Should-BeCollection -Count 2
                    [string]$warnings[0] | Should-BeLikeString '1 seeded object(s) carry the seed tag but sit outside*'
                    [string]$warnings[1] | Should-BeLikeString '*CN=ZZ-TEST-Stray,CN=Users,*'
                }
            }

            It 'leaves the container standing when it still holds something unowned' {
                # The hole the live run found. The sweeps correctly refused to delete an untagged
                # group, and then -RemoveOUs took its organisational unit with -Recursive, which
                # deleted the group anyway. The warning and the deletion were seconds apart.
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ DistinguishedName = 'OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADObject {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ ObjectClass = 'group'
                                DistinguishedName = 'CN=Finance Payroll Admins,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                            })
                    }
                    Mock Set-ADOrganizationalUnit { }
                    Mock Remove-ADOrganizationalUnit { }

                    $warnings = @()
                    Remove-ADEnvironment -RemoveOUs -Force -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null

                    Should-NotInvoke Remove-ADOrganizationalUnit
                    ($warnings -join ' ') | Should-MatchString 'Not removing'
                }
            }

            It 'removes the container when everything left inside is ours' {
                InModuleScope TestEnvironment {
                    Mock Get-ADUser { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @([PSCustomObject]@{ DistinguishedName = 'OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADObject { @() }
                    Mock Set-ADOrganizationalUnit { }
                    Mock Remove-ADOrganizationalUnit { }

                    Remove-ADEnvironment -RemoveOUs -Force -WarningAction SilentlyContinue | Out-Null

                    # The container itself is removed exactly once, and nothing outside it is removed.
                    # The count of sub-OU removals follows the function's own list and this mock, which
                    # answers every query with the same OU, so it is not pinned.
                    Should-Invoke Remove-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter { $Identity -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                    Should-Invoke Remove-ADOrganizationalUnit -Times 0 -Exactly -ParameterFilter { $Identity -notlike '*OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                }
            }
        }

        Context 'Contacts' {
            # The edge case contact is neither a user nor a computer, so it used to go only when
            # -RemoveOUs deleted its OU, and a teardown without that switch left it behind.

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-GPO { $null }
                    Mock Get-ADObject { @() }
                    Mock Get-ADObject -ParameterFilter { $LDAPFilter -eq '(objectClass=contact)' } {
                        # Nothing to delete until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                        @(
                            [PSCustomObject]@{ Name = 'EdgeCase Contact'
                                DistinguishedName = 'CN=EdgeCase Contact,OU=MixedMembership,OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                                adminDescription = 'ZZ-TEST-seed'
                            }
                            [PSCustomObject]@{ Name = 'Payroll Vendor'
                                DistinguishedName = 'CN=Payroll Vendor,OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                            }
                        )
                    }
                    Mock Remove-ADObject { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }
            }

            It 'removes a tagged contact under the seed OU without -RemoveOUs, and leaves an untagged one' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Force -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADObject -Times 1 -Exactly
                    Should-Invoke Remove-ADObject -Times 1 -Exactly -ParameterFilter { $Identity -like 'CN=EdgeCase Contact,*' }
                    Should-Invoke Get-ADObject -Times 1 -Exactly -ParameterFilter { $LDAPFilter -eq '(objectClass=contact)' -and $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
                    $result.ContactsRemoved | Should-Be 1
                    $result.TotalRemoved | Should-Be 1
                    ($warnings -join ' ') | Should-MatchString 'Payroll Vendor'
                }
            }

            It 'keeps the contacts with -Keep Users' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Keep Users -Force -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADObject
                    $result.ContactsRemoved | Should-Be 0
                }
            }

            It 'removes no contact with -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Force -WhatIf -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADObject
                    $result.ContactsRemoved | Should-Be 0
                }
            }
        }

        Context 'A yes is not followed by a question per object' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    # Only the user is found, and only once the preference has been reset. Without the
                    # reset there is nothing to delete, so the test fails on the missing delete rather
                    # than stopping at a ShouldProcess prompt that an attached console would wait on.
                    Mock Get-ADUser {
                        if ($ConfirmPreference -ne 'None' -or $SearchBase -like 'OU=ServiceAccounts,*') { return @() }
                        @([PSCustomObject]@{ Name = 'u1'; DistinguishedName = 'CN=u1,DC=contoso,DC=com'; adminDescription = 'ZZ-TEST-seed' })
                    }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    $script:ConfirmSeen = [System.Collections.Generic.List[string]]::new()
                    Mock Remove-ADUser { $script:ConfirmSeen.Add([string]$ConfirmPreference) }
                    # No vault is registered, so the run asks nothing about one. That question is
                    # not gated by discovery, and it would be the one prompt a missing reset left.
                    Mock Get-SecretVault { $null }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                    Mock Confirm-TestTeardown { $true }
                }
            }

            It 'deletes without asking again about each object once the question is answered yes' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    $result.Cancelled | Should-BeFalse
                    Should-Invoke Remove-ADUser -Times 1 -Exactly -ParameterFilter { $Identity -eq 'CN=u1,DC=contoso,DC=com' }
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                    Should-NotInvoke Remove-ADTestSecretVault
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'hands on -VaultPassword, and counts the secrets of a vault that stays registered' {
                InModuleScope TestEnvironment {
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    Mock Get-TestSecretVault { [PSCustomObject]@{ Name = 'ADTestEnvironment' } }
                    Mock Remove-ADTestSecretVault {
                        [PSCustomObject]@{
                            VaultRemoved = $false
                            SecretsRemoved = 1
                            SecretStoreReset = $false
                            Errors = @('one secret was left')
                        }
                    }

                    $removeArgs = @{
                        VaultPassword = $script:OwnPassword
                        Force = $true
                        PassThru = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-ADEnvironment @removeArgs 6>$null

                    Should-Invoke Remove-ADTestSecretVault -Times 1 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                    $result.VaultsRemoved | Should-Be 0
                    $result.SecretsRemoved | Should-Be 1
                    $result.Errors -join ' ' | Should-BeLikeString '*one secret was left*'
                }
            }

            It 'removes a registered vault once, under the same answer' {
                InModuleScope TestEnvironment {
                    # Registered only once the preference has been reset, as the user is found: the
                    # vault question is the one ShouldProcess discovery does not gate.
                    Mock Get-SecretVault {
                        if ($ConfirmPreference -ne 'None') { return }
                        [PSCustomObject]@{ Name = 'ADTestEnvironment' }
                    }
                    Mock Remove-ADTestSecretVault {
                        $script:ConfirmSeen.Add([string]$ConfirmPreference)
                        @{ VaultRemoved = $true; VaultExists = $true; SecretsRemoved = 0; Errors = @() }
                    }

                    $result = Remove-ADEnvironment -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    Should-Invoke Remove-ADTestSecretVault -Times 1 -Exactly -ParameterFilter { $VaultName -eq 'ADTestEnvironment' }
                    $result.VaultsRemoved | Should-Be 1
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                }
            }
        }

        # -ResetSecretStore reaches the vault helper whether or not a vault is registered, because
        # the helper resets the store either way. These tests are about where the switch goes and
        # what the run reports, not about how many questions it asks, so they pass -Confirm:$false
        # and cannot prompt whatever the teardown does with its preference.
        Context 'A store reset with no vault registered' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Get-SecretVault { $null }
                    Mock Remove-ADTestSecretVault {
                        @{
                            VaultRemoved = $false; VaultExists = $false; SecretStoreReset = $true
                            SecretsRemoved = 0; Errors = @()
                        }
                    }
                    Mock Confirm-TestTeardown { $true }
                }
            }

            It 'warns once that -GlobalVault has no effect, and only when it is given' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -Confirm:$false -GlobalVault -WarningVariable withSwitch -WarningAction SilentlyContinue
                    $null = Remove-ADEnvironment -Confirm:$false -WarningVariable withoutSwitch -WarningAction SilentlyContinue

                    @($withSwitch | Where-Object { "$_" -like '-GlobalVault has no effect*' }) |
                        Should-BeCollection -Count 1
                    @($withoutSwitch | Where-Object { "$_" -like '*GlobalVault*' }) | Should-BeCollection -Count 0
                }
            }

            It 'still resets the store under -ResetSecretStore' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -ResetSecretStore -Confirm:$false -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Remove-ADTestSecretVault -Times 1 -Exactly -ParameterFilter { $ResetSecretStore }
                    $result.VaultsRemoved | Should-Be 0
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'reports the reset, and the missing vault once' {
                InModuleScope TestEnvironment {
                    $null = Remove-ADEnvironment -ResetSecretStore -Confirm:$false -PassThru -WarningAction SilentlyContinue

                    Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*Deleted every secret in the SecretStore*' }
                    Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like "*vault 'ADTestEnvironment' was not found*" }
                }
            }

            It 'asks nothing about the vault and calls no helper without -ResetSecretStore' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Confirm:$false -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADTestSecretVault
                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'reads the error for a vault that is not registered as no vault, and reports no error' {
                InModuleScope TestEnvironment {
                    # As SecretManagement 1.1.2 answers a name that is not registered.
                    Mock Get-SecretVault {
                        Write-Error -ErrorRecord ([System.Management.Automation.ErrorRecord]::new(
                                [System.Management.Automation.ItemNotFoundException]::new(
                                    'Vault ADTestEnvironment does not exist in registry.'),
                                'GetSecretVaultNotFound',
                                [System.Management.Automation.ErrorCategory]::ObjectNotFound,
                                'ADTestEnvironment'))
                    }

                    $result = Remove-ADEnvironment -Confirm:$false -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADTestSecretVault
                    @($result.Errors) | Should-BeCollection -Count 0
                    Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { "$MessageData" -like "*vault 'ADTestEnvironment' was not found*" }
                }
            }
        }

        Context 'A vault lookup that fails' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser { @() }
                    Mock Get-ADComputer { @() }
                    Mock Get-ADGroup { @() }
                    Mock Get-ADOrganizationalUnit { @() }
                    Mock Get-ADFineGrainedPasswordPolicy { @() }
                    Mock Get-ADObject { @() }
                    Mock Get-SecretVault {
                        throw [System.IO.IOException]::new('The vault registry file is in use.')
                    }
                    Mock Remove-ADTestSecretVault {
                        @{
                            VaultRemoved = $true; VaultExists = $true; SecretStoreReset = $true
                            SecretsRemoved = 0; Errors = @()
                        }
                    }
                    Mock Confirm-TestTeardown { $true }
                }
            }

            It 'reports the failure as an error and does not say the vault was not found' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -Confirm:$false -PassThru -WarningVariable warnings -WarningAction SilentlyContinue

                    $found = @($result.Errors | Where-Object { $_ -like 'SecretStore vault search error:*registry file is in use*' })
                    $found | Should-BeCollection -Count 1
                    @($warnings | Where-Object { "$_" -like "*looking for SecretStore vault 'ADTestEnvironment'*" }) |
                        Should-BeCollection -Count 1
                    Should-NotInvoke Write-TestInformation -ParameterFilter { "$MessageData" -like '*was not found*' }
                    Should-NotInvoke Remove-ADTestSecretVault
                }
            }

            It 'does not reset a store it could not read, even under -ResetSecretStore' {
                InModuleScope TestEnvironment {
                    $result = Remove-ADEnvironment -ResetSecretStore -Confirm:$false -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADTestSecretVault
                    $result.VaultsRemoved | Should-Be 0
                    @($result.Errors | Where-Object { $_ -like 'SecretStore vault search error:*' }) |
                        Should-BeCollection -Count 1
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'A removal that fails is an error, not a removal' {
            # Each removal cmdlet writes an error that does not stop it, so only -ErrorAction Stop on
            # the call keeps the counter after it from running.

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:TeardownRoot = "OU=$($script:ADTestRootName),DC=contoso,DC=com"
                    # Nothing to delete until the reset has run, so a missing reset fails a count
                    # instead of stopping at a per-object prompt in an attached terminal.
                    $script:NewOwned = {
                        param([string]$Name, [string]$Parent)
                        if ($ConfirmPreference -ne 'None') { return }
                        [PSCustomObject]@{ Name = $Name; adminDescription = 'ZZ-TEST-seed'
                            DistinguishedName = "CN=$Name,$Parent"
                        }
                    }
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Get-ADUser {
                        if ($SearchBase -like 'OU=ServiceAccounts,*') {
                            & $script:NewOwned 'svc1' "OU=ServiceAccounts,$script:TeardownRoot"
                        } else {
                            & $script:NewOwned 'u1' "OU=Users,$script:TeardownRoot"
                        }
                    }
                    Mock Get-ADComputer { & $script:NewOwned 'c1' "OU=Devices,$script:TeardownRoot" }
                    Mock Get-ADGroup { & $script:NewOwned 'g1' "OU=Groups,$script:TeardownRoot" }
                    Mock Get-ADFineGrainedPasswordPolicy { & $script:NewOwned 'p1' 'CN=System,DC=contoso,DC=com' }
                    Mock Get-ADOrganizationalUnit {
                        if ($null -eq $Identity -or $ConfirmPreference -ne 'None') { return }
                        if ([string]$Identity -ne $script:TeardownRoot) {
                            throw (& $script:NewLookupError 'ObjectNotFound' 'Directory object not found')
                        }
                        [PSCustomObject]@{ DistinguishedName = [string]$Identity; adminDescription = 'ZZ-TEST-seed' }
                    }
                    Mock Get-ADObject { @() }
                    Mock Get-ADObject -ParameterFilter { $LDAPFilter -eq '(objectClass=contact)' } {
                        & $script:NewOwned 'x1' "OU=EdgeCases,$script:TeardownRoot"
                    }
                    Mock Set-ADOrganizationalUnit { }
                    foreach ($command in 'Remove-ADUser', 'Remove-ADComputer', 'Remove-ADGroup', 'Remove-ADObject',
                        'Remove-ADFineGrainedPasswordPolicy', 'Remove-ADOrganizationalUnit') {
                        Mock $command { Write-Error 'Access is denied' }
                    }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }
            }

            # Remove-ADUser removes the user u1 and the service account svc1 alike, so it is asked twice.
            It 'reports <Kind> it could not remove and does not count it' -ForEach @(
                @{ Kind = 'a user'; Command = 'Remove-ADUser'; Counter = 'UsersRemoved'; Times = 2
                    Message = 'User removal error: u1'
                }
                @{ Kind = 'a device'; Command = 'Remove-ADComputer'; Counter = 'DevicesRemoved'; Times = 1
                    Message = 'Device removal error: c1'
                }
                @{ Kind = 'a service account'; Command = 'Remove-ADUser'; Counter = 'UsersRemoved'; Times = 2
                    Message = 'Service account removal error: svc1'
                }
                @{ Kind = 'a group'; Command = 'Remove-ADGroup'; Counter = 'GroupsRemoved'; Times = 1
                    Message = 'Group removal error: g1'
                }
                @{ Kind = 'a contact'; Command = 'Remove-ADObject'; Counter = 'ContactsRemoved'; Times = 1
                    Message = 'Contact removal error: x1'
                }
                @{ Kind = 'a password policy'; Command = 'Remove-ADFineGrainedPasswordPolicy'; Times = 1
                    Counter = 'PoliciesRemoved'; Message = 'Password policy removal error: p1'
                }
                @{ Kind = 'an organisational unit'; Command = 'Remove-ADOrganizationalUnit'; Times = 1
                    Counter = 'OUsRemoved'; Message = 'OU removal error: OU=*'
                }
            ) {
                $values = @{ Command = $Command; Counter = $Counter; Message = $Message; Times = $Times }
                InModuleScope TestEnvironment -Parameters $values {
                    param($Command, $Counter, $Message, $Times)

                    $result = Remove-ADEnvironment -RemoveOUs -Force -PassThru -WarningAction SilentlyContinue

                    Should-Invoke $Command -Times $Times -Exactly
                    $result.PSObject.Properties[$Counter] | Should-NotBeNull
                    $result.$Counter | Should-Be 0
                    $result.TotalRemoved | Should-Be 0
                    @($result.Errors | Where-Object { $_ -like $Message }) | Should-BeCollection -Count 1
                }
            }
        }

        Context 'A search that fails is an error, and a container that is not there is not' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:SeedTag = (Get-ADTestSeedMarker).Tag
                    $script:SeedZones = Get-ADTestSeedZone -Domain @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' }
                    Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
                    Mock Import-Module { }
                    Mock Get-ADUser { }
                    Mock Get-ADComputer { }
                    Mock Get-ADGroup { }
                    Mock Get-ADObject { }
                    Mock Get-ADFineGrainedPasswordPolicy { }
                    Mock Get-ADOrganizationalUnit { }
                    Mock Get-GPO { }
                    Mock Get-DnsServerZone { }
                    Mock Get-DnsServerResourceRecord { }
                    Mock Get-ADTestDnsZoneObject { }
                    Mock Remove-DnsServerZone { }
                    Mock Remove-DnsServerResourceRecord { }
                    Mock Remove-ADTestSecretVault {
                        @{ VaultRemoved = $false; VaultExists = $false; SecretsRemoved = 0; Errors = @() }
                    }
                }
            }

            It 'reports a failed search for <Kind>' -ForEach @(
                @{ Kind = 'users'; Command = 'Get-ADUser'; Base = 'OU=ZZ-*'; Label = 'User' }
                @{ Kind = 'devices'; Command = 'Get-ADComputer'; Base = '*'; Label = 'Device' }
                @{ Kind = 'service accounts'; Command = 'Get-ADUser'; Base = 'OU=ServiceAccounts,*'; Label = 'Service account' }
                @{ Kind = 'groups'; Command = 'Get-ADGroup'; Base = '*'; Label = 'Group' }
                @{ Kind = 'contacts'; Command = 'Get-ADObject'; Base = 'OU=*'; Label = 'Contact' }
                @{ Kind = 'objects moved out of the seed OU'; Command = 'Get-ADObject'; Base = 'DC=*'; Label = 'Moved object' }
                @{ Kind = 'password policies'; Command = 'Get-ADFineGrainedPasswordPolicy'; Base = '*'; Label = 'Password policy' }
                @{ Kind = 'the Group Policy object'; Command = 'Get-GPO'; Base = '*'; Label = 'Group Policy' }
                @{ Kind = 'edge case units'; Command = 'Get-ADOrganizationalUnit'; Base = 'OU=EdgeCases,*'; Label = 'Edge case OU' }
                @{ Kind = 'user units'; Command = 'Get-ADOrganizationalUnit'; Base = 'OU=Users,*'; Label = 'User OU' }
            ) {
                $values = @{ Command = $Command; Base = $Base; Label = $Label }
                InModuleScope TestEnvironment -Parameters $values {
                    param($Command, $Base, $Label)
                    $script:FailingBase = $Base
                    # An error that does not stop the cmdlet, so only -ErrorAction Stop reports it.
                    Mock $Command {
                        $base = if (Test-Path -Path 'Variable:SearchBase') { [string]$SearchBase } else { '' }
                        if ($base -like $script:FailingBase) {
                            Write-Error 'The server is not operational.' -Category ResourceUnavailable
                        }
                    }

                    $result = Remove-ADEnvironment -RemoveOUs -Force -PassThru -WarningVariable warned -WarningAction SilentlyContinue

                    @($result.Errors) | Should-BeCollection @("$Label search error: The server is not operational.")
                    @($warned) | Should-BeCollection -Count 1
                    # One step that could not search does not stop the steps after it.
                    Should-Invoke Get-GPO -Times 1 -Exactly
                }
            }

            It 'removes no unit when <Lookup> fails, and reports it' -ForEach @(
                @{ Lookup = 'the search of its contents'; Failing = 'Get-ADObject' }
                @{ Lookup = 'the lookup of the unit'; Failing = 'Get-ADOrganizationalUnit' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Failing = $Failing } {
                    param($Failing)
                    $script:TeardownRoot = "OU=$($script:ADTestRootName),DC=contoso,DC=com"
                    Mock Remove-ADOrganizationalUnit { }
                    Mock Get-ADOrganizationalUnit {
                        if ([string]$Identity -ne $script:TeardownRoot) { return }
                        [PSCustomObject]@{ DistinguishedName = $script:TeardownRoot; adminDescription = $script:SeedTag }
                    }
                    # An error that does not stop the command that writes it.
                    Mock $Failing {
                        if ($null -ne $Identity -or $Filter -eq '*') { Write-Error 'The server is not operational.' }
                    }

                    $result = Remove-ADEnvironment -RemoveOUs -Force -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Remove-ADOrganizationalUnit
                    $result.OUsRemoved | Should-Be 0
                    @($result.Errors) | Should-ContainCollection @("OU removal error: $script:TeardownRoot")
                }
            }

            It 'reports nothing on a domain that holds nothing' {
                InModuleScope TestEnvironment {
                    foreach ($command in 'Get-ADUser', 'Get-ADComputer', 'Get-ADGroup', 'Get-ADOrganizationalUnit', 'Get-GPO',
                        'Get-DnsServerZone') {
                        Mock $command { throw (& $script:NewLookupError 'ObjectNotFound' 'Not found') }
                    }
                    Mock Get-ADObject {
                        if ($SearchBase -like 'OU=*') { throw (& $script:NewLookupError 'ObjectNotFound' 'Not found') }
                    }

                    $result = Remove-ADEnvironment -RemoveOUs -Force -PassThru -WarningVariable warned -WarningAction SilentlyContinue

                    @($result.Errors) | Should-BeCollection -Count 0
                    @($warned) | Should-BeCollection -Count 0
                    $result.TotalRemoved | Should-Be 0
                }
            }

            It 'reports a seeded DNS zone it could not ask the server about' {
                InModuleScope TestEnvironment {
                    Mock Get-DnsServerZone { throw (& $script:NewLookupError 'NotSpecified' 'The RPC server is unavailable.') }
                    Mock Get-ADTestDnsZoneObject {
                        if ($ZoneName -eq $script:SeedZones.Forward) { [PSCustomObject]@{ adminDescription = $script:SeedTag } }
                    }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningVariable warned -WarningAction SilentlyContinue

                    @($result.Errors) | Should-BeCollection @("DNS zone search error: $($script:SeedZones.Forward)")
                    @($warned) | Should-BeCollection -Count 1
                    Should-NotInvoke Remove-DnsServerZone
                }
            }

            It 'reports nothing when the controller runs no DNS and the directory holds <Holds>' -ForEach @(
                @{ Holds = 'no such zone'; Tag = '' }
                @{ Holds = 'a zone of that name without the seed tag'; Tag = 'somebody else' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Tag = $Tag } {
                    param($Tag)
                    $script:ZoneTag = $Tag
                    Mock Get-DnsServerZone { throw (& $script:NewLookupError 'NotSpecified' 'The RPC server is unavailable.') }
                    Mock Get-ADTestDnsZoneObject {
                        if ($script:ZoneTag) { [PSCustomObject]@{ adminDescription = $script:ZoneTag } }
                    }

                    $result = Remove-ADEnvironment -Force -PassThru

                    @($result.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'reports each DNS zone the directory could not be asked about, when the DNS server <State>' -ForEach @(
                @{ State = 'lists it'; Answers = $true }
                @{ State = 'does not answer either'; Answers = $false }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Answers = $Answers } {
                    param($Answers)
                    $script:DnsAnswers = $Answers
                    Mock Get-DnsServerZone {
                        if (-not $script:DnsAnswers) { throw (& $script:NewLookupError 'NotSpecified' 'The RPC server is unavailable.') }
                        [PSCustomObject]@{ ZoneName = $Name }
                    }
                    Mock Get-ADTestDnsZoneObject { throw (& $script:NewLookupError 'ResourceUnavailable' 'The server is down.') }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningVariable warned -WarningAction SilentlyContinue

                    @($result.Errors) | Should-BeCollection @(
                        "DNS zone search error: $($script:SeedZones.Forward)"
                        "DNS zone search error: $($script:SeedZones.Reverse)"
                    )
                    @($warned) | Should-BeCollection -Count 2
                    Should-NotInvoke Remove-DnsServerZone
                }
            }

            It 'removes a seeded zone, and <Outcome>' -ForEach @(
                @{ Outcome = 'reports a delegation it could not look up'; Category = 'NotSpecified'; Reported = 1 }
                @{ Outcome = 'reports nothing when there is no delegation'; Category = 'ObjectNotFound'; Reported = 0 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Category = $Category; Reported = $Reported } {
                    param($Category, $Reported)
                    $script:RecordError = & $script:NewLookupError $Category 'No answer'
                    Mock Get-DnsServerZone {
                        if ($ConfirmPreference -eq 'None' -and $Name -eq $script:SeedZones.Forward) {
                            [PSCustomObject]@{ ZoneName = $Name }
                        }
                    }
                    Mock Get-ADTestDnsZoneObject { [PSCustomObject]@{ adminDescription = $script:SeedTag } }
                    Mock Get-DnsServerResourceRecord { throw $script:RecordError }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    $result.DnsZonesRemoved | Should-Be 1
                    @($result.Errors) | Should-BeCollection -Count $Reported
                    @($result.Errors | Where-Object { $_ -notlike 'DNS delegation removal error: *' }) |
                        Should-BeCollection -Count 0
                }
            }

            It 'skips the <Module> step, and reports <Reported> error(s) when the module <Problem>' -ForEach @(
                @{ Module = 'DnsServer'; Search = 'Get-DnsServerZone'; Problem = 'does not load'; Installed = $true; Reported = 1 }
                @{ Module = 'DnsServer'; Search = 'Get-DnsServerZone'; Problem = 'is not installed'; Installed = $false; Reported = 0 }
                @{ Module = 'GroupPolicy'; Search = 'Get-GPO'; Problem = 'does not load'; Installed = $true; Reported = 1 }
                @{ Module = 'GroupPolicy'; Search = 'Get-GPO'; Problem = 'is not installed'; Installed = $false; Reported = 0 }
            ) {
                $values = @{ Module = $Module; Search = $Search; Installed = $Installed; Reported = $Reported }
                InModuleScope TestEnvironment -Parameters $values {
                    param($Module, $Search, $Installed, $Reported)
                    $script:BrokenModule = $Module
                    $script:ImportFailure = if ($Installed) {
                        [System.InvalidOperationException]::new('The module is broken')
                    } else {
                        [System.IO.FileNotFoundException]::new('No such module')
                    }
                    Mock Import-Module { if ($Name -eq $script:BrokenModule) { throw $script:ImportFailure } }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    @($result.Errors) | Should-BeCollection -Count $Reported
                    Should-NotInvoke $Search
                }
            }

            It 'reports a Group Policy removal that fails because a file was not found' {
                # .NET turns the COM result 0x80070002 into the exception a missing module gives.
                InModuleScope TestEnvironment {
                    $script:PolicySetting = Get-ADTestPolicySetting -DomainDN 'DC=contoso,DC=com'
                    Mock Get-GPInheritance { [PSCustomObject]@{ GpoLinks = @() } }
                    Mock Get-GPO {
                        if ($ConfirmPreference -ne 'None') { return }
                        [PSCustomObject]@{
                            Id = [guid]'11111111-2222-3333-4444-555555555555'
                            DisplayName = $script:PolicySetting.Name
                            Description = $script:PolicySetting.Marker
                        }
                    }
                    Mock Remove-GPO { throw [System.IO.FileNotFoundException]::new('A policy file was not found') }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    $result.GroupPoliciesRemoved | Should-Be 0
                    @($result.Errors) | Should-BeCollection @('Group Policy removal error: A policy file was not found')
                }
            }

            It 'reports a DNS step that fails because a file was not found' {
                InModuleScope TestEnvironment {
                    Mock Get-ADTestSeedZone { throw [System.IO.FileNotFoundException]::new('A file was not found') }

                    $result = Remove-ADEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    @($result.Errors) | Should-BeCollection @('DNS zone removal error: A file was not found')
                }
            }
        }
    }
}
