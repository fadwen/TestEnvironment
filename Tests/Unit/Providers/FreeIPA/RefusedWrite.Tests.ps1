#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    One write of each seed step refused, under both error preferences. Each step wrote its error where
    the object failed, so under -ErrorAction Stop it ended there: the objects after it were not made, and
    there was no result. A caller that asked to stop gets the same work and the same result as one that did
    not, and the error after them.

    The error id says what became of the object. One that the realm refused to make or to update is not in
    the result. One that stands and lacks what a later request would have given it is there, and the id is
    another.

    The realm is a stand-in. It takes every request but the one that a test has it refuse, and holds
    nothing at first. For the updates it holds what an earlier run of the step made.
#>

BeforeDiscovery {
    $providerPath = $PSScriptRoot
    foreach ($level in 1..4) { $providerPath = Split-Path -Path $providerPath -Parent }
    foreach ($child in 'Providers', 'FreeIPA', 'Public') {
        $providerPath = Join-Path -Path $providerPath -ChildPath $child
    }
    $steps = @(Get-ChildItem -LiteralPath $providerPath -File | ForEach-Object { $_.BaseName } |
            Where-Object { $_ -match '^New-FreeIPA(?!Environment$|ServiceApp$)' })
    $script:StepCases = foreach ($step in $steps) {
        foreach ($preference in 'Stop', 'Continue') { @{ Step = $step; Preference = $preference } }
    }

    # Refused is the first request that matches. Lost says how many objects the result then lacks.
    $later = @(
        @{
            Step = 'AutomemberRule'; Refused = 'automember_add_condition'
            Id = 'AutomemberConditionNotAdded'
            Said = "Automember rule '*' exists, but condition '*' could not be added: *"
        }
        @{
            Step = 'AutomemberRule'; Refused = 'automember_rebuild'
            Id = 'AutomemberNotRebuilt'; Said = 'Failed to rebuild * users: *'
        }
        @{
            Step = 'Automount'; Refused = 'automountmap_add_indirect'
            Id = 'AutomountMapNotCreated'; Said = "Failed to create automount map '*': *"
        }
        @{
            Step = 'Automount'; Refused = 'automountkey_add'; Lost = 1
            Id = 'AutomountKeyNotCreated'; Said = "Failed to create automount key '*': *"
        }
        @{
            Step = 'CaAcl'; Refused = 'caacl_add_user'
            Id = 'CaAclMemberNotAdded'; Said = "Failed to add members to CA ACL '*': *"
        }
        @{
            Step = 'CaAcl'; Refused = 'caacl_disable'
            Id = 'CaAclStateNotSet'; Said = "CA ACL '*' exists, but could not be disabled: *"
        }
        @{
            Step = 'CertMapRule'; Refused = 'certmaprule_disable'
            Id = 'CertMapRuleStateNotSet'
            Said = "Certificate mapping rule '*' exists, but could not be disabled: *"
        }
        @{
            Step = 'Certificate'; Refused = 'cert_revoke'
            Id = 'CertificateNotRevoked'
            Said = "Certificate '*' was issued to * with serial number *, but could not be revoked: *. It is *"
        }
        @{
            Step = 'DnsZone'; Refused = 'dnsrecord_add'
            Id = 'DnsRecordNotCreated'; Said = "Failed to create DNS record '*' (CNAME) in *: *"
        }
        @{
            Step = 'Group'; Refused = 'group_add_member'
            Id = 'GroupNotNested'; Said = "Failed to nest under '*': *"
        }
        @{
            Step = 'Group'; Refused = 'group_add_member_manager'
            Id = 'GroupManagerNotAdded'; Said = "Failed to add member managers to group '*': *"
        }
        @{
            Step = 'HbacRule'; Refused = 'hbacsvcgroup_add'
            Id = 'HbacServiceGroupNotCreated'; Said = "Failed to create HBAC service group '*': *"
            # Its members are not added either.
            Skipped = 1
        }
        @{
            Step = 'HbacRule'; Refused = 'hbacsvcgroup_add_member'
            Id = 'HbacMemberNotAdded'; Said = "Failed to add members to HBAC service group '*': *"
        }
        @{
            Step = 'HbacRule'; Refused = 'hbacrule_add_host'
            Id = 'HbacMemberNotAdded'; Said = "Failed to add members to HBAC rule '*': *"
        }
        @{
            Step = 'HbacRule'; Refused = 'hbacrule_disable'
            Id = 'HbacRuleStateNotSet'; Said = "HBAC rule '*' exists, but could not be disabled: *"
        }
        @{
            Step = 'Host'; Refused = 'hostgroup_add_member'
            Id = 'HostMemberNotAdded'; Said = "Failed to add members to host group '*': *"
        }
        @{
            Step = 'Host'; Refused = 'host_add_managedby'
            Id = 'HostManagerNotSet'; Said = "Failed to set the manager of '*': *"
        }
        @{
            Step = 'Hostgroup'; Refused = 'hostgroup_add_member'
            Id = 'HostgroupNotNested'; Said = "Failed to nest under '*': *"
        }
        @{
            Step = 'Hostgroup'; Refused = 'hostgroup_add_member_manager'
            Id = 'HostgroupManagerNotAdded'; Said = "Failed to add member managers to host group '*': *"
        }
        @{
            Step = 'IdView'; Refused = 'idoverrideuser_add'
            Id = 'IdOverrideNotCreated'
            Said = "ID view '*' exists, but the user override for * could not be created: *"
        }
        @{
            # Whether it is there is not known, so nothing is sent for it.
            Step = 'IdView'; Refused = 'idoverrideuser_show'; Skipped = 1
            Id = 'IdOverrideNotCreated'
            Said = "ID view '*' exists, but the user override for * could not be looked up: *"
        }
        @{
            Step = 'IdView'; Refused = 'idview_apply'
            Id = 'IdViewNotApplied'; Said = "Failed to apply ID view '*': *"
        }
        @{
            Step = 'Netgroup'; Refused = 'netgroup_add_member'
            Id = 'NetgroupMemberNotAdded'; Said = "Failed to add members to netgroup '*': *"
        }
        @{
            Step = 'Role'; Refused = 'privilege_add'
            Id = 'PrivilegeNotCreated'; Said = "Failed to create privilege '*': *"
            Skipped = 1
        }
        @{
            Step = 'Role'; Refused = 'privilege_add_permission'
            Id = 'RoleMemberNotAdded'; Said = "Failed to add permissions to privilege '*': *"
        }
        @{
            Step = 'Role'; Refused = 'role_add_privilege'
            Id = 'RoleMemberNotAdded'; Said = "Failed to add privileges to role '*': *"
        }
        @{
            Step = 'Role'; Refused = 'role_add_member'
            Id = 'RoleMemberNotAdded'; Said = "Failed to add members to role '*': *"
        }
        @{
            Step = 'SelinuxUserMap'; Refused = 'selinuxusermap_add_user'
            Id = 'SelinuxMemberNotAdded'; Said = "Failed to add members to SELinux user map '*': *"
        }
        @{
            Step = 'SelinuxUserMap'; Refused = 'selinuxusermap_disable'
            Id = 'SelinuxUserMapStateNotSet'
            Said = "SELinux user map '*' exists, but could not be disabled: *"
        }
        @{
            Step = 'Service'; Refused = 'service_add_host'
            Id = 'ServiceMemberNotAdded'; Said = "Failed to let hosts manage service '*': *"
        }
        @{
            Step = 'Service'; Refused = 'servicedelegationtarget_add'
            Id = 'DelegationTargetNotCreated'; Said = "Failed to create delegation target '*': *"
            Skipped = 1
        }
        @{
            Step = 'Service'; Refused = 'servicedelegationtarget_add_member'
            Id = 'ServiceMemberNotAdded'; Said = "Failed to add members to delegation target '*': *"
        }
        @{
            Step = 'Service'; Refused = 'servicedelegationrule_add'
            Id = 'DelegationRuleNotCreated'; Said = "Failed to create delegation rule '*': *"
            # Neither its members nor its targets.
            Skipped = 2
        }
        @{
            Step = 'Service'; Refused = 'servicedelegationrule_add_member'
            Id = 'ServiceMemberNotAdded'; Said = "Failed to add members to delegation rule '*': *"
        }
        @{
            Step = 'Service'; Refused = 'servicedelegationrule_add_target'
            Id = 'ServiceMemberNotAdded'; Said = "Failed to add targets to delegation rule '*': *"
        }
        @{
            Step = 'SudoRule'; Refused = 'sudocmdgroup_add'
            Id = 'SudoCommandGroupNotCreated'; Said = "Failed to create sudo command group '*': *"
            Skipped = 1
        }
        @{
            Step = 'SudoRule'; Refused = 'sudocmdgroup_add_member'
            Id = 'SudoMemberNotAdded'; Said = "Failed to add members to sudo command group '*': *"
        }
        @{
            Step = 'SudoRule'; Refused = 'sudorule_add_allow_command'
            Id = 'SudoMemberNotAdded'; Said = "Failed to add members to sudo rule '*': *"
        }
        @{
            Step = 'SudoRule'; Refused = 'sudorule_add_option'
            Id = 'SudoOptionNotAdded'; Said = "Sudo rule '*' exists, but option '*' could not be added: *"
        }
        @{
            Step = 'SudoRule'; Refused = 'sudorule_disable'
            Id = 'SudoRuleStateNotSet'; Said = "Sudo rule '*' exists, but could not be disabled: *"
        }
        @{
            Step = 'User'; Refused = 'group_show'; Lost = 1
            Id = 'UserNotCreated'; Said = "Failed to create user '*': *"
        }
        @{
            Step = 'User'; Refused = 'Set-FreeIPAPassword'
            Id = 'UserPasswordNotSet'
            Said = "User '*' was created with a password that nobody knows, because the one of *: *"
        }
        @{
            Step = 'User'; Refused = 'user_add_certmapdata'
            Id = 'UserNotCompleted'
            Said = "User '*' exists, but could not be given its certificate mapping data: *"
        }
        @{
            Step = 'User'; Refused = 'user_disable'
            Id = 'UserNotCompleted'; Said = "User '*' exists, but could not be disabled: *"
        }
        @{
            Step = 'User'; Refused = 'group_add_member'
            Id = 'UserMemberNotAdded'; Said = "Failed to add members to group '*': *"
        }
        @{
            Step = 'User'; Refused = 'group_add_member_manager'
            Id = 'UserManagerNotAdded'; Said = "Failed to add member managers to group '*': *"
        }
        @{
            Step = 'User'; Refused = 'user_del'
            Id = 'UserNotPreserved'; Said = "Failed to preserve user '*': *"
        }
    )
    $script:LaterCases = foreach ($case in $later) {
        foreach ($preference in 'Stop', 'Continue') {
            @{ Lost = 0; Skipped = 0 } + @{ Preference = $preference } | ForEach-Object {
                foreach ($key in $case.Keys) { $_[$key] = $case[$key] }
                $_
            }
        }
    }

    $script:UpdateCases = @(
        @{ Step = 'AutomemberRule'; Refused = 'automember_mod' }
        @{ Step = 'Automount'; Refused = 'automountmap_mod'; Id = 'AutomountMapNotCreated' }
        @{ Step = 'Automount'; Refused = 'automountkey_mod'; Id = 'AutomountKeyNotCreated' }
        @{ Step = 'CaAcl'; Refused = 'caacl_mod' }
        @{ Step = 'CertMapRule'; Refused = 'certmaprule_mod' }
        @{ Step = 'DnsZone'; Refused = 'dnsrecord_mod'; Id = 'DnsRecordNotCreated' }
        @{ Step = 'Group'; Refused = 'group_mod' }
        @{ Step = 'HbacRule'; Refused = 'hbacsvc_mod'; Id = 'HbacServiceNotCreated' }
        @{ Step = 'HbacRule'; Refused = 'hbacsvcgroup_mod'; Id = 'HbacServiceGroupNotCreated' }
        @{ Step = 'HbacRule'; Refused = 'hbacrule_mod' }
        @{ Step = 'Host'; Refused = 'host_mod' }
        @{ Step = 'Hostgroup'; Refused = 'hostgroup_mod' }
        @{ Step = 'IdView'; Refused = 'idview_mod' }
        @{
            Step = 'IdView'; Refused = 'idoverrideuser_mod'; Id = 'IdOverrideNotCreated'
            Said = "ID view '*' exists, but the user override for * could not be updated: The realm refused it."
        }
        @{
            Step = 'IdView'; Refused = 'idoverridegroup_mod'; Id = 'IdOverrideNotCreated'
            Said = "ID view '*' exists, but the group override for * could not be updated: The realm refused it."
        }
        @{ Step = 'IdentityProvider'; Refused = 'radiusproxy_mod' }
        @{ Step = 'IdentityProvider'; Refused = 'idp_mod' }
        @{ Step = 'Netgroup'; Refused = 'netgroup_mod' }
        @{ Step = 'OtpToken'; Refused = 'otptoken_mod' }
        @{ Step = 'PasswordPolicy'; Refused = 'pwpolicy_mod' }
        @{ Step = 'Role'; Refused = 'permission_mod'; Id = 'PermissionNotCreated' }
        @{ Step = 'Role'; Refused = 'privilege_mod'; Id = 'PrivilegeNotCreated' }
        @{ Step = 'Role'; Refused = 'role_mod' }
        @{ Step = 'SelinuxUserMap'; Refused = 'selinuxusermap_mod' }
        @{ Step = 'Service'; Refused = 'service_mod' }
        @{ Step = 'SudoRule'; Refused = 'sudocmd_mod'; Id = 'SudoCommandNotCreated' }
        @{ Step = 'SudoRule'; Refused = 'sudocmdgroup_mod'; Id = 'SudoCommandGroupNotCreated' }
        @{ Step = 'SudoRule'; Refused = 'sudorule_mod' }
        @{ Step = 'User'; Refused = 'user_mod' }
        @{ Step = 'User'; Refused = 'stageuser_mod' }
    )
}

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'RealmAnswer', 'RealmHolds', 'RealmRefuse', 'RealmRefused', 'RealmRun', 'RealmWrite'
        )
    }
}

