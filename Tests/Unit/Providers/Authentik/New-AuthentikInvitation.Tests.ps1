#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    An invitation's fixed data is what the enrolment prompt is pre-filled with, and it is also
    where the seed tag goes, because an invitation has no other attributes. Both halves are
    pinned: the CSV's typed fields arrive as typed values, and the tag is always there. The
    expiry is sent as an absolute time and is always in the future, because Authentik hides
    and purges an expired invitation, so one seeded expired would be invisible to the report
    and to teardown alike.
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
            'TestCreated', 'TestFlow', 'TestExisting'
        )
    }
}


Describe 'New-AuthentikInvitation' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Flows') { return @([PSCustomObject]@{ pk = 'flow-refuse'; slug = 'zz-test-contractor-enrolment' }) }
                @()
            }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST' -and $Path -eq '/stages/invitation/invitations/') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ pk = "inv-$($script:TestCreated.Count)"; name = $Body.name }
                }
                return [PSCustomObject]@{ pk = 'inv-existing'; name = $Body.name }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every invitation with the slug prefix and the tag in its fixed data' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikInvitation -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikInvitationResult'
                @($r.Invitations) | Should-All { $_ | Should-HaveType 'AuthentikInvitation' }

                $r.TotalInvitations | Should-Be 3
                $r.CreatedInvitations | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { -not $_.name.StartsWith('zz-test-') }) | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { $_.fixed_data.labSeedTag -ne 'ZZ-TEST-seed' }) | Should-BeCollection -Count 0
            }
        }

        It 'types the fixed data and keeps the single-use flag' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikInvitation -Confirm:$false

                $batch = $script:TestCreated | Where-Object { $_.name -eq 'zz-test-contractor-batch' }
                $batch.fixed_data.labIsContractor | Should-BeTrue
                $batch.fixed_data.labDepartment | Should-Be 'Contractors'
                $batch.single_use | Should-BeFalse

                $hire = $script:TestCreated | Where-Object { $_.name -eq 'zz-test-new-hire-pending' }
                $hire.single_use | Should-BeTrue
                $hire.fixed_data.name | Should-Be 'Pending Hire'
            }
        }

        It 'ties an invitation to the seeded flow its row names, and only that one' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikInvitation -PassThru -Confirm:$false

                ($script:TestCreated | Where-Object { $_.name -eq 'zz-test-contractor-batch' }).flow | Should-Be 'flow-refuse'
                @($script:TestCreated | Where-Object { $_.name -ne 'zz-test-contractor-batch' -and $_.ContainsKey('flow') }) | Should-BeCollection -Count 0
                ($r.Invitations | Where-Object -Property Key -EQ -Value 'contractor-batch').Flow |
                    Should-Be 'Contractor-Enrolment'
            }
        }

        It 'sends an absolute expiry, always in the future' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikInvitation -PassThru -Confirm:$false

                @($script:TestCreated).Count | Should-BeGreaterThan 0
                foreach ($body in $script:TestCreated) {
                    ([DateTimeOffset]::Parse($body.expires)) | Should-BeGreaterThan ([DateTimeOffset]::UtcNow)
                }
                $long = $script:TestCreated | Where-Object { $_.name -eq 'zz-test-forgotten-offer' }
                ([DateTimeOffset]::Parse($long.expires)) | Should-BeGreaterThan ([DateTimeOffset]::UtcNow.AddDays(300))
                ($r.Invitations | Where-Object -Property Key -EQ -Value 'new-hire-pending').Expires | Should-BeGreaterThan ([DateTime]::UtcNow.AddDays(13))
            }
        }

        It 'updates an invitation that already exists rather than creating a second' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @([PSCustomObject]@{ pk = 'inv-existing'; name = 'zz-test-forgotten-offer' }) }

                $r = New-AuthentikInvitation -InvitationName forgotten-offer -PassThru -Confirm:$false

                $r.UpdatedInvitations | Should-Be 1
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Path -eq '/stages/invitation/invitations/inv-existing/' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikInvitation -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }

    Context 'Error Handling' {

        It 'reports a flow that does not exist and creates the invitation for any flow' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @() }

                $r = New-AuthentikInvitation -InvitationName contractor-batch -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedInvitations | Should-Be 1
                $r.Errors | Should-BeCollection -Count 1
                $expected = "*'Contractor-Enrolment'*does not exist. It can be redeemed through any flow."
                $r.Errors[0] | Should-BeLikeString $expected
                $script:TestCreated[0].ContainsKey('flow') | Should-BeFalse
            }
        }

        It 'says that an invitation that exists keeps <Kept>, and sends no flow' -ForEach @(
            @{ Flow = 'flow-of-before'; Kept = 'its flow'; Outcome = 'It keeps the flow it had.' }
            @{ Flow = $null; Kept = 'no flow'; Outcome = 'It can be redeemed through any flow.' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Flow = $Flow; Outcome = $Outcome } {
                param($Flow, $Outcome)
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Flows') { return @() }
                    [PSCustomObject]@{ pk = 'inv-existing'; name = 'zz-test-contractor-batch' }
                }
                $script:TestFlow = $Flow
                Mock Invoke-AuthentikRequest {
                    [PSCustomObject]@{ pk = 'inv-existing'; name = $Body.name; flow = $script:TestFlow }
                }

                $invitationArgs = @{
                    InvitationName = 'contractor-batch'
                    PassThru = $true
                    Confirm = $false
                    WarningVariable = 'warned'
                    WarningAction = 'SilentlyContinue'
                }
                $r = New-AuthentikInvitation @invitationArgs

                $r.UpdatedInvitations | Should-Be 1
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "*which does not exist. $Outcome"
                "$($r.Invitations[0].Flow)" | Should-Be "$Flow"
                @($warned | ForEach-Object { $_.Message }) | Should-BeCollection @($r.Errors[0])
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ExclusiveFilter {
                    $Method -eq 'PATCH' -and -not $Body.ContainsKey('flow')
                }
            }
        }

        It 'leaves an invitation whose row names no flow with the flow it has, and shows it' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    [PSCustomObject]@{ pk = 'inv-existing'; name = 'zz-test-forgotten-offer' }
                }
                Mock Invoke-AuthentikRequest {
                    [PSCustomObject]@{ pk = 'inv-existing'; name = $Body.name; flow = 'flow-of-a-person' }
                }

                $r = New-AuthentikInvitation -InvitationName forgotten-offer -PassThru -Confirm:$false

                $r.Errors | Should-BeCollection -Count 0
                $r.Invitations[0].Flow | Should-Be 'flow-of-a-person'
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ExclusiveFilter {
                    $Method -eq 'PATCH' -and -not $Body.ContainsKey('flow')
                }
            }
        }

        It 'reports a refused <Action> once, and says nothing of the missing flow' -ForEach @(
            @{ Action = 'create'; Existing = @() }
            @{ Action = 'update'; Existing = [PSCustomObject]@{ pk = 'i'; name = 'zz-test-contractor-batch' } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Action = $Action; Existing = $Existing } {
                param($Action, $Existing)
                $script:TestExisting = $Existing
                Mock Get-AuthentikSeededObject { if ($Type -eq 'Invitations') { $script:TestExisting } }
                Mock Invoke-AuthentikRequest { throw 'HTTP 403' }

                $invitationArgs = @{ InvitationName = 'contractor-batch'; PassThru = $true; Confirm = $false }
                $output = New-AuthentikInvitation @invitationArgs -ErrorAction Continue 3>&1 2>&1
                $written = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $warned = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $r = $output | Where-Object { $_.PSObject.TypeNames[0] -eq 'AuthentikInvitationResult' }

                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-Be "Failed to $Action invitation 'zz-test-contractor-batch': HTTP 403"
                $written | Should-BeCollection -Count 1
                $warned | Should-BeCollection -Count 0
                $r.Invitations | Should-BeCollection -Count 0
            }
        }
    }
}
