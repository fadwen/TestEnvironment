#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Teardown safety for the OneLogin provider.

    The two failures every provider's teardown is pinned against, because neither produces an
    error: -Force defeating -WhatIf, and a refused confirmation that does not stop anything. And the
    ones that are OneLogin's own: every proof taken before the first deletion, because a role is
    proved by the users and apps it holds, a policy by its groups, a mapping and a hook by the roles
    they name; the deletions in the only order that keeps the later proofs standing; and -Keep
    keeping everything the kept type is proved by, so nothing is left that no later teardown could
    claim.

    Every call is mocked. This suite must never reach an account.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ConfirmSeen', 'Events', 'RefusedDelete', 'RefusedType'
        )
    }
}

Describe 'Remove-OneLoginEnvironment' -Tag 'Unit', 'Public', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OneLoginConnection { @{ Subdomain = 'contoso'; ApiHost = 'contoso.onelogin.com'; Prefix = 'ZZ-TEST-'; EmailDomain = 'onelogin-lab.example.com' } }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            # Never the real credential folder; saved app secrets have a suite of their own.
            Mock Get-OneLoginAppSecretRecord { }

            $script:Events = [System.Collections.Generic.List[string]]::new()
            Mock Get-OneLoginSeededObject -ParameterFilter { $Unproven } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                if ($Type -eq 'Roles') { [PSCustomObject]@{ PSTypeName = 'OneLoginUnprovenObject'; Type = 'Roles'; Id = '99'; Name = 'ZZ-TEST-Someone else'; Reason = 'It holds 1 user(s) that are not seeded' } }
            }
            Mock Get-OneLoginSeededObject -ParameterFilter { -not $Unproven } {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                $script:Events.Add("prove $Type")
                switch ($Type) {
                    'Users' { [PSCustomObject]@{ id = 10; username = 'zz-test-jnino' } }
                    'Apps' { [PSCustomObject]@{ id = 50; name = 'ZZ-TEST-Expenses Web' } }
                    'Roles' { [PSCustomObject]@{ id = 1; name = 'ZZ-TEST-All Staff' } }
                    'Groups' { [PSCustomObject]@{ id = 2; name = 'ZZ-TEST-Seattle HQ' } }
                    'Policies' { [PSCustomObject]@{ id = 5; name = 'ZZ-TEST-Strict Office'; GroupIds = @('2') } }
                    'Mappings' { [PSCustomObject]@{ id = 3; name = 'ZZ-TEST-Finance' } }
                    'AppRules' { [PSCustomObject]@{ id = 6; name = 'ZZ-TEST-Directory groups'; AppId = '50' } }
                    'Hooks' { [PSCustomObject]@{ id = 'h1'; name = 'pre-authentication hook h1' } }
                    'ApiAuthorizations' { [PSCustomObject]@{ id = 7; name = 'ZZ-TEST-Orders API' } }
                    'SelfRegistration' { [PSCustomObject]@{ id = 8; name = 'ZZ-TEST-Partner Sign-up' } }
                    'Attributes' { [PSCustomObject]@{ id = 4; shortname = 'zztest_seed_tag' } }
                }
            }
            Mock Invoke-OneLoginRequest { throw "Escaped the mocks: $Method $Path" }
            Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' } { $script:Events.Add("delete $Path") }
        }
    }

    Context 'Core Functionality' {

        Context 'WhatIf wins over Force' {

            It 'deletes nothing with -Force -WhatIf, and reports nothing removed' {
                InModuleScope TestEnvironment {
                    $result = Remove-OneLoginEnvironment -Force -WhatIf -PassThru
                    Should-NotInvoke Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' }
                    $result.TotalRemoved | Should-Be 0
                }
            }

            It 'previews without -Force rather than treating the preview as a refusal' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { throw 'A preview must not ask.' }
                    $result = Remove-OneLoginEnvironment -WhatIf -PassThru
                    $result.Cancelled | Should-BeFalse
                    Should-NotInvoke Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' }
                }
            }
        }

        Context 'A refusal actually stops the run' {

            It 'deletes and proves nothing when the question is refused or cannot be asked' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }
                    $result = Remove-OneLoginEnvironment -PassThru
                    $result.Cancelled | Should-BeTrue
                    $result.TotalRemoved | Should-Be 0
                    Should-NotInvoke Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' }
                    Should-NotInvoke Get-OneLoginSeededObject
                }
            }
        }

        Context 'Force removes, proving first' {

            It 'proves every type before deleting anything, then deletes in the order the proofs need' {
                InModuleScope TestEnvironment {
                    $result = Remove-OneLoginEnvironment -Force -PassThru
                    $result | Should-HaveType 'OneLoginTeardownResult'
                    # Ten, not eleven: the app rule goes with its app rather than on its own.
                    $result.TotalRemoved | Should-Be 10

                    $firstDelete = [array]::FindIndex($script:Events.ToArray(), [Predicate[string]] { param($e) $e.StartsWith('delete') })
                    $lastProve = [array]::FindLastIndex($script:Events.ToArray(), [Predicate[string]] { param($e) $e.StartsWith('prove') })
                    $lastProve | Should-BeLessThan $firstDelete

                    @($script:Events | Where-Object { $_.StartsWith('delete') }) | Should-BeCollection @(
                        'delete self_registration_profiles/8', 'delete hooks/h1', 'delete mappings/3', 'delete api_authorizations/7',
                        'delete roles/1', 'delete policies/5', 'delete groups/2', 'delete apps/50', 'delete users/10', 'delete users/custom_attributes/4')
                }
            }

            It 'proves roles against the users and apps it found, and policies, mappings, rules and hooks against those' {
                InModuleScope TestEnvironment {
                    $null = Remove-OneLoginEnvironment -Force
                    Should-Invoke Get-OneLoginSeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Roles' -and -not $Unproven -and @($OwnedUserId) -contains '10' -and @($OwnedAppId) -contains '50' }
                    foreach ($kind in 'Mappings', 'Hooks', 'AppRules') {
                        Should-Invoke Get-OneLoginSeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq $kind -and -not $Unproven -and @($OwnedRoleId) -contains '1' }
                    }
                    Should-Invoke Get-OneLoginSeededObject -Times 1 -Exactly -ParameterFilter { $Type -eq 'Policies' -and -not $Unproven -and @($OwnedGroupId) -contains '2' }
                }
            }

            It 'names what it left alone, with the reason' {
                InModuleScope TestEnvironment {
                    $result = Remove-OneLoginEnvironment -Force -PassThru
                    @($result.LeftAlone).Count | Should-Be 1
                    $result.LeftAlone[0] | Should-HaveType 'OneLoginUnprovenObject'
                    $result.LeftAlone[0].Name | Should-Be 'ZZ-TEST-Someone else'
                    Should-NotInvoke Invoke-OneLoginRequest -ParameterFilter { $Path -eq 'roles/99' }
                }
            }
        }

        Context 'Keep keeps what the kept type is proved by' {

            It 'keeps the people, apps and fields with the roles, and the groups, people and fields with the policies' {
                InModuleScope TestEnvironment {
                    $null = Remove-OneLoginEnvironment -Force -Keep Roles -WarningAction SilentlyContinue
                    @($script:Events | Where-Object { $_ -like 'delete users*' -or $_ -eq 'delete apps/50' -or $_ -like 'delete roles/*' }) | Should-BeCollection -Count 0
                    @($script:Events | Where-Object { $_ -like 'delete groups/*' }) | Should-BeCollection -Count 1
                    # The app stays, so its rule, which is not kept, is deleted on its own.
                    @($script:Events | Where-Object { $_ -eq 'delete apps/50/rules/6' }) | Should-BeCollection -Count 1

                    $script:Events.Clear()
                    $null = Remove-OneLoginEnvironment -Force -Keep Policies -WarningAction SilentlyContinue
                    @($script:Events | Where-Object { $_ -like 'delete policies/*' -or $_ -like 'delete groups/*' -or $_ -like 'delete users*' }) | Should-BeCollection -Count 0
                    @($script:Events | Where-Object { $_ -like 'delete roles/*' }) | Should-BeCollection -Count 1
                }
            }

            It 'keeps the roles with the mappings and the hook, and deletes an app rule on its own when its app stays' {
                InModuleScope TestEnvironment {
                    $null = Remove-OneLoginEnvironment -Force -Keep Hooks -WarningAction SilentlyContinue
                    @($script:Events | Where-Object { $_ -like 'delete roles/*' -or $_ -like 'delete hooks/*' }) | Should-BeCollection -Count 0

                    $script:Events.Clear()
                    $null = Remove-OneLoginEnvironment -Force -Keep Apps
                    @($script:Events | Where-Object { $_ -eq 'delete apps/50/rules/6' }) | Should-BeCollection -Count 1
                    @($script:Events | Where-Object { $_ -eq 'delete apps/50' }) | Should-BeCollection -Count 0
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
                    Mock Get-OneLoginSeededObject -ParameterFilter { $true } {
                        if ($Unproven -or $Type -ne 'Users' -or $ConfirmPreference -ne 'None') { return }
                        [PSCustomObject]@{ id = 10; username = 'zz-test-jnino' }
                    }
                    $script:ConfirmSeen = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' } {
                        $script:Events.Add("delete $Path")
                        $script:ConfirmSeen.Add([string]$ConfirmPreference)
                    }
                    Mock Confirm-TestTeardown { $true }
                }
            }

            It 'deletes without asking again about each object once the question is answered yes' {
                InModuleScope TestEnvironment {
                    $result = Remove-OneLoginEnvironment -PassThru

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    $result.Cancelled | Should-BeFalse
                    @($script:Events | Where-Object { $_ -like 'delete *users/10' }) | Should-BeCollection -Count 1
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'A listing that OneLogin refused' {

            It 'leaves <Refused>, what they prove and what proves them, and removes the rest' -ForEach @(
                @{
                    Refused = 'Attributes'
                    Left = @()
                    Deleted = 'self', 'hook', 'mapping', 'api', 'role', 'group', 'policy', 'app', 'user'
                }
                @{
                    Refused = 'Users'
                    Left = 'Roles', 'Groups', 'Policies', 'Hooks', 'Mappings', 'AppRules'
                    Deleted = 'api', 'self'
                }
                @{
                    Refused = 'Apps'
                    Left = 'Roles', 'Hooks', 'Mappings', 'AppRules'
                    Deleted = 'api', 'self', 'group', 'policy'
                }
                @{
                    Refused = 'Roles'
                    Left = 'Hooks', 'Mappings', 'AppRules'
                    Deleted = 'api', 'self', 'group', 'policy'
                }
                @{
                    Refused = 'Groups'
                    Left = @('Policies')
                    Deleted = 'api', 'self', 'hook', 'mapping', 'role', 'app'
                }
                @{
                    Refused = 'Policies'
                    Left = @()
                    Deleted = 'api', 'self', 'hook', 'mapping', 'role', 'app'
                }
                @{
                    Refused = 'Hooks'
                    Left = @()
                    Deleted = 'api', 'self', 'mapping', 'rule', 'group', 'policy'
                }
                @{
                    Refused = 'Mappings'
                    Left = @()
                    Deleted = 'api', 'self', 'hook', 'rule', 'group', 'policy'
                }
                @{
                    Refused = 'AppRules'
                    Left = @()
                    Deleted = 'api', 'self', 'hook', 'mapping', 'group', 'policy'
                }
                @{
                    Refused = 'ApiAuthorizations'
                    Left = @()
                    Deleted = 'self', 'hook', 'mapping', 'role', 'group', 'policy', 'app', 'user', 'field'
                }
                @{
                    Refused = 'SelfRegistration'
                    Left = @()
                    Deleted = 'api', 'hook', 'mapping', 'role', 'group', 'policy', 'app', 'user', 'field'
                }
            ) {
                $case = @{ Refused = $Refused; Left = $Left; Deleted = $Deleted }
                InModuleScope TestEnvironment -Parameters $case {
                    param($Refused, $Left, $Deleted)
                    $script:RefusedType = $Refused
                    Mock Get-OneLoginSeededObject -ParameterFilter { $Type -eq $script:RefusedType } {
                        throw 'OneLogin refused the listing: HTTP 503'
                    }
                    $pathOf = @{
                        self = 'self_registration_profiles/8'
                        hook = 'hooks/h1'
                        mapping = 'mappings/3'
                        rule = 'apps/50/rules/6'
                        api = 'api_authorizations/7'
                        role = 'roles/1'
                        group = 'groups/2'
                        policy = 'policies/5'
                        app = 'apps/50'
                        user = 'users/10'
                        field = 'users/custom_attributes/4'
                    }

                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                    $result = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue @quiet

                    $gone = @($script:Events | Where-Object { $_.StartsWith('delete ') } |
                            ForEach-Object { $_.Substring(7) })
                    $gone | Should-BeCollection @($Deleted | ForEach-Object { $pathOf[$_] }) -IgnoreOrder
                    $result.TotalRemoved | Should-Be $Deleted.Count
                    @($result.Errors | Where-Object { $_ -like 'Could not list the seeded*HTTP 503' }) |
                        Should-BeCollection -Count 1
                    @($result.Errors | Where-Object { $_ -like 'Could not tell which*' }) |
                        Should-BeCollection -Count @($Left).Count
                    @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                    # Nothing is judged against a list that was refused, not even to name it as left alone.
                    foreach ($leftType in $Left) {
                        Should-NotInvoke Get-OneLoginSeededObject -ParameterFilter { $Type -eq $leftType }
                    }
                }
            }

            It 'says so when it cannot tell what else carries the prefix, and removes everything all the same' {
                InModuleScope TestEnvironment {
                    Mock Get-OneLoginSeededObject -ParameterFilter { $Unproven -and $Type -eq 'Roles' } {
                        throw 'OneLogin refused the listing: HTTP 503'
                    }

                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                    $result = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue @quiet

                    $result.TotalRemoved | Should-Be 10
                    $result.Errors | Should-BeCollection -Count 1
                    $result.Errors[0] | Should-BeLikeString 'Could not list the role objects*not seeded*HTTP 503'
                    @($warned) | Should-BeCollection -Count 1
                }
            }

            It 'reads and removes no saved app secret when the apps could not be listed' {
                InModuleScope TestEnvironment {
                    Mock Get-OneLoginSeededObject -ParameterFilter { $Type -eq 'Apps' } { throw 'HTTP 503' }
                    Mock Remove-OneLoginAppSecret { $true }

                    $null = Remove-OneLoginEnvironment -Force -PassThru -WarningAction SilentlyContinue

                    Should-NotInvoke Get-OneLoginAppSecretRecord
                    Should-NotInvoke Remove-OneLoginAppSecret
                }
            }
        }

        Context 'An object that OneLogin refused to delete' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # By path, the status of each answer in turn; the last one stays.
                    $script:RefusedDelete = @{}
                    Mock Invoke-OneLoginRequest -ParameterFilter { $Method -eq 'DELETE' } {
                        $script:Events.Add("delete $Path")
                        $answers = $script:RefusedDelete[$Path]
                        if (-not $answers) { return }
                        $status = $answers[0]
                        if (@($answers).Count -gt 1) {
                            $script:RefusedDelete[$Path] = @($answers | Select-Object -Skip 1)
                        }
                        if ($status -eq 204) { return }
                        $exception = [System.Exception]::new("refused with HTTP $status")
                        $exception.Data['OneLoginStatusCode'] = $status
                        throw $exception
                    }
                }
            }

            It 'keeps what proves <Path>, says so, and removes the rest' -ForEach @(
                @{ Path = 'users/10'; Kept = @('users/custom_attributes/4'); Also = 'Attributes' }
                @{
                    Path = 'roles/1'
                    Kept = 'apps/50', 'users/10', 'users/custom_attributes/4'
                    Also = 'Apps, Attributes, Users'
                }
                @{ Path = 'groups/2'; Kept = 'users/10', 'users/custom_attributes/4'; Also = 'Attributes, Users' }
                @{
                    Path = 'policies/5'
                    Kept = 'groups/2', 'users/10', 'users/custom_attributes/4'
                    Also = 'Attributes, Groups, Users'
                }
                @{
                    Path = 'mappings/3'
                    Kept = 'roles/1', 'apps/50', 'users/10', 'users/custom_attributes/4'
                    # The app stays, so its rule is deleted on its own.
                    Alone = 'apps/50/rules/6'
                    Also = 'Apps, Attributes, Roles, Users'
                }
                @{ Path = 'apps/50'; Kept = @(); Also = $null }
            ) {
                $case = @{ RefusedPath = $Path; Kept = $Kept; Also = $Also; Alone = $Alone }
                InModuleScope TestEnvironment -Parameters $case {
                    param($RefusedPath, $Kept, $Also, $Alone)
                    $script:RefusedDelete[$RefusedPath] = @(503)

                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                    $result = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue @quiet

                    $all = 'self_registration_profiles/8', 'hooks/h1', 'mappings/3', 'api_authorizations/7',
                    'roles/1', 'policies/5', 'groups/2', 'apps/50', 'users/10', 'users/custom_attributes/4'
                    $tried = @($script:Events | Where-Object { $_.StartsWith('delete ') } |
                            ForEach-Object { $_.Substring(7) })
                    if ($Alone) { $all += $Alone }
                    $tried | Should-BeCollection @($all | Where-Object { $Kept -notcontains $_ }) -IgnoreOrder
                    $result.TotalRemoved | Should-Be ($tried.Count - 1)
                    $result.Errors[0] | Should-BeLikeString "Could not delete *: refused with HTTP 503"
                    $result.Errors | Should-BeCollection -Count $(if ($Also) { 2 } else { 1 })
                    if ($Also) {
                        $result.Errors[1] |
                            Should-BeLikeString "Also left, because the * could not be deleted*: $Also."
                    }
                    @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                }
            }

            It 'tries a policy again after its groups when it is refused with HTTP <Status>' -ForEach @(
                @{ Status = 400 }
                @{ Status = 409 }
                @{ Status = 422 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Status = $Status } {
                    param($Status)
                    $script:RefusedDelete['policies/5'] = @($Status, 204)

                    $result = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue

                    $result.Errors | Should-BeCollection -Count 0
                    $result.TotalRemoved | Should-Be 10
                    $order = @($script:Events | Where-Object { $_ -in 'delete policies/5', 'delete groups/2' })
                    $order | Should-BeCollection @('delete policies/5', 'delete groups/2', 'delete policies/5')
                }
            }

            It 'says to delete a policy by hand only when its groups are gone' {
                InModuleScope TestEnvironment {
                    $script:RefusedDelete['policies/5'] = @(422)
                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }

                    $gone = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue @quiet

                    $gone.Errors | Should-BeCollection -Count 1
                    $gone.Errors[0] |
                        Should-BeLikeString '*Strict Office*HTTP 422 The groups that proved it are gone*by hand.'
                    @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($gone.Errors)

                    # A group that stays still proves it.
                    $script:RefusedDelete['groups/2'] = @(503)
                    $kept = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue @quiet

                    @($kept.Errors | Where-Object { $_ -like 'Could not delete user policy*HTTP 422' }) |
                        Should-BeCollection -Count 1
                    @($kept.Errors | Where-Object { $_ -like '*by hand*' }) | Should-BeCollection -Count 0
                }
            }

            It 'gives the advice for a policy whose own groups are gone while another group stays' {
                InModuleScope TestEnvironment {
                    Mock Get-OneLoginSeededObject -ParameterFilter { $Type -eq 'Groups' -and -not $Unproven } {
                        [PSCustomObject]@{ id = 2; name = 'ZZ-TEST-Seattle HQ' }
                        [PSCustomObject]@{ id = 9; name = 'ZZ-TEST-London' }
                    }
                    $script:RefusedDelete['policies/5'] = @(422)
                    $script:RefusedDelete['groups/9'] = @(503)

                    $quiet = @{ WarningAction = 'SilentlyContinue' }
                    $result = Remove-OneLoginEnvironment -Force -PassThru -ErrorAction Continue @quiet

                    $policy = @($result.Errors | Where-Object { $_ -like '*Strict Office*' })
                    $policy | Should-BeCollection -Count 1
                    $policy[0] | Should-BeLikeString '*by hand.'
                }
            }
        }

        Context 'Keep keeps what the kept type is proved by' {

            It 'keeps the fields with the users, because the tag in one is their only proof' {
                InModuleScope TestEnvironment {
                    $quiet = @{ WarningVariable = 'warned'; WarningAction = 'SilentlyContinue' }
                    $result = Remove-OneLoginEnvironment -Force -Keep Users -PassThru @quiet
                    @($warned | ForEach-Object { "$_" }) | Should-BeCollection @($result.Errors)
                    @($script:Events | Where-Object { $_ -like 'delete users*' }) | Should-BeCollection -Count 0
                    @($result.Errors | Where-Object { $_ -like 'Also kept*Attributes*' }) | Should-BeCollection -Count 1
                    @($script:Events | Where-Object { $_ -like 'delete roles/*' }) | Should-BeCollection -Count 1
                }
            }
        }
    }
}
