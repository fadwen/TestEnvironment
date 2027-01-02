#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Teardown regression tests for the classic -Force-defeats--WhatIf bug. It happens when the
    guards are written as "if ($Force -or $PSCmdlet.ShouldProcess(...))": -or short-circuits, so
    "Remove-... -Force -WhatIf" really deletes everything. Nothing warns you about that; the
    only way to catch it is a test asserting that nothing was deleted.

    The stakes are as high as they get here, because a deleted Okta user cannot be restored at
    all - there is no recycle bin.

    Every call is mocked. This suite must never reach a tenant.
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
            'Asked', 'ConfirmSeen', 'CredentialFile', 'Deletes', 'ForeignTarget', 'ListedStatus', 'OwnPassword',
            'RecordFile', 'RefusedPath', 'Reply', 'Sent', 'TestOrder'
        )
    }
}


Describe 'Remove-OktaEnvironment' -Tag 'Unit', 'Public', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-123456.okta.com'
                    AuthorizationHeader = 'SSWS test'
                    AuthType = 'ApiToken'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    ActiveUserLimit = 10
                    SeedMarker = '[OKTALAB-seed]'
                    SeedTag = 'OKTALAB-seed'
                }
            }
            Mock Write-TestMessage { }
            # The console lines are not what these tests read, and they bury a failure in the log.
            Mock Write-TestInformation { }
            Mock New-OktaProfileAttribute { [PSCustomObject]@{ Removed = @('labSeedTag'); Errors = @() } }

            Mock Get-OktaSeededUser {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{
                        id = 'u1'
                        status = 'ACTIVE'
                        profile = [PSCustomObject]@{ login = 'awhitfield@oktalab.example.com' }
                    })
            }
            Mock Get-OktaSeededGroup {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                @([PSCustomObject]@{
                        id = 'g1'
                        type = 'OKTA_GROUP'
                        profile = [PSCustomObject]@{
                            name = 'OKTALAB-All Employees'
                            description = 'Everyone [seed:OKTALAB]'
                        }
                    })
            }

            # Must honour -IncludeServiceApp. Returning the service app to the lab-app sweep as
            # well is what -Keep ServiceApp exists to prevent, so a mock that ignores the switch
            # tests the opposite of the intended behaviour.
            Mock Get-OktaSeededApp {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                if ($IncludeServiceApp) {
                    return @([PSCustomObject]@{
                            id = 'a1'; label = 'OKTALAB Test Environment Automation'; status = 'ACTIVE'
                        })
                }
                return @()
            }

            Mock Invoke-OktaRequest {
                # Nothing is listed until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($Method -eq 'GET' -and $ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                    return @()
                }
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/groups/rules') {
                    return @(
                        [PSCustomObject]@{ id = 'r1'; name = 'OKTALAB-Rule-Contractors'; status = 'ACTIVE'
                            actions = @{ assignUserToGroups = @{ groupIds = @('g1') } }
                        }
                        [PSCustomObject]@{ id = 'r3'; name = 'OKTALAB-Rule-High-Clearance'; status = 'ACTIVE'
                            conditions = @{ expression = @{ value = 'user.labClearanceLevel == "High"' } }
                            actions = @{ assignUserToGroups = @{ groupIds = @('gReal') } }
                        }
                    )
                }
                # Each of these returns one object of ours, one with a name of its own and one
                # named like a seeded one that holds something real, so every sweep is asserted on
                # what it leaves behind as well as what it takes.
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/eventHooks') {
                    return @(
                        [PSCustomObject]@{ id = 'h1'; name = 'OKTALAB-Lifecycle-Watcher'
                            channel = @{ config = @{ uri = 'https://example.com/oktalab/lifecycle' } }
                        }
                        [PSCustomObject]@{ id = 'h3'; name = 'OKTALAB-Group-Watcher'
                            channel = @{ config = @{ uri = 'https://siem.contoso.com/okta' } }
                        }
                        [PSCustomObject]@{ id = 'h2'; name = 'Production SIEM Feed' }
                    )
                }
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/trustedOrigins') {
                    return @(
                        [PSCustomObject]@{ id = 'o1'; name = 'OKTALAB-Lab-Portal'
                            origin = 'https://portal.example.com'
                        }
                        [PSCustomObject]@{ id = 'o3'; name = 'OKTALAB-Lab-Widget-Host'
                            origin = 'https://widget.contoso.com'
                        }
                        [PSCustomObject]@{ id = 'o2'; name = 'Corporate SPA' }
                    )
                }
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/policies') {
                    if ($Query.type -eq 'OKTA_SIGN_ON') {
                        return @(
                            [PSCustomObject]@{ id = 'p1'; name = 'OKTALAB-Admin-Session'
                                description = 'Administrators [OKTALAB-seed]'
                            }
                            [PSCustomObject]@{ id = 'p2'; name = 'Default Policy' }
                            [PSCustomObject]@{ id = 'p4'; name = 'OKTALAB-Standard-Session'
                                description = 'Everybody at Contoso'
                            }
                        )
                    }
                    return @([PSCustomObject]@{ id = 'p3'; name = 'OKTALAB-Contractor-Password'
                            description = 'Contractors [OKTALAB-seed]'
                        })
                }
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/zones') {
                    return @(
                        [PSCustomObject]@{ id = 'z1'; name = 'OKTALAB-Corporate-Egress'; usage = 'POLICY'
                            gateways = @(@{ value = '198.51.100.0/24' }, @{ value = '203.0.113.0/24' })
                        }
                        [PSCustomObject]@{ id = 'z2'; name = 'LegacyVPN' }
                        [PSCustomObject]@{ id = 'z3'; name = 'OKTALAB-Suspect-Range'; usage = 'BLOCKLIST'
                            gateways = @(@{ value = '192.0.2.0/24' }, @{ value = '20.1.2.0/24' })
                        }
                    )
                }
                # Ours, carrying the prefix and the marker on both halves, and one with the seed
                # data's bare name and no marker: the org's own, or one an older version seeded.
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/schemas/user/linkedObjects') {
                    return @(
                        [PSCustomObject]@{
                            primary = @{ name = 'oktalabLabMentor'; description = 'Mentor [OKTALAB-seed]' }
                            associated = @{ name = 'oktalabLabMentee'; description = 'Mentee [OKTALAB-seed]' }
                        }
                        [PSCustomObject]@{
                            primary = @{ name = 'labMentor'; description = 'Mentor' }
                            associated = @{ name = 'labMentee'; description = 'Mentee' }
                        }
                    )
                }
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/types/user') {
                    return @(
                        [PSCustomObject]@{ id = 't0'; name = 'user'; default = $true }
                        [PSCustomObject]@{ id = 't1'; name = 'oktalabContractor'; default = $false
                            description = 'A second user type. [OKTALAB-seed]'
                        }
                    )
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        Context 'WhatIf must win over Force' {

            It 'deletes no users' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -match '^/api/v1/users/'
                    }
                }
            }

            It 'does not even deactivate a user' {
                # The quieter half of the same bug. A deactivation that -WhatIf was meant to skip
                # locks eight people out and reports that it did nothing.
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'POST' -and $Path -match '/lifecycle/deactivate$'
                    }
                }
            }

            It 'deletes no groups' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -match '^/api/v1/groups/'
                    }
                }
            }

            It 'deletes no group rules' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -match '^/api/v1/groups/rules/'
                    }
                }
            }

            It 'deletes no apps' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -match '^/api/v1/apps/'
                    }
                }
            }

            It 'reports nothing removed' {
                InModuleScope TestEnvironment {
                    $result = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf -PassThru
                    @($result.Users.Removed).Count | Should-Be 0
                    @($result.Groups.Removed).Count | Should-Be 0
                }
            }

            It 'does not delete the credential file' {
                InModuleScope TestEnvironment {
                    Mock Remove-Item { }
                    Mock Test-Path { $true }
                    Mock Get-TestCredentialRoot { 'TestDrive:/.testenvironment' }

                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf -RemoveCredentialFile

                    Should-NotInvoke Remove-Item
                }
            }
        }

        Context 'Force actually removes' {
            # The counterpart to the tests above: proving -WhatIf is honoured is worthless if the
            # real path stopped working too.

            It 'deactivates and then deletes each user' {
                # Okta needs both. A single DELETE against an active user only deactivates it, so
                # a teardown that skips the deactivate leaves the user behind still holding a
                # licence slot, and reports success.
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'POST' -and $Path -eq '/api/v1/users/u1/lifecycle/deactivate'
                    }
                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/users/u1'
                    }
                }
            }

            It 'deletes the groups' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/groups/g1'
                    }
                }
            }

            It 'reads a user whose deactivation was refused again: <Case>' -ForEach @(
                @{ Case = 'deactivated after all'; Reply = 'DEPROVISIONED'; Deleted = 1 }
                @{ Case = 'gone'; Reply = ''; Deleted = 1 }
                @{ Case = 'still active'; Reply = 'ACTIVE'; Deleted = 0 }
                @{ Case = 'not readable'; Reply = 'refused'; Deleted = 0 }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Reply = $Reply; Deleted = $Deleted } {
                    param($Reply, $Deleted)
                    $script:Reply = $Reply
                    Mock Invoke-OktaRequest { throw 'Okta POST failed with HTTP 403: E0000001' } -ParameterFilter {
                        $Method -eq 'POST' -and $Path -eq '/api/v1/users/u1/lifecycle/deactivate'
                    }
                    Mock Invoke-OktaRequest {
                        if ($script:Reply -eq 'refused') { throw 'Okta GET failed with HTTP 502' }
                        if ($script:Reply) { [PSCustomObject]@{ id = 'u1'; status = $script:Reply } }
                    } -ParameterFilter {
                        $Method -eq 'GET' -and $Path -eq '/api/v1/users/u1' -and $IgnoreStatus -contains 404
                    }

                    $result = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -PassThru -ErrorAction SilentlyContinue

                    Should-Invoke Invoke-OktaRequest -Times $Deleted -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/users/u1'
                    }
                    @($result.Users.Removed) | Should-BeCollection -Count $Deleted
                    @($result.Users.Errors) | Should-BeCollection -Count (1 - $Deleted)
                    if (-not $Deleted) { $result.Users.Errors[0] | Should-BeLikeString '*POST failed with HTTP 403*' }
                }
            }

            Context 'An object that Okta deletes only when it is inactive' {

                BeforeDiscovery {
                    $script:InactiveFirst = @(
                        @{ Kind = 'event hook'; Key = 'EventHooks'; ObjectPath = '/api/v1/eventHooks/h1' }
                        @{ Kind = 'trusted origin'; Key = 'TrustedOrigins'
                            ObjectPath = '/api/v1/trustedOrigins/o1'
                        }
                        @{ Kind = 'network zone'; Key = 'NetworkZones'; ObjectPath = '/api/v1/zones/z1' }
                        @{ Kind = 'group rule'; Key = 'GroupRules'; ObjectPath = '/api/v1/groups/rules/r1' }
                        @{ Kind = 'lab app'; Key = 'Apps'; ObjectPath = '/api/v1/apps/lab1' }
                        @{ Kind = 'service app'; Key = 'ServiceApp'; ObjectPath = '/api/v1/apps/a1' }
                    )
                }

                BeforeEach {
                    InModuleScope TestEnvironment {
                        # One of each kind, every one in the state that the test asks for.
                        $script:ListedStatus = 'ACTIVE'
                        $script:Sent = [System.Collections.Generic.List[string]]::new()
                        Mock Get-OktaSeededObject {
                            $id, $name = switch ($Type) {
                                'EventHooks' { 'h1', 'OKTALAB-Hook' }
                                'TrustedOrigins' { 'o1', 'OKTALAB-Origin' }
                                'NetworkZones' { 'z1', 'OKTALAB-Zone' }
                                'GroupRules' { 'r1', 'OKTALAB-Rule' }
                                default { return }
                            }
                            [PSCustomObject]@{ id = $id; name = $name; status = $script:ListedStatus }
                        }
                        Mock Get-OktaSeededApp {
                            [PSCustomObject]@{
                                id = 'lab1'; label = 'OKTALAB-Lab App'; status = $script:ListedStatus
                            }
                            if ($IncludeServiceApp) {
                                [PSCustomObject]@{
                                    id = 'a1'; label = 'OKTALAB Automation'; status = $script:ListedStatus
                                }
                            }
                        }
                        Mock Invoke-OktaRequest {
                            if ($Method -ne 'GET') { $script:Sent.Add("$Method $Path") }
                        }
                    }
                }

                It 'deactivates an active <Kind> and then deletes it' -ForEach $script:InactiveFirst {
                    InModuleScope TestEnvironment -Parameters @{ ObjectPath = $ObjectPath; Key = $Key } {
                        param($ObjectPath, $Key)
                        $result = Remove-OktaEnvironment -Force -PassThru

                        @($script:Sent | Where-Object { $_ -like "*$ObjectPath*" }) | Should-BeCollection @(
                            "POST $ObjectPath/lifecycle/deactivate", "DELETE $ObjectPath")
                        @($result.$Key.Removed) | Should-BeCollection -Count 1
                    }
                }

                It 'deletes an inactive <Kind> without a deactivation' -ForEach $script:InactiveFirst {
                    InModuleScope TestEnvironment -Parameters @{ ObjectPath = $ObjectPath } {
                        param($ObjectPath)
                        $script:ListedStatus = 'INACTIVE'
                        $null = Remove-OktaEnvironment -Force

                        @($script:Sent | Where-Object { $_ -like "*$ObjectPath*" }) |
                            Should-BeCollection @("DELETE $ObjectPath")
                    }
                }

                It 'names both refusals of a <Kind>, and does not call it removed' -ForEach $script:InactiveFirst {
                    InModuleScope TestEnvironment -Parameters @{ ObjectPath = $ObjectPath; Key = $Key } {
                        param($ObjectPath, $Key)
                        $script:RefusedPath = $ObjectPath
                        Mock Invoke-OktaRequest { throw "$Method refused." } -ParameterFilter {
                            $Method -ne 'GET' -and $Path -like "$($script:RefusedPath)*"
                        }

                        $runArgs = @{ Force = $true; PassThru = $true; WarningAction = 'SilentlyContinue' }
                        $output = Remove-OktaEnvironment @runArgs -ErrorAction Continue 2>&1
                        $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                        $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                        $failures | Should-BeCollection -Count 1
                        $result | Should-BeCollection -Count 1
                        @($result[0].$Key.Removed) | Should-BeCollection -Count 0
                        @($result[0].$Key.Errors) | Should-BeCollection -Count 1
                        $result[0].$Key.Errors[0] | Should-BeLikeString (
                            '*: DELETE refused. It could not be deactivated before that: POST refused.')
                    }
                }
            }

            It 'removes the custom schema attributes last' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force
                    Should-Invoke New-OktaProfileAttribute -Times 1 -Exactly
                }
            }

            It 'adds what the schema step removed to the tally and returns arrays' {
                InModuleScope TestEnvironment {
                    Mock New-OktaProfileAttribute {
                        [PSCustomObject]@{
                            Removed = @('labSeedTag', 'labBadgeId')
                            Errors = @('labRiskScore: refused')
                        }
                    }

                    $result = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -PassThru
                    $result | Should-HaveType 'OktaTeardownResult'

                    # The step's arrays are added to the tally's lists while the teardown runs, and
                    # the lists become arrays where the result is returned, as in every other result.
                    $schema = $result.Schema
                    Should-HaveType -Actual $schema.Removed -Expected ([string[]])
                    Should-HaveType -Actual $schema.Errors -Expected ([string[]])
                    ($schema.Removed -join ',') | Should-Be 'labSeedTag,labBadgeId'
                    ($schema.Errors -join ',') | Should-Be 'labRiskScore: refused'
                    foreach ($type in 'Users', 'Groups', 'Apps') {
                        Should-HaveType -Actual $result.$type.Removed -Expected ([string[]])
                        Should-HaveType -Actual $result.$type.Errors -Expected ([string[]])
                    }
                }
            }

            It 'keeps the credential file unless asked to delete it' {
                InModuleScope TestEnvironment {
                    Mock Remove-Item { }
                    Mock Test-Path { $true }

                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-NotInvoke Remove-Item
                }
            }

            It 'deletes the credential file when asked, from a folder whose name holds brackets too' {
                # -Path would read [1] as a wildcard that matches the folder creds1, so the file in
                # creds[1] would be reported missing and kept, with no error.
                InModuleScope TestEnvironment -Parameters @{ Folder = Join-Path -Path $TestDrive -ChildPath 'creds[1]' } {
                    param($Folder)
                    $null = [System.IO.Directory]::CreateDirectory($Folder)
                    $script:CredentialFile = [System.IO.Path]::Combine($Folder, 'okta.json')
                    [System.IO.File]::WriteAllText($script:CredentialFile, '{"appId":"a1"}')
                    Mock Get-OktaCredentialPath {
                        # No credential record until the reset has run, so a missing reset fails a check
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $script:CredentialFile
                    }

                    $result = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -RemoveCredentialFile -PassThru

                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeFalse
                    @($result.ServiceApp.Removed) | Should-ContainCollection $script:CredentialFile
                }
            }

            It 'keeps the record and the secret of an app that could not be deleted, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    # The record is the only copy of a credential that still works.
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath "account-left-$Preference.json"
                    $pointer = '{"appId":"a1",' +
                    '"protection":"SecretStore","vaultName":"Lab","secretName":"key"}'
                    [System.IO.File]::WriteAllText($script:CredentialFile, $pointer)
                    Mock Get-OktaCredentialPath {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $script:CredentialFile
                    }
                    Mock Remove-TestVaultSecret { $true }
                    Mock Invoke-OktaRequest { throw 'Okta DELETE failed with HTTP 403: no' } -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/apps/a1'
                    }
                    Mock Invoke-OktaRequest {
                        [PSCustomObject]@{ id = 'a1'; label = 'OKTALAB Test Environment Automation' }
                    } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/api/v1/apps/a1' }

                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    $teardownArgs = @{
                        Force = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'
                    }
                    try {
                        Remove-OktaEnvironment @teardownArgs 2>&1 | ForEach-Object { $received.Add($_) }
                    } catch {
                        $caught = $_
                    }

                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeTrue
                    Should-NotInvoke Remove-TestVaultSecret
                    if ($Preference -eq 'Stop') {
                        $caught | Should-NotBeNull
                    } else {
                        $caught | Should-BeNull
                        $errorType = [System.Management.Automation.ErrorRecord]
                        $result = @($received | Where-Object { $_ -isnot $errorType })
                        $result | Should-BeCollection -Count 1
                        @($result[0].ServiceApp.Removed) | Should-NotContainCollection @($script:CredentialFile)
                        $result[0].ServiceApp.Errors[-1] | Should-BeLikeString "*was kept*'OKTALAB Test Environment Automation', which still exists*"
                        $accountErrors = @($received | Where-Object {
                                $_ -is $errorType -and
                                $_.FullyQualifiedErrorId -like 'TestCredentialAccountNotDeleted*'
                            })
                        $accountErrors | Should-BeCollection -Count 1
                    }
                }
            }

            It 'removes the record of an app that is already gone' {
                InModuleScope TestEnvironment {
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath 'account-gone.json'
                    [System.IO.File]::WriteAllText($script:CredentialFile, '{"appId":"a1"}')
                    Mock Invoke-OktaRequest { } -ParameterFilter {
                        $Method -eq 'GET' -and $Path -eq '/api/v1/apps/a1' -and $IgnoreStatus -contains 404
                    }
                    Mock Get-OktaCredentialPath { $script:CredentialFile }
                    Mock Get-OktaSeededApp { @() }

                    $teardownArgs = @{
                        Force = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-OktaEnvironment @teardownArgs

                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeFalse
                    @($result.ServiceApp.Errors) | Should-BeCollection -Count 0
                    @($result.ServiceApp.Removed) | Should-BeCollection -Count 1
                    $result.ServiceApp.Removed[0] | Should-Be $script:CredentialFile
                }
            }

            # The session may have been signed in as the app it deleted, so a lookup of that app
            # could only fail, and the record would be kept for an app that is gone.
            It 'does not ask for the app of the record when this run deleted it' {
                InModuleScope TestEnvironment {
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath 'account-deleted.json'
                    [System.IO.File]::WriteAllText($script:CredentialFile, '{"appId":"a1"}')
                    Mock Invoke-OktaRequest { } -ParameterFilter { $Method -ne 'GET' }
                    Mock Invoke-OktaRequest { throw 'Okta GET failed with HTTP 401' } -ParameterFilter {
                        $Method -eq 'GET' -and $Path -eq '/api/v1/apps/a1'
                    }
                    Mock Get-OktaCredentialPath { $script:CredentialFile }
                    Mock Get-OktaSeededApp {
                        if ($IncludeServiceApp) {
                            return [PSCustomObject]@{ id = 'a1'; label = 'OKTALAB Test Environment Automation'; status = 'ACTIVE' }
                        }
                    }

                    $teardownArgs = @{
                        Force = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-OktaEnvironment @teardownArgs

                    Should-Invoke Invoke-OktaRequest -Times 0 -Exactly -ParameterFilter {
                        $Method -eq 'GET' -and $Path -eq '/api/v1/apps/a1'
                    }
                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeFalse
                    @($result.ServiceApp.Errors) | Should-BeCollection -Count 0
                }
            }

            It 'counts an object that a repeated DELETE no longer finds as removed, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $script:Deletes = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-OktaRequest {
                        $script:Deletes.Add($Path)
                        if ($IgnoreStatus -notcontains 404) { throw "Okta DELETE $Path failed with HTTP 404" }
                    } -ParameterFilter { $Method -eq 'DELETE' }
                    # A user who went between the listing and here cannot be deactivated either.
                    Mock Invoke-OktaRequest {
                        if ($IgnoreStatus -notcontains 404) { throw "Okta POST $Path failed with HTTP 404" }
                    } -ParameterFilter { $Path -eq '/api/v1/users/u1/lifecycle/deactivate' }
                    Mock Get-OktaSeededApp {
                        if ($ConfirmPreference -ne 'None') { return @() }
                        if ($IncludeServiceApp) {
                            return [PSCustomObject]@{ id = 'a1'; label = 'OKTALAB Automation'; status = 'ACTIVE' }
                        }
                        [PSCustomObject]@{ id = 'a2'; label = 'OKTALAB-Payroll'; status = 'ACTIVE' }
                    }

                    $result = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -PassThru -ErrorAction $Preference

                    # One of each type the teardown deletes: the test would pass on a type it never reached.
                    foreach ($type in 'EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones', 'GroupRules',
                        'Users', 'Groups', 'Apps', 'ServiceApp', 'LinkedObjects', 'UserTypes') {
                        @($result.$type.Errors) | Should-BeCollection -Count 0 -Because $type
                        @($result.$type.Removed).Count | Should-BeGreaterThan 0 -Because $type
                    }
                    $script:Deletes.Count | Should-BeGreaterThan 10
                }
            }

            It 'judges the record by the account in it: <Case>' -ForEach @(
                @{
                    Case = 'an app with a label of its own'
                    Record = '{"clientId":"c7","appId":"a7"}'
                    Reply = 'found'
                    Expected = "*was kept*'Nightly seeding', which still exists*"
                }
                @{
                    Case = 'an app that is gone'
                    Record = '{"clientId":"c7","appId":"a7"}'
                    Reply = 'gone'
                    Expected = ''
                }
                @{
                    Case = 'an app that cannot be looked up'
                    Record = '{"clientId":"c7","appId":"a7"}'
                    Reply = 'refused'
                    Expected = '*was kept*not known*HTTP 502*'
                }
                @{
                    Case = 'no app'
                    Record = '{"protection":"DPAPI"}'
                    Reply = 'gone'
                    Expected = '*was kept*does not name its app*'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Record = $Record; Reply = $Reply; Expected = $Expected } {
                    param($Record, $Reply, $Expected)
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                    [System.IO.File]::WriteAllText($script:CredentialFile, $Record)
                    $script:Reply = $Reply
                    Mock Get-OktaCredentialPath { $script:CredentialFile }
                    Mock Invoke-OktaRequest {
                        if ($script:Reply -eq 'refused') { throw 'Okta GET failed with HTTP 502' }
                        if ($script:Reply -eq 'gone') {
                            if ($IgnoreStatus -contains 404) { return }
                            throw 'Okta GET failed with HTTP 404: Not found'
                        }
                        [PSCustomObject]@{ id = 'a7'; label = 'Nightly seeding' }
                    } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/api/v1/apps/a7' }

                    $teardownArgs = @{
                        Force = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = 'SilentlyContinue'
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-OktaEnvironment @teardownArgs

                    [System.IO.File]::Exists($script:CredentialFile) | Should-Be ([bool]$Expected)
                    if ($Expected) {
                        $result.ServiceApp.Errors[-1] | Should-BeLikeString $Expected
                    } else {
                        @($result.ServiceApp.Errors) | Should-BeCollection -Count 0
                    }
                }
            }

            It 'hands -VaultPassword to the removal of the record' {
                InModuleScope TestEnvironment {
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    $script:RecordFile = Join-Path -Path $TestDrive -ChildPath 'own-password.json'
                    [System.IO.File]::WriteAllText($script:RecordFile, '{}')
                    Mock Get-OktaCredentialPath { $script:RecordFile }
                    Mock Remove-TestCredentialRecord { [PSCustomObject]@{ Removed = @($Path) } }

                    $removeArgs = @{
                        Force = $true
                        RemoveCredentialFile = $true
                        VaultPassword = $script:OwnPassword
                        WarningAction = 'SilentlyContinue'
                    }
                    $null = Remove-OktaEnvironment @removeArgs

                    Should-Invoke Remove-TestCredentialRecord -Times 1 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }

            It 'keeps the credential file, and reports the error once, when its vault secret could not be removed' {
                InModuleScope TestEnvironment {
                    # The file is the only pointer to the secret: deleted, it would leave the
                    # secret in the shared store with nothing to find it by.
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath 'kept.okta.json'
                    # A real record, read by the real code: a store that cannot be read refuses the
                    # secret too, so a pointer taken from an import of the whole credential is lost.
                    $pointer = '{"orgUrl":"https://example.okta.com","clientId":"a1","appId":"a1",' +
                        '"protection":"SecretStore","vaultName":"OktaTestEnvironment",' +
                        '"secretName":"OktaTestEnvironment-key"}'
                    [System.IO.File]::WriteAllText($script:CredentialFile, $pointer)
                    Mock Get-OktaCredentialPath {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $script:CredentialFile
                    }
                    Mock Get-TestVaultSecret { throw 'The SecretStore vault could not be read.' }
                    Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                    $teardownArgs = @{
                        Force = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = 'Continue'
                        WarningAction = 'SilentlyContinue'
                    }
                    $output = @(Remove-OktaEnvironment @teardownArgs 2>&1)
                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeTrue
                    $result | Should-BeCollection -Count 1
                    @($result[0].ServiceApp.Errors) | Should-BeCollection -Count 1
                    $result[0].ServiceApp.Errors[0] | Should-BeLikeString '*was kept*could not be read*'
                    @($result[0].ServiceApp.Removed) | Should-NotContainCollection @($script:CredentialFile)
                    @($errors | Where-Object { $_.FullyQualifiedErrorId -like 'TestCredentialSecretNotRemoved*' }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'finishes and returns its result before the error about the vault secret, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    # The file is the only pointer to the secret: deleted, it would leave the
                    # secret in the shared store with nothing to find it by.
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath 'kept-after.okta.json'
                    # A real record, read by the real code: a store that cannot be read refuses the
                    # secret too, so a pointer taken from an import of the whole credential is lost.
                    $pointer = '{"orgUrl":"https://example.okta.com","clientId":"a1","appId":"a1",' +
                        '"protection":"SecretStore","vaultName":"OktaTestEnvironment",' +
                        '"secretName":"OktaTestEnvironment-key"}'
                    [System.IO.File]::WriteAllText($script:CredentialFile, $pointer)
                    Mock Get-OktaCredentialPath {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $script:CredentialFile
                    }
                    Mock Get-TestVaultSecret { throw 'The SecretStore vault could not be read.' }
                    Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    try {
                        $teardownArgs = @{
                            Force = $true
                            RemoveCredentialFile = $true
                            PassThru = $true
                            ErrorAction = $Preference
                            WarningAction = 'SilentlyContinue'
                        }
                        Remove-OktaEnvironment @teardownArgs 2>$null | ForEach-Object { $received.Add($_) }
                    } catch {
                        $caught = $_
                    }

                    ($null -ne $caught) | Should-Be ($Preference -eq 'Stop')
                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeTrue
                    $received | Should-BeCollection -Count 1
                    @($received[0].ServiceApp.Errors) | Should-BeCollection -Count 1
                    $received[0].ServiceApp.Errors[0] | Should-BeLikeString '*was kept*could not be read*'
                    # The three steps that come after the service app.
                    @($received[0].LinkedObjects.Removed).Count | Should-BeGreaterThan 0
                    @($received[0].UserTypes.Removed).Count | Should-BeGreaterThan 0
                    Should-Invoke New-OktaProfileAttribute -Times 1 -Exactly -ParameterFilter { $Remove }
                }
            }
        }

        Context 'The sweeps added for policies, zones, hooks, origins, types and links' {
            # These went in without tests, in the one function where deleting the wrong thing is
            # unrecoverable. Each case asserts both halves: ours goes, theirs stays.

            It 'deletes our event hook and leaves the production one' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/eventHooks/h1'
                    }
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/eventHooks/h2'
                    }
                }
            }

            It 'deletes our trusted origin and leaves the corporate one' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/trustedOrigins/o1'
                    }
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/trustedOrigins/o2'
                    }
                }
            }

            It 'deletes both our policies and leaves the org default' {
                # The policy sweep queries per type, because there is no "all policies" listing.
                # A sweep that forgot PASSWORD would leave that one behind and still report success.
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/policies/p1'
                    }
                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/policies/p3'
                    }
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/policies/p2'
                    }
                }
            }

            It 'deletes our network zone and leaves the unrelated one' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/zones/z1'
                    }
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/zones/z2'
                    }
                }
            }

            It 'leaves the <Kind> named like a seeded one that holds something real, under -Force' -ForEach @(
                @{ Kind = 'event hook'; Target = '/api/v1/eventHooks/h3'; Name = 'OKTALAB-Group-Watcher' }
                @{ Kind = 'trusted origin'; Target = '/api/v1/trustedOrigins/o3'; Name = 'OKTALAB-Lab-Widget-Host' }
                @{ Kind = 'policy'; Target = '/api/v1/policies/p4'; Name = 'OKTALAB-Standard-Session' }
                @{ Kind = 'network zone'; Target = '/api/v1/zones/z3'; Name = 'OKTALAB-Suspect-Range' }
                @{ Kind = 'group rule'; Target = '/api/v1/groups/rules/r3'; Name = 'OKTALAB-Rule-High-Clearance' }
            ) {
                # A naming convention gets copied, and Okta has no undo. Not deactivated either: a
                # zone or a hook that stops working is the same outage as one that is gone.
                InModuleScope TestEnvironment -Parameters @{ Kind = $Kind; Target = $Target; Name = $Name } {
                    param($Kind, $Target, $Name)
                    $script:ForeignTarget = $Target
                    $warnings = @(Remove-OktaEnvironment -Force 3>&1 |
                            Where-Object { $_ -is [System.Management.Automation.WarningRecord] })

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -ne 'GET' -and $Path.StartsWith($script:ForeignTarget)
                    }
                    @($warnings | Where-Object { $_.Message -like "The $Kind '$Name'*left alone*" }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'asks for a warning about a group and an app that it cannot prove' {
                # Both listings leave such an object out, so without the warning nothing says that it is there.
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -Force -WarningAction SilentlyContinue

                    Should-Invoke Get-OktaSeededGroup -Times 1 -Exactly -ParameterFilter { $WarnUnproven }
                    Should-Invoke Get-OktaSeededApp -Times 1 -Exactly -ParameterFilter { $WarnUnproven }
                }
            }

            It 'leaves a user type of our name without the marker, under -Force' {
                InModuleScope TestEnvironment {
                    Mock Invoke-OktaRequest {
                        # Nothing is listed until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($Method -eq 'GET' -and $ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return @()
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/types/user') {
                            return @([PSCustomObject]@{ id = 't3'; name = 'oktalabContractor'; default = $false
                                    displayName = 'Contractor'; description = 'Our contractors'
                                })
                        }
                        return $null
                    }

                    $warnings = @(Remove-OktaEnvironment -Force 3>&1 |
                            Where-Object { $_ -is [System.Management.Automation.WarningRecord] })

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -like '/api/v1/meta/types/user/*'
                    }
                    @($warnings | Where-Object { $_.Message -like "The user type 'oktalabContractor'*left alone*" }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'deletes our linked object definition and leaves the unproved one, under -Force' {
                # Deleting a definition takes every link made with it, on every user, so a name from
                # the seed data is not enough: the prefix and the marker have to be there as well.
                InModuleScope TestEnvironment {
                    $warnings = @(Remove-OktaEnvironment -Force 3>&1 |
                            Where-Object { $_ -is [System.Management.Automation.WarningRecord] })

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and
                        $Path -eq '/api/v1/meta/schemas/user/linkedObjects/oktalabLabMentor'
                    }
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and
                        $Path -eq '/api/v1/meta/schemas/user/linkedObjects/labMentor'
                    }
                    @($warnings | Where-Object { $_.Message -like "The linked object 'labMentor'*left alone*" }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'leaves a prefixed definition without the marker in place' {
                InModuleScope TestEnvironment {
                    Mock Invoke-OktaRequest {
                        # Nothing is listed until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($Method -eq 'GET' -and $ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return @()
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/schemas/user/linkedObjects') {
                            return @([PSCustomObject]@{
                                    primary = @{ name = 'oktalabLabMentor'; description = 'Mentor' }
                                    associated = @{ name = 'oktalabLabMentee'; description = 'Mentee' }
                                })
                        }
                        return $null
                    }

                    $null = Remove-OktaEnvironment -Force -WarningAction SilentlyContinue

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -like '/api/v1/meta/schemas/user/linkedObjects/*'
                    }
                }
            }

            It 'deletes our user type and never the default one' {
                # Deleting the default user type would take every user in the org with it.
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/meta/types/user/t1'
                    }
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/meta/types/user/t0'
                    }
                }
            }

            It 'removes zones only after the policies that reference them' {
                # Okta refuses to delete a zone a policy rule still points at, so the order is a
                # correctness requirement rather than a preference.
                InModuleScope TestEnvironment {
                    $script:TestOrder = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-OktaRequest {
                        # Nothing is listed until the reset has run, so a missing reset fails a count
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($Method -eq 'GET' -and $ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return @()
                        }
                        if ($Method -eq 'DELETE' -and $Path -like '/api/v1/policies/*') {
                            $script:TestOrder.Add('policy')
                        }
                        if ($Method -eq 'DELETE' -and $Path -like '/api/v1/zones/*') {
                            $script:TestOrder.Add('zone')
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/policies') {
                            return @([PSCustomObject]@{ id = 'p1'; name = 'OKTALAB-Admin-Session'
                                    description = 'Administrators [OKTALAB-seed]'
                                })
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/api/v1/zones') {
                            return @([PSCustomObject]@{ id = 'z1'; name = 'OKTALAB-Corporate-Egress'; usage = 'POLICY'
                                    gateways = @(@{ value = '198.51.100.0/24' }, @{ value = '203.0.113.0/24' })
                                })
                        }
                        return $null
                    }

                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force

                    $script:TestOrder.IndexOf('policy') | Should-BeLessThan $script:TestOrder.IndexOf('zone')
                }
            }

            It 'removes nothing new under -Force -WhatIf either' {
                # The -WhatIf guarantee has to hold for the sweeps added later, not just the
                # original four.
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -WhatIf

                    # Not $path: inside a ParameterFilter that name is the bound parameter, so the
                    # comparison would be against itself.
                    foreach ($expectedPath in @('/api/v1/eventHooks/h1', '/api/v1/trustedOrigins/o1',
                            '/api/v1/policies/p1', '/api/v1/zones/z1',
                            '/api/v1/meta/types/user/t1',
                            '/api/v1/meta/schemas/user/linkedObjects/oktalabLabMentor')) {
                        Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                            $Method -eq 'DELETE' -and $Path -eq $expectedPath
                        }
                    }
                }
            }

            It 'honours -Keep for each of them individually' {
                InModuleScope TestEnvironment {
                    $keep = @('EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones',
                        'LinkedObjects', 'UserTypes')
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -Keep $keep

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $isHookOrOrigin = $Path -like '/api/v1/eventHooks/*' -or $Path -like '/api/v1/trustedOrigins/*'
                        $isPolicyOrZone = $Path -like '/api/v1/policies/*' -or $Path -like '/api/v1/zones/*'
                        $isSchema = $Path -like '/api/v1/meta/types/user/*' -or $Path -like '*linkedObjects/*'
                        $Method -eq 'DELETE' -and ($isHookOrOrigin -or $isPolicyOrZone -or $isSchema)
                    }
                }
            }
        }

        Context 'Keep' {

            It 'leaves the service app alone when kept, so the next seed can still authenticate' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -Keep ServiceApp

                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -match '^/api/v1/apps/'
                    }
                }
            }

            It 'leaves the schema alone when kept' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -Keep Schema
                    Should-NotInvoke New-OktaProfileAttribute
                }
            }

            It 'still removes users when only the app is kept' {
                InModuleScope TestEnvironment {
                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Force -Keep ServiceApp

                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/users/u1'
                    }
                }
            }
        }

        Context 'One question' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Only the user is found, and only once the preference has been reset. Without the
                    # reset there is nothing to delete, so the test fails on the missing delete rather
                    # than stopping at a ShouldProcess prompt that an attached console would wait on.
                    Mock Get-OktaSeededUser {
                        if ($ConfirmPreference -ne 'None') { return @() }
                        @([PSCustomObject]@{
                                id = 'u1'
                                status = 'ACTIVE'
                                profile = [PSCustomObject]@{ login = 'awhitfield@oktalab.example.com' }
                            })
                    }
                    Mock Get-OktaSeededGroup { @() }
                    Mock Get-OktaSeededApp { @() }
                    $script:ConfirmSeen = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-OktaRequest {
                        if ($Method -eq 'GET') { return @() }
                        $script:ConfirmSeen.Add([string]$ConfirmPreference)
                        return $null
                    }
                }
            }

            It 'deletes without asking again about each object once the question is answered yes' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $true }

                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/api/v1/users/u1'
                    }
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                }
            }

            It 'deletes nothing when the question is answered no' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }

                    $result = Remove-OktaEnvironment -WarningAction SilentlyContinue -PassThru

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                    Should-NotInvoke Get-OktaSeededUser
                    $removed = @(foreach ($property in $result.PSObject.Properties) {
                            if ($property.Value -is [System.Collections.IDictionary]) { $property.Value['Removed'] }
                        })
                    $removed | Should-BeCollection -Count 0
                }
            }

            It 'names every type the run deletes in its one question, and none it keeps' {
                InModuleScope TestEnvironment {
                    $script:Asked = [System.Collections.Generic.List[string]]::new()
                    Mock Confirm-TestTeardown { $script:Asked.Add($Question); $false }
                    $types = $script:OktaTeardownType
                    $kept = @('ServiceApp', 'Apps')

                    $null = Remove-OktaEnvironment -WarningAction SilentlyContinue -Keep $kept

                    $script:Asked | Should-BeCollection -Count 1
                    $wrong = @(foreach ($name in $types.Keys) {
                            if ($script:Asked[0].Contains($types[$name]) -eq ($kept -contains $name)) { $name }
                        })
                    ($wrong -join ', ') | Should-Be ''
                }
            }

            It 'describes exactly the types -Keep accepts' {
                InModuleScope TestEnvironment {
                    $keep = (Get-Command -Name Remove-OktaEnvironment).Parameters['Keep']
                    $set = @($keep.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })
                    $set | Should-BeCollection -Count 1
                    (@($set[0].ValidValues | Sort-Object) -join ', ') |
                        Should-Be (@($script:OktaTeardownType.Keys | Sort-Object) -join ', ')
                }
            }
        }
    }
}
