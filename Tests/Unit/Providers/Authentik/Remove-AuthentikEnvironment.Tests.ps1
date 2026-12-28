#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Teardown is the destructive half of the module, and the property that matters most is
    that -WhatIf wins over -Force: -Force defeating -WhatIf was the worst defect an earlier
    module shipped, and it is pinned here first. After that, the order - invitations and
    tokens first, bindings before the policies and entitlements they attach, entitlements
    before their applications, applications before their providers, scope mappings after the
    providers that carried them, roles before the groups that hold them, leaf groups before
    their parents, rules before their transports - and the promise that the service account
    is left alone unless asked for, and removed last when it is.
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
            'AccountRead', 'AccountReadFails', 'Accounts', 'Asked', 'ConfirmSeen', 'CredentialFile',
            'Deleted', 'DeleteOutcome', 'HiddenRoles', 'OwnPassword', 'RecordFile', 'RefusedRole',
            'Reply', 'RoleListFails', 'SeededUsers', 'SessionType', 'SessionUser'
        )
    }
}


Describe 'Remove-AuthentikEnvironment' -Tag 'Unit', 'Public', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Identity = 'akadmin'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; CredentialPath = $null }
            }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }

            Mock Get-AuthentikSeededObject {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                switch ($Type) {
                    'Users' {
                        $list = @([PSCustomObject]@{ pk = 11; username = 'awhitfield' })
                        if ($IncludeServiceAccount) { $list += [PSCustomObject]@{ pk = 99; username = 'zz-test-automation' } }
                        return $list
                    }
                    'Groups' {
                        @(
                            [PSCustomObject]@{ pk = 'g-root'; name = 'ZZ-TEST-All Staff'; parents = @() }
                            [PSCustomObject]@{ pk = 'g-leaf'; name = 'ZZ-TEST-Team Platform'; parents = @('g-mid') }
                            [PSCustomObject]@{ pk = 'g-mid'; name = 'ZZ-TEST-Department Engineering'; parents = @('g-root') }
                        )
                    }
                    'Applications' { @([PSCustomObject]@{ pk = 'a1'; pbm_uuid = 'pbm-1'; slug = 'zz-test-payroll'; name = 'ZZ-TEST-Payroll Console' }) }
                    'Providers' { @([PSCustomObject]@{ pk = 5; name = 'ZZ-TEST-Payroll Console Provider' }) }
                    'Entitlements' { @([PSCustomObject]@{ pbm_uuid = 'pbm-e1'; name = 'ZZ-TEST-Administrator'; app_slug = 'zz-test-payroll' }) }
                    'ScopeMappings' { @([PSCustomObject]@{ pk = 'm1'; name = 'ZZ-TEST-Lab Profile' }) }
                    'Outposts' { @([PSCustomObject]@{ pk = '2d9c22e3-bbb1-4671-aebf-9763e109d4e1'; name = 'ZZ-TEST-Edge Proxy' }) }
                    'Certificates' { @([PSCustomObject]@{ pk = 'kp1'; name = 'ZZ-TEST-SAML Signing' }) }
                    'Flows' { @([PSCustomObject]@{ pk = 'f1'; slug = 'zz-test-partner-authentication' }) }
                    'Stages' { @([PSCustomObject]@{ pk = 's1'; name = 'ZZ-TEST-Identify' }) }
                    'Roles' { @([PSCustomObject]@{ pk = 'role-1'; name = 'ZZ-TEST-Lab Operator' }) }
                    'Tokens' { @([PSCustomObject]@{ identifier = 'zz-test-ada-cli' }) }
                    'Invitations' { @([PSCustomObject]@{ pk = 'i1'; name = 'zz-test-forgotten-offer' }) }
                    'Policies' { @([PSCustomObject]@{ pk = 'p1'; name = 'ZZ-TEST-Deny Contractors' }) }
                    'NotificationRules' { @([PSCustomObject]@{ pk = 'r1'; name = 'ZZ-TEST-Lifecycle Watcher' }) }
                    'NotificationTransports' { @([PSCustomObject]@{ pk = 't1'; name = 'ZZ-TEST-Lifecycle Webhook' }) }
                }
            }

            # Pester's mocks live in this runspace and reach no worker, so the pool is replaced by a
            # body that runs the block inline, where the request mock above still applies.
            Mock Invoke-TestParallel {
                $i = 0
                foreach ($item in @($InputObject)) {
                    $output = @()
                    $failure = $null
                    try { $output = @(& $ScriptBlock $item $Parameter) } catch { $failure = $_.Exception.Message }
                    [PSCustomObject]@{ Index = $i; Input = $item; Output = $output; Error = $failure; Warnings = @(); Success = ($null -eq $failure) }
                    $i++
                }
            }
            $script:Deleted = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'GET' -and $Path -eq '/rbac/roles/') {
                    # The hidden per-user roles Authentik makes: for a seeded user, the service
                    # account, the seeded outpost's own service user, and somebody else's user,
                    # which must never be touched.
                    return @(
                        [PSCustomObject]@{ pk = 'mr-11'; name = 'ak-managed-role--user-11' }
                        [PSCustomObject]@{ pk = 'mr-99'; name = 'ak-managed-role--user-99' }
                        [PSCustomObject]@{ pk = 'mr-55'; name = 'ak-managed-role--user-55' }
                        [PSCustomObject]@{ pk = 'mr-2'; name = 'ak-managed-role--user-2' }
                    )
                }
                if ($Method -eq 'GET' -and $Path -eq '/core/users/' -and $Query['username'] -eq 'ak-outpost-2d9c22e3bbb14671aebf9763e109d4e1') {
                    return @([PSCustomObject]@{ pk = 55; username = 'ak-outpost-2d9c22e3bbb14671aebf9763e109d4e1' })
                }
                if ($Method -eq 'GET' -and $Path -eq '/policies/bindings/') {
                    # One binding per target, named after the target so the order is provable.
                    return @([PSCustomObject]@{ pk = "b-$($Query['target'])"; policy = 'p1' })
                }
                if ($Method -eq 'GET' -and $Path -match '^/core/users/(\d+)/$') {
                    if ($script:Deleted.Contains($Path)) { return $null }
                    return [PSCustomObject]@{ pk = [int]$Matches[1] }
                }
                if ($Method -eq 'DELETE') { $script:Deleted.Add($Path) }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        Context 'WhatIf must win over Force' {

            It 'deletes nothing at all under -Force -WhatIf' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force -WhatIf

                    Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'DELETE' }
                }
            }

            It 'reports nothing removed' {
                InModuleScope TestEnvironment {
                    $r = Remove-AuthentikEnvironment -Force -WhatIf -PassThru
                    @($r.Users.Removed + $r.Groups.Removed + $r.Applications.Removed + $r.Policies.Removed).Count | Should-Be 0
                }
            }

            It 'does not touch the service account or its record even when asked to' {
                InModuleScope TestEnvironment {
                    Mock Remove-Item { }
                    Mock Get-TestCredentialRoot { 'TestDrive:/.testenvironment' }
                    $null = Remove-AuthentikEnvironment -Force -WhatIf -RemoveServiceAccount -RemoveCredentialFile

                    Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'DELETE' -and $Path -eq '/core/users/99/' }
                    Should-NotInvoke Remove-Item
                }
            }
        }

        Context 'Force actually removes, in order' {

            It 'removes the bindings on every seeded target before the policy and the entitlement' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    foreach ($binding in '/policies/bindings/b-pbm-1/', '/policies/bindings/b-pbm-e1/', '/policies/bindings/b-r1/') {
                        $script:Deleted.IndexOf($binding) | Should-BeLessThan $script:Deleted.IndexOf('/policies/all/p1/')
                        $script:Deleted.IndexOf($binding) | Should-BeLessThan $script:Deleted.IndexOf('/core/application_entitlements/pbm-e1/')
                    }
                }
            }

            It 'removes invitations and tokens first, entitlements before applications, and roles before groups' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    $script:Deleted[0] | Should-Be '/stages/invitation/invitations/i1/'
                    $script:Deleted[1] | Should-Be '/core/tokens/zz-test-ada-cli/'
                    $script:Deleted.IndexOf('/core/application_entitlements/pbm-e1/') | Should-BeLessThan $script:Deleted.IndexOf('/core/applications/zz-test-payroll/')
                    $script:Deleted.IndexOf('/providers/all/5/') | Should-BeLessThan $script:Deleted.IndexOf('/propertymappings/provider/scope/m1/')
                    # An outpost holds its providers, so it goes before the application; a
                    # certificate is held by a provider, so it goes after.
                    $script:Deleted.IndexOf('/outposts/instances/2d9c22e3-bbb1-4671-aebf-9763e109d4e1/') | Should-BeLessThan $script:Deleted.IndexOf('/core/applications/zz-test-payroll/')
                    $script:Deleted.IndexOf('/providers/all/5/') | Should-BeLessThan $script:Deleted.IndexOf('/crypto/certificatekeypairs/kp1/')
                    # A provider's authorization flow cascades, so the flow goes after the provider;
                    # a stage is bound by the flow, so it goes after the flow.
                    $script:Deleted.IndexOf('/providers/all/5/') | Should-BeLessThan $script:Deleted.IndexOf('/flows/instances/zz-test-partner-authentication/')
                    $script:Deleted.IndexOf('/flows/instances/zz-test-partner-authentication/') | Should-BeLessThan $script:Deleted.IndexOf('/stages/all/s1/')
                    $script:Deleted.IndexOf('/rbac/roles/role-1/') | Should-BeLessThan $script:Deleted.IndexOf('/core/groups/g-leaf/')
                }
            }

            It 'removes the application before its provider' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    $script:Deleted.IndexOf('/core/applications/zz-test-payroll/') | Should-BeLessThan $script:Deleted.IndexOf('/providers/all/5/')
                }
            }

            It 'removes the leaf group before the group it nests under' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    $script:Deleted.IndexOf('/core/groups/g-leaf/') | Should-BeLessThan $script:Deleted.IndexOf('/core/groups/g-mid/')
                    $script:Deleted.IndexOf('/core/groups/g-mid/') | Should-BeLessThan $script:Deleted.IndexOf('/core/groups/g-root/')
                }
            }

            It 'removes users before groups and the rule before its transport' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    $script:Deleted.IndexOf('/core/users/11/') | Should-BeLessThan $script:Deleted.IndexOf('/core/groups/g-leaf/')
                    $script:Deleted.IndexOf('/events/rules/r1/') | Should-BeLessThan $script:Deleted.IndexOf('/events/transports/t1/')
                }
            }

            It 'removes the hidden per-user roles Authentik made for a seeded user and for the outpost''s service user, after them, and nobody else''s' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    $script:Deleted.IndexOf('/core/users/11/') | Should-BeGreaterThan (-1)
                    $script:Deleted.IndexOf('/rbac/roles/mr-11/') | Should-BeGreaterThan $script:Deleted.IndexOf('/core/users/11/')
                    $outpost = $script:Deleted.IndexOf('/outposts/instances/2d9c22e3-bbb1-4671-aebf-9763e109d4e1/')
                    $outpost | Should-BeGreaterThan (-1)
                    $script:Deleted.IndexOf('/rbac/roles/mr-55/') | Should-BeGreaterThan $outpost
                    $script:Deleted | Should-NotContainCollection @('/rbac/roles/mr-2/')
                    $script:Deleted | Should-NotContainCollection @('/rbac/roles/mr-99/')
                }
            }

            It 'reports what it removed per type' {
                InModuleScope TestEnvironment {
                    $r = Remove-AuthentikEnvironment -Force -PassThru
                    $r | Should-HaveType 'AuthentikTeardownResult'
                    $r.Users.Removed | Should-BeCollection @('awhitfield')
                    @($r.Groups.Removed).Count | Should-Be 3
                    $r.Providers.Removed | Should-BeCollection @('ZZ-TEST-Payroll Console Provider')
                }
            }
        }

        Context 'The hidden roles of outposts' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Two outposts with the accounts 55 and 56. Authentik gives an account its role
                    # again as long as the account exists, which is what the live instance did.
                    Mock Get-AuthentikSeededObject {
                        if ($Type -ne 'Outposts') { return @() }
                        @(
                            [PSCustomObject]@{ pk = 'aa-55'; name = 'ZZ-TEST-Edge Proxy' }
                            [PSCustomObject]@{ pk = 'aa-56'; name = 'ZZ-TEST-Gateway' }
                        )
                    }
                    $script:Accounts = [System.Collections.Generic.List[int]]::new()
                    $script:HiddenRoles = [System.Collections.Generic.List[int]]::new()
                    foreach ($key in 55, 56) { $script:Accounts.Add($key); $script:HiddenRoles.Add($key) }
                    # What the deletion of the outpost or account with that key does besides working.
                    $script:DeleteOutcome = @{}
                    $script:AccountReadFails = $false
                    $script:RoleListFails = $false
                    $script:RefusedRole = @()
                    Mock Invoke-AuthentikRequest {
                        if ($Method -eq 'GET' -and $Path -eq '/core/users/') {
                            $key = [int]($Query['username'] -replace '^ak-outpost-aa', '')
                            return @([PSCustomObject]@{ pk = $key; username = $Query['username'] })
                        }
                        if ($Method -eq 'GET' -and $Path -match '^/core/users/(\d+)/$') {
                            $script:AccountRead.Add([int]$Matches[1])
                            if ($script:AccountReadFails) { throw 'HTTP 503' }
                            if ($script:Accounts.Contains([int]$Matches[1])) {
                                return [PSCustomObject]@{ pk = [int]$Matches[1] }
                            }
                            if ($IgnoreStatus -contains 404) { return $null }
                            throw 'HTTP 404'
                        }
                        if ($Method -eq 'GET' -and $Path -eq '/rbac/roles/') {
                            if ($script:RoleListFails) { throw 'HTTP 502' }
                            return @(foreach ($key in $script:HiddenRoles) {
                                    [PSCustomObject]@{ pk = "mr-$key"; name = "ak-managed-role--user-$key" }
                                })
                        }
                        if ($Method -ne 'DELETE') { return $null }
                        $key = [int]($Path -replace '^.*[-/](\d+)/$', '$1')
                        if ($Path -like '/rbac/*') {
                            if ($script:RefusedRole -contains $key) { throw "HTTP 500 for $key" }
                            if (-not $script:Accounts.Contains($key)) { $null = $script:HiddenRoles.Remove($key) }
                        } else {
                            if ($script:DeleteOutcome[$key] -eq 'Refused') { throw 'HTTP 500' }
                            $null = $script:Accounts.Remove($key)
                            if ($script:DeleteOutcome[$key] -eq 'WorkedWithError') { throw 'HTTP 500' }
                            # The second DELETE, after the reply to the first was lost.
                            if ($script:DeleteOutcome[$key] -eq 'ReplyLost' -and $IgnoreStatus -notcontains 404) {
                                throw 'HTTP 404'
                            }
                        }
                        $script:Deleted.Add($Path)
                    }
                    $script:SeededUsers = {
                        if ($Type -ne 'Users') { return @() }
                        @(
                            [PSCustomObject]@{ pk = 55; username = 'first' }
                            [PSCustomObject]@{ pk = 56; username = 'second' }
                        )
                    }
                    $script:AccountRead = [System.Collections.Generic.List[int]]::new()
                }
            }

            It 'leaves none, although Authentik makes one again while its account exists' {
                InModuleScope TestEnvironment {
                    $result = Remove-AuthentikEnvironment -Force -PassThru -ErrorAction Stop

                    $script:HiddenRoles | Should-BeCollection -Count 0
                    $result.Roles.Removed | Should-BeCollection -Count 2
                }
            }

            It 'decides about the role by whether the <Of> is gone, when its deletion <Outcome>, under <Preference>' -ForEach @(
                foreach ($of in 'outpost', 'user') {
                    foreach ($preference in 'Continue', 'Stop') {
                        # Two roles are there at the start.
                        @{ Of = $of; Outcome = 'Refused'; Left = 1; Errors = 1; Preference = $preference }
                        @{ Of = $of; Outcome = 'WorkedWithError'; Left = 0; Errors = 1; Preference = $preference }
                        @{ Of = $of; Outcome = 'ReplyLost'; Left = 0; Errors = 0; Preference = $preference }
                    }
                }
            ) {
                $case = @{ Of = $Of; Outcome = $Outcome; Left = $Left; Errors = $Errors; Preference = $Preference }
                InModuleScope TestEnvironment -Parameters $case {
                    param($Of, $Outcome, $Left, $Errors, $Preference)
                    if ($Of -eq 'user') { Mock Get-AuthentikSeededObject $script:SeededUsers }
                    # The first one fails, so that under Stop its error comes before the second.
                    $script:DeleteOutcome[55] = $Outcome
                    $teardown = { Remove-AuthentikEnvironment -Force -WarningAction SilentlyContinue -ErrorAction $Preference 2>&1 }

                    if ($Preference -eq 'Stop' -and $Errors -gt 0) {
                        $teardown | Should-Throw -ExceptionMessage '*HTTP 500*'
                    } else {
                        @(& $teardown) | Should-BeCollection -Count $Errors
                    }

                    $script:HiddenRoles | Should-BeCollection -Count $Left
                    $script:HiddenRoles | Should-NotContainCollection @(56)
                }
            }

            It 'names the roles when it cannot tell whether the accounts are gone, and asks once, under <Preference>' -ForEach @(
                @{ Preference = 'Continue' }
                @{ Preference = 'Stop' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $script:DeleteOutcome[55] = 'WorkedWithError'
                    $script:DeleteOutcome[56] = 'WorkedWithError'
                    $script:AccountReadFails = $true
                    $expected = '*ak-managed-role--user-55, ak-managed-role--user-56*by hand*HTTP 503*'

                    if ($Preference -eq 'Stop') {
                        { Remove-AuthentikEnvironment -Force -ErrorAction Stop } |
                            Should-Throw -ExceptionMessage $expected
                    } else {
                        $result = Remove-AuthentikEnvironment -Force -WarningAction SilentlyContinue -PassThru -ErrorAction SilentlyContinue
                        $result.Roles.Errors | Should-BeCollection -Count 1
                        $result.Roles.Errors[0] | Should-BeLikeString $expected
                    }
                    $script:AccountRead | Should-BeCollection -Count 1
                    $script:HiddenRoles | Should-BeCollection -Count 2
                }
            }

            It 'names every hidden role it could not delete in one error, under <Preference>' -ForEach @(
                @{ Preference = 'Continue' }
                @{ Preference = 'Stop' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $script:RefusedRole = 55, 56
                    $expected = '*ak-managed-role--user-55*ak-managed-role--user-56*by hand*HTTP 500 for 55*HTTP 500 for 56*'

                    if ($Preference -eq 'Stop') {
                        { Remove-AuthentikEnvironment -Force -ErrorAction Stop } |
                            Should-Throw -ExceptionMessage $expected
                    } else {
                        $output = @(Remove-AuthentikEnvironment -Force -WarningAction SilentlyContinue -PassThru -ErrorAction Continue 2>&1)
                        $output | Should-BeCollection -Count 2
                        "$($output[0])" | Should-BeLikeString $expected
                        $output[1].Roles.Errors | Should-BeCollection -Count 1
                    }
                }
            }

            It 'names the roles that may be left when it cannot list them, under <Preference>' -ForEach @(
                @{ Preference = 'Continue' }
                @{ Preference = 'Stop' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $script:RoleListFails = $true
                    $expected = '*ak-managed-role--user-55, ak-managed-role--user-56*HTTP 502*'

                    if ($Preference -eq 'Stop') {
                        { Remove-AuthentikEnvironment -Force -ErrorAction Stop } |
                            Should-Throw -ExceptionMessage $expected
                    } else {
                        $output = @(Remove-AuthentikEnvironment -Force -WarningAction SilentlyContinue -PassThru -ErrorAction Continue 2>&1)
                        $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                        $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                        $errors | Should-BeCollection -Count 1
                        $result | Should-BeCollection -Count 1
                        $result[0].Roles.Errors | Should-BeCollection -Count 1
                        $result[0].Roles.Errors[0] | Should-BeLikeString $expected
                        $result[0].Outposts.Errors | Should-BeCollection -Count 0
                    }
                    @($script:Deleted) | Should-BeCollection -Count 2
                }
            }

            It 'deletes nothing under -Force -WhatIf, and previews the hidden roles as well' {
                InModuleScope TestEnvironment {
                    $result = Remove-AuthentikEnvironment -Force -WhatIf -PassThru

                    $script:Deleted | Should-BeCollection -Count 0
                    $result.Roles.Removed | Should-BeCollection -Count 0
                    Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq '/rbac/roles/'
                    }
                }
            }

            It 'removes the hidden role with its <Of> under -Keep Roles, because nothing could find it later' -ForEach @(
                @{ Of = 'outpost' }
                @{ Of = 'user' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Of = $Of } {
                    param($Of)
                    if ($Of -eq 'user') { Mock Get-AuthentikSeededObject $script:SeededUsers }

                    $null = Remove-AuthentikEnvironment -Force -Keep Roles

                    $script:HiddenRoles | Should-BeCollection -Count 0
                    @($script:Deleted) | Should-BeCollection -Count 4
                }
            }

            It 'leaves the hidden role of an account that -Keep keeps' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force -Keep Outposts

                    $script:HiddenRoles | Should-BeCollection -Count 2
                }
            }
        }

        Context 'The service account' {

            It 'is left alone by default' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force
                    $script:Deleted | Should-NotContainCollection @('/core/users/99/')
                }
            }

            It 'is removed last when asked, <Order> its hidden role, in a session with <AuthType> of <Identity>' -ForEach @(
                @{ AuthType = 'ApiToken'; Identity = 'akadmin'; Order = 'before'; Last = '/core/users/99/', '/rbac/roles/mr-99/' }
                @{ AuthType = 'ServiceAccount'; Identity = 'zz-test-automation'; Order = 'after'
                    Last = '/rbac/roles/mr-99/', '/core/users/99/'
                }
                @{ AuthType = 'ApiToken'; Identity = 'zz-test-automation'; Order = 'after'
                    Last = '/rbac/roles/mr-99/', '/core/users/99/'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ AuthType = $AuthType; Identity = $Identity; Last = $Last } {
                    param($AuthType, $Identity, $Last)
                    $script:SessionType = $AuthType
                    $script:SessionUser = $Identity
                    Mock Get-AuthentikConnection {
                        @{ BaseUrl = 'https://auth.example.com'; AuthType = $script:SessionType; Prefix = 'ZZ-TEST-'
                            Identity = $script:SessionUser
                            SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; CredentialPath = $null
                        }
                    }

                    $null = Remove-AuthentikEnvironment -Force -RemoveServiceAccount -WarningAction SilentlyContinue

                    $script:Deleted[$script:Deleted.Count - 2] | Should-Be $Last[0]
                    $script:Deleted[$script:Deleted.Count - 1] | Should-Be $Last[1]
                }
            }

            It 'reads the vault pointer out of the record before deleting the file' {
                InModuleScope TestEnvironment {
                    $record = Join-Path -Path $TestDrive -ChildPath 'auth.example.com.serviceaccount.json'
                    '{"baseUrl":"https://auth.example.com","username":"zz-test-automation","userPk":99,"protection":"SecretStore","vaultName":"AuthentikEnvironment","secretName":"AuthentikEnvironment-auth.example.com-zz-test-automation"}' |
                        Set-Content -LiteralPath $record
                    Mock Get-AuthentikCredentialPath {
                        # No credential record until the reset has run, so a missing reset fails a check
                        # instead of stopping at a per-object prompt in an attached terminal.
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $record
                    }
                    Mock Remove-TestVaultSecret { $true }
                    # The session ended with the account, so the account must not be asked for.
                    Mock Invoke-AuthentikRequest { throw 'HTTP 403' } -ParameterFilter {
                        $Method -eq 'GET' -and $Path -eq '/core/users/99/'
                    }

                    $switches = @{ Force = $true; RemoveServiceAccount = $true; RemoveCredentialFile = $true }
                    $result = Remove-AuthentikEnvironment @switches -PassThru

                    $secretLabel = 'AuthentikEnvironment\AuthentikEnvironment-auth.example.com-zz-test-automation'
                    @($result.ServiceAccount.Removed) | Should-ContainCollection @($secretLabel, $record)

                    Should-Invoke Remove-TestVaultSecret -Times 1 -Exactly -ParameterFilter { $SecretName -like 'AuthentikEnvironment-*' }
                    Test-Path -LiteralPath $record | Should-BeFalse
                }
            }

            It 'keeps the record and the secret of an account that could not be deleted, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    # The record is the only copy of a credential that still works.
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath "account-left-$Preference.json"
                    $pointer = '{"username":"zz-test-automation","userPk":99,' +
                    '"protection":"SecretStore","vaultName":"Lab","secretName":"key"}'
                    [System.IO.File]::WriteAllText($script:CredentialFile, $pointer)
                    Mock Get-AuthentikCredentialPath {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $script:CredentialFile
                    }
                    Mock Remove-TestVaultSecret { $true }
                    Mock Invoke-AuthentikRequest {
                        [PSCustomObject]@{ pk = 99; username = 'zz-test-automation' }
                    } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/core/users/99/' }
                    Mock Invoke-AuthentikRequest { throw 'Authentik DELETE failed with HTTP 403: no' } -ParameterFilter {
                        $Method -eq 'DELETE' -and $Path -eq '/core/users/99/'
                    }

                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    $teardownArgs = @{
                        Force = $true
                        RemoveServiceAccount = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'
                    }
                    try {
                        Remove-AuthentikEnvironment @teardownArgs 2>&1 | ForEach-Object { $received.Add($_) }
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
                        @($result[0].ServiceAccount.Removed) | Should-NotContainCollection @($script:CredentialFile)
                        $result[0].ServiceAccount.Errors[-1] | Should-BeLikeString "*was kept*'zz-test-automation', which still exists*"
                        $accountErrors = @($received | Where-Object {
                                $_ -is $errorType -and
                                $_.FullyQualifiedErrorId -like 'TestCredentialAccountNotDeleted*'
                            })
                        $accountErrors | Should-BeCollection -Count 1
                    }
                }
            }

            It 'removes the record of an account that is already gone' {
                InModuleScope TestEnvironment {
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath 'account-gone.json'
                    $text = '{"username":"zz-test-automation","userPk":99}'
                    [System.IO.File]::WriteAllText($script:CredentialFile, $text)
                    Mock Invoke-AuthentikRequest { } -ParameterFilter {
                        $Method -eq 'GET' -and $Path -eq '/core/users/99/'
                    }
                    Mock Get-AuthentikCredentialPath { $script:CredentialFile }
                    Mock Get-AuthentikSeededObject { @() }

                    $teardownArgs = @{
                        Force = $true
                        RemoveServiceAccount = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                    }
                    $result = Remove-AuthentikEnvironment @teardownArgs

                    [System.IO.File]::Exists($script:CredentialFile) | Should-BeFalse
                    @($result.ServiceAccount.Errors) | Should-BeCollection -Count 0
                    @($result.ServiceAccount.Removed) | Should-BeCollection -Count 1
                    $result.ServiceAccount.Removed[0] | Should-Be $script:CredentialFile
                }
            }

            It 'judges the record by the account in it: <Case>' -ForEach @(
                @{
                    Case = 'another account that exists'
                    Record = '{"username":"lab-automation","userPk":7}'
                    Reply = 'found'
                    Expected = "*was kept*'lab-automation', which still exists*"
                }
                @{
                    Case = 'another account that is gone'
                    Record = '{"username":"lab-automation","userPk":7}'
                    Reply = 'gone'
                    Expected = ''
                }
                @{
                    Case = 'an account whose number belongs to another name now'
                    Record = '{"username":"old-automation","userPk":7}'
                    Reply = 'found'
                    Expected = "*was kept*not known*'old-automation'*'lab-automation' now*"
                }
                @{
                    Case = 'an account that cannot be looked up'
                    Record = '{"username":"lab-automation","userPk":7}'
                    Reply = 'refused'
                    Expected = '*was kept*not known*HTTP 502*'
                }
                @{
                    Case = 'the account of the session, not asked for'
                    Record = '{"username":"me-automation","userPk":8}'
                    Reply = 'gone'
                    Expected = "*was kept*'me-automation', which still exists*"
                }
                @{
                    Case = 'no account'
                    Record = '{"protection":"DPAPI"}'
                    Reply = 'gone'
                    Expected = '*was kept*does not name its account*'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Record = $Record; Reply = $Reply; Expected = $Expected } {
                    param($Record, $Reply, $Expected)
                    $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                    [System.IO.File]::WriteAllText($script:CredentialFile, $Record)
                    $script:Reply = $Reply
                    Mock Get-AuthentikCredentialPath { $script:CredentialFile }
                    Mock Get-AuthentikConnection {
                        @{ BaseUrl = 'https://auth.example.com'; AuthType = 'ApiToken'; Identity = 'me-automation'
                            Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'
                        }
                    }
                    Mock Invoke-AuthentikRequest {
                        if ($script:Reply -eq 'refused') { throw 'HTTP 502' }
                        if ($script:Reply -eq 'found') { [PSCustomObject]@{ pk = 7; username = 'lab-automation' } }
                    } -ParameterFilter { $Method -eq 'GET' -and $Path -like '/core/users/[78]/' -and $IgnoreStatus -eq 404 }

                    $teardownArgs = @{
                        Force = $true
                        RemoveServiceAccount = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = 'SilentlyContinue'
                        WarningAction = 'SilentlyContinue'
                    }
                    $result = Remove-AuthentikEnvironment @teardownArgs

                    [System.IO.File]::Exists($script:CredentialFile) | Should-Be ([bool]$Expected)
                    if ($Expected) {
                        $result.ServiceAccount.Errors[-1] | Should-BeLikeString $Expected
                    } else {
                        @($result.ServiceAccount.Errors) | Should-BeCollection -Count 0
                    }
                }
            }

            It 'hands -VaultPassword to the removal of the record' {
                InModuleScope TestEnvironment {
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                    $script:RecordFile = Join-Path -Path $TestDrive -ChildPath 'own-password.json'
                    [System.IO.File]::WriteAllText($script:RecordFile, '{}')
                    Mock Get-AuthentikCredentialPath { $script:RecordFile }
                    Mock Remove-TestCredentialRecord { [PSCustomObject]@{ Removed = @($Path) } }

                    $removeArgs = @{
                        Force = $true
                        RemoveServiceAccount = $true
                        RemoveCredentialFile = $true
                        VaultPassword = $script:OwnPassword
                    }
                    $null = Remove-AuthentikEnvironment @removeArgs

                    Should-Invoke Remove-TestCredentialRecord -Times 1 -Exactly -ParameterFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                    }
                }
            }

            It 'keeps the record, and reports the error once, when its vault secret could not be removed' {
                InModuleScope TestEnvironment {
                    # The record is the only pointer to the secret: deleted, it would leave the
                    # secret in the shared store with nothing to find it by.
                    $record = Join-Path -Path $TestDrive -ChildPath 'kept.serviceaccount.json'
                    $pointer = '{"baseUrl":"https://auth.example.com","username":"zz-test-automation",' +
                        '"userPk":99,"protection":"SecretStore","vaultName":"AuthentikEnvironment",' +
                        '"secretName":"AuthentikEnvironment-auth.example.com-zz-test-automation"}'
                    [System.IO.File]::WriteAllText($record, $pointer)
                    Mock Get-AuthentikCredentialPath {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $record
                    }
                    Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                    $teardownArgs = @{
                        Force = $true
                        RemoveServiceAccount = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = 'Continue'
                        WarningAction = 'SilentlyContinue'
                    }
                    $output = @(Remove-AuthentikEnvironment @teardownArgs 2>&1)
                    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                    Test-Path -LiteralPath $record | Should-BeTrue
                    $result | Should-BeCollection -Count 1
                    @($result[0].ServiceAccount.Errors) | Should-BeCollection -Count 1
                    $result[0].ServiceAccount.Errors[0] | Should-BeLikeString '*was kept*could not be read*'
                    @($result[0].ServiceAccount.Removed) | Should-NotContainCollection @($record)
                    @($errors | Where-Object { $_.FullyQualifiedErrorId -like 'TestCredentialSecretNotRemoved*' }) |
                        Should-BeCollection -Count 1
                }
            }

            It 'returns its result, and then ends with that error and no other, under Stop' {
                InModuleScope TestEnvironment {
                    $record = Join-Path -Path $TestDrive -ChildPath 'kept-stop.serviceaccount.json'
                    $pointer = '{"baseUrl":"https://auth.example.com","username":"zz-test-automation",' +
                        '"userPk":99,"protection":"SecretStore","vaultName":"AuthentikEnvironment",' +
                        '"secretName":"AuthentikEnvironment-auth.example.com-zz-test-automation"}'
                    [System.IO.File]::WriteAllText($record, $pointer)
                    Mock Get-AuthentikCredentialPath {
                        if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                            return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                        }
                        $record
                    }
                    Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    try {
                        $teardownArgs = @{
                            Force = $true
                            RemoveServiceAccount = $true
                            RemoveCredentialFile = $true
                            PassThru = $true
                            ErrorAction = 'Stop'
                            WarningAction = 'SilentlyContinue'
                        }
                        Remove-AuthentikEnvironment @teardownArgs | ForEach-Object { $received.Add($_) }
                    } catch {
                        $caught = $_
                    }

                    $caught | Should-NotBeNull
                    $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialSecretNotRemoved*'
                    $caught.Exception.Message | Should-NotBeLikeString 'Could not remove the service account*'
                    $received | Should-BeCollection -Count 1
                    @($received[0].ServiceAccount.Errors) | Should-BeCollection -Count 1
                    $received[0].ServiceAccount.Errors[0] | Should-BeLikeString '*was kept*could not be read*'
                    Test-Path -LiteralPath $record | Should-BeTrue
                }
            }
        }

        Context 'Keep' {

            It 'honours -Keep for each type individually' {
                InModuleScope TestEnvironment {
                    foreach ($case in @(
                            @{ Keep = 'Invitations'; Path = '/stages/invitation/invitations/i1/' }
                            @{ Keep = 'Tokens'; Path = '/core/tokens/zz-test-ada-cli/' }
                            @{ Keep = 'Bindings'; Path = '/policies/bindings/b-pbm-1/' }
                            @{ Keep = 'Policies'; Path = '/policies/all/p1/' }
                            @{ Keep = 'Entitlements'; Path = '/core/application_entitlements/pbm-e1/' }
                            @{ Keep = 'Outposts'; Path = '/outposts/instances/2d9c22e3-bbb1-4671-aebf-9763e109d4e1/' }
                            @{ Keep = 'Applications'; Path = '/core/applications/zz-test-payroll/' }
                            @{ Keep = 'ScopeMappings'; Path = '/propertymappings/provider/scope/m1/' }
                            @{ Keep = 'Certificates'; Path = '/crypto/certificatekeypairs/kp1/' }
                            @{ Keep = 'Flows'; Path = '/flows/instances/zz-test-partner-authentication/' }
                            @{ Keep = 'Flows'; Path = '/stages/all/s1/' }
                            @{ Keep = 'Roles'; Path = '/rbac/roles/role-1/' }
                            @{ Keep = 'Users'; Path = '/core/users/11/' }
                            @{ Keep = 'Groups'; Path = '/core/groups/g-root/' }
                            @{ Keep = 'NotificationRules'; Path = '/events/rules/r1/' }
                        )) {
                        $script:Deleted.Clear()
                        $null = Remove-AuthentikEnvironment -Force -Keep $case.Keep
                        $expectedPath = $case.Path
                        $script:Deleted | Should-NotContainCollection @($expectedPath)
                        $script:Deleted.Count | Should-BeGreaterThan 0
                    }
                }
            }

            It 'keeps the provider along with its application' {
                InModuleScope TestEnvironment {
                    $null = Remove-AuthentikEnvironment -Force -Keep Applications
                    $script:Deleted | Should-NotContainCollection @('/providers/all/5/')
                }
            }
        }

        Context 'One question' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Only the user is found, and only once the preference has been reset. Without the
                    # reset there is nothing to delete, so the test fails on the missing delete rather
                    # than stopping at a ShouldProcess prompt that an attached console would wait on.
                    Mock Get-AuthentikSeededObject {
                        if ($Type -ne 'Users' -or $ConfirmPreference -ne 'None') { return @() }
                        @([PSCustomObject]@{ pk = 11; username = 'awhitfield' })
                    }
                    $script:ConfirmSeen = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-AuthentikRequest {
                        if ($Method -eq 'GET') { return @() }
                        $script:Deleted.Add($Path)
                        $script:ConfirmSeen.Add([string]$ConfirmPreference)
                        return $null
                    }
                }
            }

            It 'deletes without asking again about each object once the question is answered yes' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $true }

                    $null = Remove-AuthentikEnvironment

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    @($script:Deleted) | Should-BeCollection @('/core/users/11/')
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                }
            }

            It 'deletes nothing when the question is answered no' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }

                    $null = Remove-AuthentikEnvironment

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    Should-NotInvoke Get-AuthentikSeededObject
                    $script:Deleted | Should-BeCollection -Count 0
                }
            }

            It 'names every type the run deletes in its one question, and none it keeps' {
                InModuleScope TestEnvironment {
                    $script:Asked = [System.Collections.Generic.List[string]]::new()
                    Mock Confirm-TestTeardown { $script:Asked.Add($Question); $false }
                    $types = $script:AuthentikTeardownType
                    $kept = @('Flows', 'Roles')

                    $null = Remove-AuthentikEnvironment -Keep $kept

                    $script:Asked | Should-BeCollection -Count 1
                    $wrong = @(foreach ($name in $types.Keys) {
                            if ($script:Asked[0].Contains($types[$name]) -eq ($kept -contains $name)) { $name }
                        })
                    ($wrong -join ', ') | Should-Be ''
                }
            }

            It 'describes exactly the types -Keep accepts' {
                InModuleScope TestEnvironment {
                    $keep = (Get-Command -Name Remove-AuthentikEnvironment).Parameters['Keep']
                    $set = @($keep.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })
                    $set | Should-BeCollection -Count 1
                    (@($set[0].ValidValues | Sort-Object) -join ', ') |
                        Should-Be (@($script:AuthentikTeardownType.Keys | Sort-Object) -join ', ')
                }
            }
        }
    }
}
