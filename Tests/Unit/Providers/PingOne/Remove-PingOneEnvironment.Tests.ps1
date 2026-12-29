#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Teardown safety for the PingOne provider.

    Two failure modes are pinned here, because neither produces an error:

    1. -Force defeating -WhatIf. A guard written "if ($Force -or ShouldProcess(...))"
       short-circuits, and "Remove-... -Force -WhatIf" really deletes. The only way to catch it
       is a test asserting that nothing was deleted.

    2. A confirmation that does not stop anything. A refusal handled by returning from begin{}
       ends that block and nothing else, so the deletion goes ahead - and a non-interactive
       session, which cannot answer, always takes that path.

    Every call is mocked. This suite must never reach an environment.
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
            'ConfirmSeen', 'Deleted', 'RefusedType'
        )
    }
}


Describe 'Remove-PingOneEnvironment' -Tag 'Unit', 'Public', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-PingOneConnection {
                @{
                    EnvironmentId = '00000000-0000-4000-8000-000000000001'
                    EnvironmentName = 'Test'
                    Prefix = 'ZZ-TEST-'
                    EmailDomain = 'pingonelab.example.com'
                }
            }
            Mock Write-TestMessage { }

            Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq 'Applications' } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{ id = 'a1'; name = 'ZZ-TEST-App' })
            }
            Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq 'Resources' } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{ id = 'r1'; name = 'ZZ-TEST-Api' })
            }
            Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq 'Users' } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{ id = 'u1'; username = 'zz-test-ada' })
            }
            Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq 'Groups' } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{ id = 'g1'; name = 'ZZ-TEST-Group' })
            }
            Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq 'Populations' } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{ id = 'p1'; name = 'ZZ-TEST-Staff' })
            }
            Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq 'Attributes' } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{ id = 't1'; name = 'zzTestSeedTag'; SchemaId = 's1' })
            }

            $script:Deleted = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'DELETE' } {
                $script:Deleted.Add($Path)
            }
        }
    }

    Context 'Core Functionality' {

        Context 'WhatIf wins over Force' {

            It 'deletes nothing with -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-PingOneEnvironment -Force -WhatIf 6>$null
                    Should-NotInvoke Invoke-PingOneRequest -ParameterFilter { $Method -eq 'DELETE' }
                }
            }

            It 'reports nothing removed under -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $result = Remove-PingOneEnvironment -Force -WhatIf -PassThru 6>$null
                    $result.TotalRemoved | Should-Be 0
                }
            }

            It 'previews without -Force rather than treating the preview as a refusal' {
                # Asking for an answer before showing what would happen made -WhatIf unusable from
                # anything non-interactive. A preview must skip the question, list what it would
                # remove, and remove none of it.
                InModuleScope TestEnvironment {
                    $result = Remove-PingOneEnvironment -WhatIf -PassThru 6>$null
                    $result.Cancelled | Should-BeFalse
                    Should-Invoke Get-PingOneSeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Users' }
                    Should-NotInvoke Invoke-PingOneRequest -ParameterFilter { $Method -eq 'DELETE' }
                }
            }
        }

        Context 'A refusal actually stops the run' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # The answer is mocked rather than left to the host. These tests once relied on
                    # the test host being unable to prompt, and in a real terminal the prompt was
                    # asked, and the suite waited for somebody to type.
                    Mock Confirm-TestTeardown { $false }
                }
            }

            It 'deletes nothing when there is no -Force and the question is refused or cannot be asked' {
                InModuleScope TestEnvironment {
                    $null = Remove-PingOneEnvironment 6>$null
                    Should-NotInvoke Invoke-PingOneRequest -ParameterFilter { $Method -eq 'DELETE' }
                }
            }

            It 'reports the cancellation, with nothing removed' {
                InModuleScope TestEnvironment {
                    $result = Remove-PingOneEnvironment -PassThru 6>$null
                    $result.Cancelled | Should-BeTrue
                    $result.TotalRemoved | Should-Be 0
                }
            }

            It 'does not even enumerate what it would remove once refused' {
                InModuleScope TestEnvironment {
                    $null = Remove-PingOneEnvironment 6>$null
                    Should-NotInvoke Get-PingOneSeededObject
                }
            }
        }

        Context 'Force removes, in the only order PingOne accepts' {

            It 'removes one of each type with -Force' {
                InModuleScope TestEnvironment {
                    $result = Remove-PingOneEnvironment -Force -PassThru 6>$null
                    $result | Should-HaveType 'PingOneTeardownResult'
                    $result.Cancelled | Should-BeFalse
                    $result.TotalRemoved | Should-Be 6
                }
            }

            It 'removes applications before resources, users before populations, and attributes last' {
                # Populations can only be deleted empty, and PingOne refuses to delete a custom
                # attribute while a user still holds a value in it.
                InModuleScope TestEnvironment {
                    $null = Remove-PingOneEnvironment -Force 6>$null
                    $order = @($script:Deleted)

                    $index = {
                        param($Start)
                        for ($i = 0; $i -lt $order.Count; $i++) { if ($order[$i].StartsWith($Start)) { return $i } }
                        return -1
                    }

                    (& $index 'applications/') | Should-BeLessThan (& $index 'resources/')
                    (& $index 'users/') | Should-BeLessThan (& $index 'populations/')
                    (& $index 'groups/') | Should-BeLessThan (& $index 'populations/')
                    $order[-1] | Should-MatchString '^schemas/.+/attributes/'
                }
            }
        }

        Context 'Keep' {

            It 'leaves the kept type alone' {
                InModuleScope TestEnvironment {
                    $null = Remove-PingOneEnvironment -Force -Keep Applications 6>$null
                    @($script:Deleted | Where-Object { $_ -like 'applications/*' }) | Should-BeCollection -Count 0
                }
            }
        }

        Context 'A yes is not followed by a question per object' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Only the user is found, and only once the preference has been reset. Without the
                    # reset there is nothing to delete, so the test fails on the missing delete rather
                    # than stopping at a ShouldProcess prompt that an attached console would wait on.
                    # Defined after the filtered mocks above, so Pester tries it first.
                    Mock Get-PingOneSeededObject -ParameterFilter { $true } {
                        if ($Type -ne 'Users' -or $ConfirmPreference -ne 'None') { return @() }
                        @([PSCustomObject]@{ id = 'u1'; username = 'zz-test-ada' })
                    }
                    $script:ConfirmSeen = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-PingOneRequest -ParameterFilter { $Method -eq 'DELETE' } {
                        $script:Deleted.Add($Path)
                        $script:ConfirmSeen.Add([string]$ConfirmPreference)
                    }
                    Mock Confirm-TestTeardown { $true }
                }
            }

            It 'deletes without asking again about each object once the question is answered yes' {
                InModuleScope TestEnvironment {
                    $null = Remove-PingOneEnvironment 6>$null

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    @($script:Deleted | Where-Object { $_ -like '*users/u1' }) | Should-BeCollection -Count 1
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'A listing that PingOne refused' {

            It 'removes none of the <Refused>, says so, and goes on with the rest' -ForEach @(
                # A population is deleted only when it is empty, and an attribute when no user holds a value, so a
                # refused listing of the users leaves both.
                @{
                    Refused = 'Applications'
                    Deleted = 'resources/r1', 'users/u1', 'groups/g1', 'populations/p1', 'schemas/s1/attributes/t1'
                }
                @{
                    Refused = 'Resources'
                    Deleted = 'applications/a1', 'users/u1', 'groups/g1', 'populations/p1',
                    'schemas/s1/attributes/t1'
                }
                @{
                    Refused = 'Users'
                    Deleted = 'applications/a1', 'resources/r1', 'groups/g1'
                }
                @{
                    Refused = 'Groups'
                    Deleted = 'applications/a1', 'resources/r1', 'users/u1', 'populations/p1',
                    'schemas/s1/attributes/t1'
                }
                @{
                    Refused = 'Populations'
                    Deleted = 'applications/a1', 'resources/r1', 'users/u1', 'groups/g1',
                    'schemas/s1/attributes/t1'
                }
                @{
                    Refused = 'Attributes'
                    Deleted = 'applications/a1', 'resources/r1', 'users/u1', 'groups/g1', 'populations/p1'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Refused = $Refused; Deleted = $Deleted } {
                    param($Refused, $Deleted)
                    $script:RefusedType = $Refused
                    Mock Get-PingOneSeededObject -ParameterFilter { $Type -eq $script:RefusedType } {
                        throw 'PingOne refused the listing: HTTP 503'
                    }

                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                    $result = Remove-PingOneEnvironment -Force -PassThru -ErrorAction Continue @quiet 6>$null

                    @($script:Deleted) | Should-BeCollection $Deleted
                    $result.Errors[0] | Should-Be ("Could not list the seeded $($Refused.ToLowerInvariant()), " +
                        'so none was removed: PingOne refused the listing: HTTP 503')
                    @($result.Errors | Where-Object { $_ -like '*were not removed*' }) |
                        Should-BeCollection -Count $(if ($Refused -eq 'Users') { 2 } else { 0 })
                    @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                }
            }
        }

        Context 'Keep' {

            It 'refuses to remove populations or attributes while keeping the users that depend on them' {
                InModuleScope TestEnvironment {
                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                    $result = Remove-PingOneEnvironment -Force -Keep Users -PassThru @quiet 6>$null
                    @($script:Deleted | Where-Object { $_ -like 'populations/*' }) | Should-BeCollection -Count 0
                    @($script:Deleted | Where-Object { $_ -like 'schemas/*' }) | Should-BeCollection -Count 0
                    $result.Errors | Should-BeCollection -Count 2
                    @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                }
            }
        }
    }
}