Describe 'A write that the realm refused' -Tag 'Unit', 'Safety' {
    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection {
                @{
                    BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'
                    SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com'; Realm = 'IPA.EXAMPLE.COM'
                }
            }
            Mock New-FreeIPACertificateRequest { 'a request' }
            # Every write, with what it was for.
            $script:RealmWrite = [System.Collections.Generic.List[object]]::new()
            # The pattern of the request to refuse, once. '*' is the first write, whichever that is.
            $script:RealmRefuse = $null
            $script:RealmRefused = $false
            # The writes of an earlier run, for a realm that holds what it made.
            $script:RealmHolds = @()
            $script:RealmAnswer = {
                param($Name, $Argument)
                $isRead = $Name -match '_(find|show|is_enabled)$'
                if (-not $isRead) {
                    $script:RealmWrite.Add([PSCustomObject]@{ Name = $Name; For = [string]@($Argument)[0] })
                }
                if ($script:RealmRefuse -and -not $script:RealmRefused -and $Name -like $script:RealmRefuse -and
                    (-not $isRead -or $script:RealmRefuse -ne '*')) {
                    $script:RealmRefused = $true
                    throw 'The realm refused it.'
                }
                if ($Name -eq 'dns_is_enabled') { return [PSCustomObject]@{ result = $true } }
                if ($Name -eq 'group_show') {
                    return [PSCustomObject]@{ result = [PSCustomObject]@{ gidnumber = @('737200042') } }
                }
                if ($Name -eq 'user_show') {
                    return [PSCustomObject]@{ result = [PSCustomObject]@{ mail = @('someone@example.com') } }
                }
                if ($Name -eq 'dnszone_show' -and $script:RealmHolds.Count -gt 0) {
                    $contact = (Get-FreeIPASeedZone).Contact
                    return [PSCustomObject]@{ result = [PSCustomObject]@{ idnssoarname = $contact } }
                }
                if ($isRead) {
                    if ($script:RealmHolds.Count -eq 0 -or $Name -like '*_find') { return }
                    return [PSCustomObject]@{ result = [PSCustomObject]@{ cn = 'there' } }
                }
                [PSCustomObject]@{
                    completed = 1
                    failed = $null
                    result = [PSCustomObject]@{
                        serial_number = [string]$script:RealmWrite.Count; subject = 'CN=x'; valid_not_after = $null
                    }
                }
            }
            Mock Invoke-FreeIPARequest { & $script:RealmAnswer $Method $Arguments }
            Mock Set-FreeIPAPassword { $null = & $script:RealmAnswer 'Set-FreeIPAPassword' $Username }
            Mock Invoke-FreeIPABatch {
                foreach ($sent in @($Command)) {
                    $answer = $null
                    $problem = $null
                    try {
                        $answer = & $script:RealmAnswer $sent.Method $sent.Arguments
                    } catch {
                        $problem = $_.Exception.Message
                    }
                    [PSCustomObject]@{
                        Command = $sent
                        Success = $null -eq $problem
                        Ignored = $sent.Method -like '*_show' -and $null -eq $answer
                        Result = $answer
                        ErrorName = $null
                        ErrorMessage = $problem
                    }
                }
            }
            Mock Get-FreeIPASeededObject {
                if ($Type -eq 'DnsZones') { return [PSCustomObject]@{ zonekind = 'Forward' } }
                if ($Type -eq 'PreservedUsers') { return }
                $made = @($script:RealmHolds | Where-Object {
                        $_.Name -like '*_add' -and ($_.Name -eq 'stageuser_add') -eq ($Type -eq 'StagedUsers')
                    })
                # One step asks for two types, and has to find each object under its own.
                $ofType = @{ RadiusProxies = 'radiusproxy_add'; IdentityProviders = 'idp_add' }
                if ($ofType.ContainsKey($Type)) {
                    $made = @($made | Where-Object -Property Name -EQ -Value $ofType[$Type])
                }
                # Under each name that a type has for it. The steps look only for their own.
                foreach ($entry in $made) {
                    foreach ($kind in 'group', 'hostgroup') {
                        [PSCustomObject]@{
                            cn = $entry.For; uid = $entry.For; fqdn = $entry.For; sudocmd = $entry.For
                            ipatokenuniqueid = $entry.For; krbcanonicalname = $entry.For
                            krbprincipalname = $entry.For; automembertype = $kind
                        }
                    }
                }
                # The rebuild of the automember step needs somebody to rebuild.
                if ($script:RealmHolds.Count -eq 0 -and $script:RealmRun.Step -eq 'New-FreeIPAAutomemberRule' -and
                    $Type -in 'Users', 'Hosts') {
                    [PSCustomObject]@{ uid = 'awhitfield'; fqdn = 'web01.example.com' }
                }
            }
            # Runs the step as its caller would, and gives what the caller received, in that order.
            $script:RealmRun = @{ Step = $null }
            function script:Invoke-RealmStep {
                param($Step, $Preference)
                $script:RealmRun.Step = $Step
                $script:RealmWrite.Clear()
                $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
                # The people by hand hold each lifecycle. Three hundred more show nothing else.
                $hasTier = (Get-Command -Name $Step).Parameters.ContainsKey('Tier')
                if ($hasTier) { $runArgs.Tier = 'Core' }
                if ($Step -eq 'New-FreeIPAUser') {
                    $runArgs.AccountPassword = [System.Security.SecureString]::new()
                    foreach ($character in 'lab'.ToCharArray()) { $runArgs.AccountPassword.AppendChar($character) }
                }
                $script:RealmRun.Ended = $false
                try {
                    & $Step @runArgs -ErrorAction $Preference 2>&1
                } catch {
                    $script:RealmRun.Ended = $true
                    $_
                }
            }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { Remove-Item -LiteralPath 'function:script:Invoke-RealmStep' }
    }

    It 'costs <Step> only the object it was for, and is written after the result, under <Preference>' -ForEach (
        $script:StepCases
    ) {
        InModuleScope TestEnvironment -Parameters @{ Step = $Step; Preference = $Preference } {
            param($Step, $Preference)
            $whole = Invoke-RealmStep -Step $Step -Preference Stop
            $whole.Errors | Should-BeCollection -Count 0

            $script:RealmRefuse = '*'
            $received = @(Invoke-RealmStep -Step $Step -Preference $Preference)

            $script:RealmRun.Ended | Should-Be ($Preference -eq 'Stop')
            $received | Should-BeCollection -Count 2
            $result = $received[0]
            $result.Errors[0] | Should-BeLikeString 'Failed to * The realm refused it.'
            # The others say that what they belong to is not there, as a warning.
            @($result.Errors | Select-Object -Skip 1 | Where-Object { $_ -notlike '*does not exist*' }) |
                Should-BeCollection @()

            $received[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            "$($received[1])" | Should-Be $result.Errors[0]
            $received[1].FullyQualifiedErrorId | Should-BeLikeString "FreeIPA*Not*ed,$Step"
            $received[1].TargetObject | Should-NotBeNull

            # One object is missing and the rest are there. The first write of these makes something that the
            # objects of the result refer to.
            $script:RealmWrite.Count | Should-BeGreaterThan 1
            $lost = 1
            if ($Step -match '(Automount|HbacRule|Role|SudoRule)$') { $lost = 0 }
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            @(& $made $result).Count | Should-Be (@(& $made $whole).Count - $lost)
        }
    }

    It 'gives FreeIPA<Id> when <Step> is refused <Refused>, after the result, under <Preference>' -ForEach (
        $script:LaterCases
    ) {
        $case = @{
            Step = "New-FreeIPA$Step"; Refused = $Refused; Lost = $Lost; Skipped = $Skipped
            Id = "FreeIPA$Id"; Said = $Said; Preference = $Preference
        }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Refused, $Lost, $Skipped, $Id, $Said, $Preference)
            $whole = Invoke-RealmStep -Step $Step -Preference Stop
            $wholeWrites = $script:RealmWrite.Count

            $script:RealmRefuse = $Refused
            $received = @(Invoke-RealmStep -Step $Step -Preference $Preference)

            $script:RealmRun.Ended | Should-Be ($Preference -eq 'Stop')
            $received | Should-BeCollection -Count 2
            $result = $received[0]
            $result.Errors | Should-BeCollection -Count 1
            $result.Errors[0] | Should-BeLikeString $Said
            $result.Errors[0] | Should-BeLikeString '*The realm refused it.*'
            $received[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
            "$($received[1])" | Should-Be $result.Errors[0]

            # An object that stands is in the result, and nothing but what was refused is left out of the rest.
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            @(& $made $result).Count | Should-Be (@(& $made $whole).Count - $Lost)
            # The refused group_show costs a user with every request about them.
            if ($Refused -ne 'group_show') { $script:RealmWrite.Count | Should-Be ($wholeWrites - $Skipped) }
        }
    }

    It 'says that <Step> could not update what exists when <Refused> is refused' -ForEach $script:UpdateCases {
        $expectedId = "FreeIPA${Step}NotCreated"
        if ($_.ContainsKey('Id')) { $expectedId = "FreeIPA$($_.Id)" }
        $expectedText = 'Failed to update *: The realm refused it.'
        if ($_.ContainsKey('Said')) { $expectedText = $_.Said }
        $case = @{ Step = "New-FreeIPA$Step"; Refused = $Refused; Id = $expectedId; Said = $expectedText }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Refused, $Id, $Said)
            $null = Invoke-RealmStep -Step $Step -Preference Stop
            $script:RealmHolds = @($script:RealmWrite)

            $script:RealmRefuse = $Refused
            $received = @(Invoke-RealmStep -Step $Step -Preference Continue)

            # Nothing is made a second time.
            @($script:RealmWrite |
                    Where-Object { $_.Name -in $script:RealmHolds.Name -and $_.Name -like '*_add' }) |
                Should-BeCollection @()
            $received | Should-BeCollection -Count 2
            $received[0].Errors | Should-BeCollection -Count 1
            $received[0].Errors[0] | Should-BeLikeString $Said
            $received[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
        }
    }

    It 'counts an override that exists when <Refused> is refused, and names the one that it updated' -ForEach @(
        @{ Refused = 'idoverrideuser_mod' }
        @{ Refused = 'idoverridegroup_mod' }
    ) {
        InModuleScope TestEnvironment -Parameters @{ Refused = $Refused } {
            param($Refused)
            $first = Invoke-RealmStep -Step 'New-FreeIPAIdView' -Preference Stop
            $script:RealmHolds = @($script:RealmWrite)

            $script:RealmRefuse = $Refused
            $result = @(Invoke-RealmStep -Step 'New-FreeIPAIdView' -Preference Continue)[0]

            $result.Views.Overrides | Should-BeCollection @($first.Views.Overrides)
            $result.OverridesUpdated | Should-Be ($first.OverridesCreated - 1)
        }
    }

    It 'sends the certificate mapping data of a user again on the next run' {
        InModuleScope TestEnvironment {
            $script:RealmRefuse = 'user_add_certmapdata'
            $first = @(Invoke-RealmStep -Step 'New-FreeIPAUser' -Preference Continue)[0]
            $sent = @($script:RealmWrite | Where-Object -Property Name -EQ -Value 'user_add_certmapdata')
            $script:RealmHolds = @($script:RealmWrite)

            $second = @(Invoke-RealmStep -Step 'New-FreeIPAUser' -Preference Continue)

            $first.Errors | Should-BeCollection -Count 1
            $second | Should-BeCollection -Count 1
            $second[0].CreatedUsers | Should-Be 0
            @($script:RealmWrite | Where-Object -Property Name -EQ -Value 'user_add_certmapdata').For |
                Should-Be $sent[0].For
            # The listing of the users does not show the data, so the realm is the one to say that it is there.
            Should-Invoke Invoke-FreeIPABatch -Times 2 -Exactly -ParameterFilter {
                @($Command | Where-Object {
                        $_.Method -eq 'user_add_certmapdata' -and
                        $_.IgnoreError -contains 'AlreadyContainsValueError'
                    }).Count -gt 0
            }
        }
    }

    It 'does not say whether a rule of <Step> is enabled when the realm refused to disable it' -ForEach @(
        @{ Step = 'CaAcl'; Noun = 'caacl' }
        @{ Step = 'CertMapRule'; Noun = 'certmaprule' }
        @{ Step = 'HbacRule'; Noun = 'hbacrule' }
        @{ Step = 'SelinuxUserMap'; Noun = 'selinuxusermap' }
        @{ Step = 'SudoRule'; Noun = 'sudorule' }
    ) {
        # It is in force, and the row that the result once repeated says that it is not.
        InModuleScope TestEnvironment -Parameters @{ Step = "New-FreeIPA$Step"; Noun = $Noun } {
            param($Step, $Noun)
            $script:RealmRefuse = "${Noun}_disable"
            $result = @(Invoke-RealmStep -Step $Step -Preference Continue)[0]

            $rules = @($result.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value
            $name = @($script:RealmWrite | Where-Object -Property Name -EQ -Value "${Noun}_disable")[0].For
            $refused = @($rules | Where-Object -Property Name -EQ -Value $name)
            $refused | Should-BeCollection -Count 1
            $refused[0].Enabled | Should-BeNull
            # An empty answer is $null to a test and {} to ConvertTo-Json on Windows PowerShell 5.1.
            $refused[0] | ConvertTo-Json -Compress | Should-BeLikeString '*"Enabled":null*'
            @($rules | Where-Object { $_.Name -ne $name -and $null -eq $_.Enabled }) | Should-BeCollection @()
        }
    }

    It 'gives a certificate that could not be revoked with its serial number, as a valid one' {
        InModuleScope TestEnvironment {
            $script:RealmRefuse = 'cert_revoke'
            $result = @(Invoke-RealmStep -Step 'New-FreeIPACertificate' -Preference Continue)[0]

            $serial = @($script:RealmWrite | Where-Object -Property Name -EQ -Value 'cert_revoke')[0].For
            $certificate = @($result.Certificates | Where-Object -Property Serial -EQ -Value $serial)
            $certificate | Should-BeCollection -Count 1
            $certificate[0].State | Should-Be 'Valid'
            $result.Errors[0] | Should-BeLikeString "*with serial number $serial,*"
            $result.Issued | Should-Be $result.Certificates.Count
            $result.Revoked | Should-Be @($result.Certificates | Where-Object { $_.State -eq 'Revoked' }).Count
        }
    }

    It 'leaves out of <Property> of <Step> what the realm refused, and names it with <Refused>' -ForEach @(
        @{ Step = 'AutomemberRule'; Property = 'Conditions'; Refused = 'automember_add_condition'; Whole = 1 }
        @{ Step = 'IdView'; Property = 'Overrides'; Refused = 'idoverrideuser_add'; Whole = 3 }
        @{ Step = 'Role'; Property = 'Privileges'; Refused = 'role_add_privilege'; Whole = 2 }
    ) {
        $case = @{ Step = "New-FreeIPA$Step"; Property = $Property; Refused = $Refused; Whole = $Whole }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Property, $Refused, $Whole)
            $read = {
                param($of, $name)
                $objects = @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value
                $value = $objects[0].$name
                if ($value -is [int]) { $value } else { @($value).Count }
            }
            & $read (Invoke-RealmStep -Step $Step -Preference Stop) $Property | Should-Be $Whole

            $script:RealmRefuse = $Refused
            $result = @(Invoke-RealmStep -Step $Step -Preference Continue)[0]

            # The one request held both privileges, and each of the others one thing.
            $left = if ($Step -eq 'New-FreeIPARole') { 0 } else { $Whole - 1 }
            & $read $result $Property | Should-Be $left
        }
    }

    It 'takes a condition that the realm answers with <Answer> for one the rule <Has>' -ForEach @(
        @{ Answer = 'attribute is not allowed'; Has = 'lacks'; Kept = 0; Said = 1 }
        @{ Answer = 'already exists in the rule'; Has = 'has'; Kept = 1; Said = 0 }
    ) {
        InModuleScope TestEnvironment -Parameters @{ Answer = $Answer; Kept = $Kept; Said = $Said } {
            param($Answer, $Kept, $Said)
            $script:RealmRun.Answer = $Answer
            # The request worked as a whole, and its answer holds the refusal.
            Mock Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'automember_add_condition' } -MockWith {
                $failed = '{"failed_automember": {"automemberinclusiveregex": [["x", "' +
                $script:RealmRun.Answer + '"]]}}'
                ('{"completed": 0, "failed": ' + $failed + '}') | ConvertFrom-Json
            }
            $runArgs = @{ Target = 'contractors'; PassThru = $true; Confirm = $false; ErrorAction = 'Continue' }

            $received = @(New-FreeIPAAutomemberRule @runArgs 2>&1)

            $received | Should-BeCollection -Count (1 + $Said)
            $received[0].Errors | Should-BeCollection -Count $Said
            $received[0].Rules | Should-BeCollection -Count 1
            $conditions = $received[0].Rules[0].Conditions
            @($conditions).Count | Should-Be $Kept
            if ($Said -gt 0) {
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'FreeIPAAutomemberConditionNotAdded,*'
            }
        }
    }
}
