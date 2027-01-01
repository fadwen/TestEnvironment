#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The small helpers every step leans on. The seed marker is where one prefix becomes the
    lower-case name FreeIPA accepts and the tag its userclass carries, and a step that spelled
    either differently would seed objects teardown cannot find. The name resolver is the one
    place a seed key becomes a realm name, including the builtin: escape that lets a row name
    a stock object without the seed ever creating one. The date helpers read the
    {"__datetime__"} shape FreeIPA answers with and write the generalized time it accepts.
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
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'AddedManager', 'Answer', 'Asked', 'Kept', 'MemberMethod', 'RealImport', 'Sent'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


# Exception to TST-01: this suite tests the small FreeIPA helper files together, one Describe for
# each, so no one file name fits it.
Describe 'Get-FreeIPASeedMarker and Get-FreeIPAServiceAccountName' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'derives the lower-case name prefix, the tag, the marker and the class attribute from one prefix' {
            InModuleScope TestEnvironment {
                $marker = Get-FreeIPASeedMarker -Connection @{ Prefix = 'ZZ-TEST-' }
                $marker.Prefix | Should-Be 'ZZ-TEST-'
                $marker.NamePrefix | Should-Be 'zz-test-'
                $marker.Tag | Should-Be 'ZZ-TEST-seed'
                $marker.Marker | Should-Be '[ZZ-TEST-seed]'
                $marker.Attribute | Should-Be 'userclass'
                Get-FreeIPAServiceAccountName -Marker $marker | Should-Be 'zz-test-automation'
            }
        }

        It 'follows a non-default prefix everywhere' {
            InModuleScope TestEnvironment {
                $marker = Get-FreeIPASeedMarker -Connection @{ Prefix = 'LAB_' }
                $marker.NamePrefix | Should-Be 'lab_'
                $marker.Tag | Should-Be 'LAB_seed'
                Get-FreeIPAServiceAccountName -Marker $marker | Should-Be 'lab_automation'
            }
        }
    }
}

Describe 'Resolve-FreeIPASeedName' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:FreeIPAConnection = @{ Prefix = 'ZZ-TEST-'; Domain = 'ipa.example.com' }
        }
    }

    Context 'Core Functionality' {

        It 'prefixes a key, qualifies a host with the realm domain, and passes a command path through' {
            InModuleScope TestEnvironment {
                Resolve-FreeIPASeedName -Key 'All-Staff' | Should-Be 'zz-test-all-staff'
                Resolve-FreeIPASeedName -Key 'web01' -Kind Host | Should-Be 'zz-test-web01.zz-test-lab.ipa.example.com'
                Resolve-FreeIPASeedName -Key '/usr/bin/vim' -Kind Command | Should-Be '/usr/bin/vim'
                Resolve-FreeIPASeedName -Key '/usr/bin/vim' | Should-Be '/usr/bin/vim'
                Resolve-FreeIPASeedName -Key '' | Should-Be ''
            }
        }

        It 'returns a stock object''s own name for a builtin: reference, never prefixed' {
            InModuleScope TestEnvironment {
                Resolve-FreeIPASeedName -Key 'builtin:sshd' | Should-Be 'sshd'
                Resolve-FreeIPASeedName -Key 'builtin:Password Policy Readers' | Should-Be 'Password Policy Readers'
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to qualify a host when the connection has no domain' {
            InModuleScope TestEnvironment {
                { Resolve-FreeIPASeedName -Key 'web01' -Kind Host -Connection @{ Prefix = 'ZZ-TEST-'; Domain = '' } } | Should-Throw -ExceptionMessage '*no domain*'
            }
        }
    }
}

Describe 'ConvertFrom-FreeIPADateTime and ConvertTo-FreeIPADateTime' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'reads the object, the bare string and a list of one, all as UTC' {
            InModuleScope TestEnvironment {
                $expected = [DateTimeOffset]::new(2026, 12, 10, 2, 47, 34, [TimeSpan]::Zero)
                (ConvertFrom-FreeIPADateTime -Value ([PSCustomObject]@{ __datetime__ = '20261210024734Z' })) | Should-Be $expected
                (ConvertFrom-FreeIPADateTime -Value '20261210024734Z') | Should-Be $expected
                (ConvertFrom-FreeIPADateTime -Value @([PSCustomObject]@{ __datetime__ = '20261210024734Z' })) | Should-Be $expected
                (ConvertFrom-FreeIPADateTime -Value $null) | Should-BeNull
                (ConvertFrom-FreeIPADateTime -Value @()) | Should-BeNull
                (ConvertFrom-FreeIPADateTime -Value 'not a date') | Should-BeNull
            }
        }

        It 'writes generalized time in UTC whatever offset it was given' {
            InModuleScope TestEnvironment {
                ConvertTo-FreeIPADateTime -Value ([DateTimeOffset]::new(2026, 8, 27, 14, 0, 0, [TimeSpan]::FromHours(2))) | Should-Be '20260827120000Z'
            }
        }

        It 'round-trips' {
            InModuleScope TestEnvironment {
                $ticks = [DateTime]::UtcNow.Ticks
                $now = [DateTimeOffset]::new($ticks - ($ticks % [TimeSpan]::TicksPerSecond), [TimeSpan]::Zero)
                (ConvertFrom-FreeIPADateTime -Value (ConvertTo-FreeIPADateTime -Value $now)).UtcTicks | Should-Be $now.UtcTicks
            }
        }
    }
}

Describe 'Get-FreeIPAMemberFailure' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'flattens the failed tree into kind, name and reason, and is empty when nothing failed' {
            InModuleScope TestEnvironment {
                $outcome = '{"completed": 1, "failed": {"member": {"user": [["jnino", "This entry is already a member"]], "group": []}}}' | ConvertFrom-Json
                Get-FreeIPAMemberFailure -Outcome $outcome | Should-BeCollection @('user jnino: This entry is already a member')
                @(Get-FreeIPAMemberFailure -Outcome ('{"completed": 2, "failed": {"member": {"user": []}}}' | ConvertFrom-Json)) | Should-BeCollection -Count 0
                @(Get-FreeIPAMemberFailure -Outcome $null) | Should-BeCollection -Count 0
            }
        }
    }
}

Describe 'Test-FreeIPAPrerequisite' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'names every seed file a step actually reads' {
            InModuleScope TestEnvironment {
                # Derived from the source, so a step added with a new file cannot pass the check
                # and fail halfway through a seed.
                $root = $script:TestEnvironmentProvider['FreeIPA'].Root
                $referenced = @(Get-ChildItem -Path (Join-Path -Path $root -ChildPath 'Public'), (Join-Path -Path $root -ChildPath 'Private') -Filter *.ps1 |
                        Where-Object { $_.Name -ne 'Test-FreeIPAPrerequisite.ps1' } |
                        ForEach-Object { [regex]::Matches((Get-Content -LiteralPath $_.FullName -Raw), "'(FreeIPA[A-Za-z]+\.csv)'") | ForEach-Object { $_.Groups[1].Value } } |
                        Sort-Object -Unique)
                $referenced.Count | Should-BeGreaterThan 0

                $listed = @([regex]::Matches((Get-Content -LiteralPath (Join-Path -Path $root -ChildPath 'Private\Test-FreeIPAPrerequisite.ps1') -Raw), "'(FreeIPA[A-Za-z]+\.csv)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
                $listed | Should-BeCollection $referenced
            }
        }

        It 'fails without a connection and passes with one and every file present' {
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection = $null
                (Test-FreeIPAPrerequisite -CheckDataFiles -ErrorAction SilentlyContinue) | Should-BeFalse
                $script:FreeIPAConnection = @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-' }
                (Test-FreeIPAPrerequisite -CheckDataFiles) | Should-BeTrue
                $script:FreeIPAConnection = $null
            }
        }
    }
}

Describe 'The steps that fill groups' -Tag 'Unit', 'Public' {

    BeforeDiscovery {
        # Each loop that adds members through Add-FreeIPAMember and gives it the words that stand before
        # what the realm answered. Count is the tally the loop keeps. Extra gives a second object the
        # value that brings it into the loop, where the seed data has only one.
        $script:MemberStep = @(
            @{
                Step = 'New-FreeIPAGroup'
                Arguments = @{ GroupName = 'all-staff', 'dept-engineering' }
                Method = 'group_add_member'
                Count = 'NestingsApplied'
                Refused = 'Could not nest under ''zz-test-*'': '
                Failed = 'Failed to nest under ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAGroup'
                Arguments = @{ GroupName = 'contractors', 'lab-admins' }
                Method = 'group_add_member_manager'
                Count = 'ManagersApplied'
                Extra = @{ Name = 'all-staff'; Column = 'ManagerGroups'; Value = 'lab-admins' }
                Refused = 'Could not add member managers to group ''zz-test-*'': '
                Failed = 'Failed to add member managers to group ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAHostgroup'
                Arguments = @{ HostgroupName = 'all-servers', 'web-servers' }
                Method = 'hostgroup_add_member'
                Count = 'NestingsApplied'
                Refused = 'Could not nest under ''zz-test-*'': '
                Failed = 'Failed to nest under ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAHostgroup'
                Arguments = @{ HostgroupName = 'all-servers', 'web-servers' }
                Method = 'hostgroup_add_member_manager'
                Count = 'ManagersApplied'
                Refused = 'Could not add member managers to host group ''zz-test-*'': '
                Failed = 'Failed to add member managers to host group ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAHost'
                Arguments = @{ HostName = 'web01' }
                Method = 'hostgroup_add_member'
                Count = 'MembershipsApplied'
                Refused = 'Could not add members to host group ''zz-test-*'': '
                Failed = 'Failed to add members to host group ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAHost'
                Arguments = @{ HostName = 'db01', 'web01' }
                Method = 'host_add_managedby'
                Extra = @{ Name = 'bastion01'; Column = 'ManagedBy'; Value = 'web01' }
                Refused = 'Could not set the manager of ''zz-test-*'': '
                Failed = 'Failed to set the manager of ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAUser'
                Arguments = @{ UserName = 'awhitfield' }
                Method = 'group_add_member'
                Count = 'MembershipsApplied'
                Refused = 'Could not add members to group ''zz-test-*'': '
                Failed = 'Failed to add members to group ''zz-test-*'': '
            }
            @{
                Step = 'New-FreeIPAUser'
                Arguments = @{ UserName = 'awhitfield' }
                Method = 'group_add_member_manager'
                Count = 'ManagersApplied'
                Refused = 'Could not add member managers to group ''zz-test-*'': '
                Failed = 'Failed to add member managers to group ''zz-test-*'': '
            }
        )
    }

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection {
                @{
                    BaseUrl = 'https://ipa.example.com'
                    Prefix = 'ZZ-TEST-'
                    SeedTag = 'ZZ-TEST-seed'
                    SeedMarker = '[ZZ-TEST-seed]'
                    Domain = 'ipa.example.com'
                }
            }
            Mock Get-FreeIPASeededObject { @() }
            # The hosts step gives a host its address only where the seed has its zone.
            Mock Get-FreeIPASeededObject -ParameterFilter { $Type -eq 'DnsZones' } {
                [PSCustomObject]@{ zonekind = 'Forward' }
            }
            Mock Set-FreeIPAPassword { }
            Mock Invoke-FreeIPABatch {
                foreach ($sent in @($Command)) {
                    [PSCustomObject]@{
                        Command = $sent
                        Success = $true
                        Ignored = $false
                        Result = [PSCustomObject]@{ result = [PSCustomObject]@{ } }
                        ErrorName = $null
                        ErrorMessage = $null
                    }
                }
            }
            $script:Sent = 0
            $script:Answer = $null
            Mock Invoke-FreeIPARequest {
                if ($Method -eq $script:MemberMethod) {
                    $script:Sent++
                    if ($script:Answer -eq 'throw') { throw 'The realm did not answer.' }
                    $failed = '{"member": {"any": [["someone", "' + $script:Answer + '"]]}}'
                    return ('{"completed": 2, "failed": ' + $failed + '}') | ConvertFrom-Json
                }
                if ($Method -like '*_add_member*' -or $Method -eq 'host_add_managedby') {
                    return [PSCustomObject]@{ completed = 1; failed = $null }
                }
                [PSCustomObject]@{ result = [PSCustomObject]@{ gidnumber = @('737200042') } }
            }
        }
    }

    It 'records <Method> in <Step> once for each call when the realm answers <Answer>' -ForEach @(
        foreach ($memberStep in $script:MemberStep) {
            $memberStep + @{ Answer = 'This entry is already a member'; Expected = $null }
            $memberStep + @{
                Answer = 'no such entry'
                Expected = $memberStep.Refused + $memberStep.Method + ' on zz-test-*: *someone: no such entry'
            }
            $memberStep + @{ Answer = 'throw'; Expected = $memberStep.Failed + 'The realm did not answer.' }
        }
    ) {
        $stepCase = @{
            Step = $Step
            Arguments = $Arguments
            Method = $Method
            Answer = $Answer
            Expected = $Expected
        }
        InModuleScope TestEnvironment -Parameters @{ Case = $stepCase } {
            param($Case)
            $script:MemberMethod = $Case.Method
            $script:Answer = $Case.Answer
            $stepArgs = $Case.Arguments

            $output = @(& $Case.Step @stepArgs -PassThru -Confirm:$false -WarningAction SilentlyContinue -ErrorAction Continue 2>&1)

            $script:Sent | Should-BeGreaterThan 0
            $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
            $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
            $result | Should-BeCollection -Count 1
            if ($null -eq $Case.Expected) {
                $errors | Should-BeCollection -Count 0
                @($result[0].Errors) | Should-BeCollection -Count 0
            } else {
                $errors | Should-BeCollection -Count $script:Sent
                $result[0].Errors | Should-BeCollection -Count $script:Sent
                $result[0].Errors | Should-All { $_ -like $Case.Expected }
            }
        }
    }

    It 'ends on the refusal itself when <Method> in <Step> is refused, under Stop' -ForEach $script:MemberStep {
        # The refusal is written after the work, and not as a call that failed.
        $stepCase = @{ Step = $Step; Arguments = $Arguments; Method = $Method; Refused = $Refused }
        InModuleScope TestEnvironment -Parameters @{ Case = $stepCase } {
            param($Case)
            $script:MemberMethod = $Case.Method
            $script:Answer = 'no such entry'
            $stepArgs = $Case.Arguments

            { & $Case.Step @stepArgs -PassThru -Confirm:$false -WarningAction SilentlyContinue -ErrorAction Stop } |
                Should-Throw -ExceptionMessage ($Case.Refused + $Case.Method + '*no such entry')
        }
    }

    It 'does not report the answer before it again when a later <Method> in <Step> fails' -ForEach $script:MemberStep {
        $stepCase = @{
            Step = $Step
            Method = $Method
            Count = $Count
            Extra = $Extra
            Refused = $Refused
            Failed = $Failed
        }
        InModuleScope TestEnvironment -Parameters @{ Case = $stepCase } {
            param($Case)
            $script:MemberMethod = $Case.Method
            $script:AddedManager = $Case.Extra
            if ($script:AddedManager) {
                $script:RealImport = Get-Command -Name Import-Csv -CommandType Cmdlet
                Mock Import-Csv {
                    foreach ($row in @(& $script:RealImport -LiteralPath $LiteralPath -Encoding UTF8)) {
                        if ($row.Name -eq $script:AddedManager.Name) { $row.($script:AddedManager.Column) = $script:AddedManager.Value }
                        $row
                    }
                }
            }
            Mock Invoke-FreeIPARequest -ParameterFilter { $Method -eq $script:MemberMethod } -MockWith {
                $script:Sent++
                if ($script:Sent -gt 1) { throw 'The realm did not answer.' }
                '{"completed": 2, "failed": {"member": {"any": [["someone", "no such entry"]]}}}' | ConvertFrom-Json
            }

            $result = & $Case.Step -PassThru -Confirm:$false -ErrorAction SilentlyContinue

            $script:Sent | Should-BeGreaterThan 1
            $refusals = @($result.Errors | Where-Object { $_ -like ($Case.Refused + '*') })
            $refusals | Should-BeCollection -Count 1
            $failures = @($result.Errors | Where-Object { $_ -like ($Case.Failed + '*') })
            $failures | Should-BeCollection -Count ($script:Sent - 1)
            if ($Case.Count) { $result.($Case.Count) | Should-Be 2 }
        }
    }

    It 'still preserves the users the data describes as preserved when a member manager call fails' {
        InModuleScope TestEnvironment {
            $script:MemberMethod = 'group_add_member_manager'
            $script:Answer = 'throw'

            $result = New-FreeIPAUser -PassThru -Confirm:$false -ErrorAction SilentlyContinue

            $script:Sent | Should-BeGreaterThan 0
            $result.PreservedUsers | Should-BeGreaterThan 0
            Should-Invoke Invoke-FreeIPABatch -Times 1 -Exactly -ParameterFilter {
                @($Command)[0].Method -eq 'user_del' -and @($Command)[0].Options.preserve
            }
        }
    }

    It 'leaves the failures of a membership call to Add-FreeIPAMember' {
        InModuleScope TestEnvironment {
            # A step that reads them itself decides again which are a repeat, and does not learn the
            # next repeat answer the helper does. New-FreeIPAAutomemberRule adds conditions and not
            # members, and has a repeat answer of its own.
            $root = $script:TestEnvironmentProvider['FreeIPA'].Root
            $readers = [System.Collections.Generic.List[string]]::new()
            $holders = [System.Collections.Generic.List[string]]::new()
            foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' -File) {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile(
                    $file.FullName, [ref]$null, [ref]$null)
                $calls = @($ast.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.CommandAst] -and
                            $node.GetCommandName() -eq 'Get-FreeIPAMemberFailure'
                        }, $true))
                if ($calls.Count -gt 0) { $readers.Add($file.Name) }
                # The strings of the source, so neither the quotes nor the operator matter and a
                # comment does not count.
                $texts = @($ast.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                            $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
                        }, $true) | Where-Object { $_.Value -match 'already a member|ID View already applied' })
                if ($texts.Count -gt 0) { $holders.Add($file.Name) }
            }

            @($readers | Sort-Object) -join ',' | Should-Be 'Add-FreeIPAMember.ps1,New-FreeIPAAutomemberRule.ps1'
            $holders -join ',' | Should-Be 'Add-FreeIPAMember.ps1'
        }
    }
}


Describe 'Add-FreeIPAMember' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # What a step gives it beside the request.
            $script:Kept = @{
                Action = 'do it'
                ErrorId = 'NotDone'
                ErrorList = [System.Collections.Generic.List[string]]::new()
                RecordList = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
            }
        }
    }

    Context 'Core Functionality' {

        It 'counts the completed changes and drops a repeat from the errors' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    $refusal = '[["jnino", "This entry is already a member"]]'
                    ('{"completed": 1, "failed": {"member": {"user": ' + $refusal + '}}}') | ConvertFrom-Json
                }
                $connection = @{ BaseUrl = 'https://ipa.example.com' }
                $memberArgs = @{
                    Method = 'group_add_member'
                    Name = 'zz-test-all-staff'
                    Members = @{ user = @('jnino', 'awhitfield') }
                    Connection = $connection
                }
                $added = Add-FreeIPAMember @memberArgs @script:Kept

                $added | Should-HaveType 'FreeIPAMemberResult'
                $added.Completed | Should-Be 1
                $script:Kept.ErrorList | Should-BeCollection -Count 0
                # Already a member is a member.
                $added.Refused.Count | Should-Be 0
            }
        }

        It 'drops an ID view that is already applied, the answer idview_apply gives on a re-run' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    $failed = '{"host": [["zz-test-legacy01.zz-test-lab.example.com", "ID View already applied"]]}'
                    ('{"completed": 0, "failed": {"memberhost": ' + $failed + '}}') | ConvertFrom-Json
                }
                $memberArgs = @{
                    Method = 'idview_apply'
                    Name = 'zz-test-legacy-view'
                    Members = @{ host = @('zz-test-legacy01.zz-test-lab.example.com') }
                    Connection = @{ BaseUrl = 'https://ipa.example.com' }
                }
                $applied = Add-FreeIPAMember @memberArgs @script:Kept

                $applied.Refused.Count | Should-Be 0
                $script:Kept.ErrorList | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'names the method, the target and the reason of a member the realm refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    '{"completed": 0, "failed": {"member": {"user": [["ghost", "no such entry"]]}}}' |
                        ConvertFrom-Json
                }
                $memberArgs = @{
                    Method = 'group_add_member'
                    Name = 'zz-test-all-staff'
                    Members = @{ user = @('ghost') }
                    Connection = @{ BaseUrl = 'https://ipa.example.com' }
                }
                $added = Add-FreeIPAMember @memberArgs @script:Kept

                @($added.Refused) | Should-BeCollection @('ghost')
                $script:Kept.ErrorList | Should-BeCollection -Count 1
                $said = 'Could not do it: group_add_member on zz-test-all-staff: *ghost*no such entry*'
                $script:Kept.ErrorList[0] | Should-BeLikeString $said
                $script:Kept.RecordList | Should-BeCollection -Count 1
                "$($script:Kept.RecordList[0])" | Should-Be $script:Kept.ErrorList[0]
                $script:Kept.RecordList[0].FullyQualifiedErrorId | Should-Be 'NotDone'
                $script:Kept.RecordList[0].TargetObject | Should-Be 'zz-test-all-staff'
            }
        }

        It 'answers a request that failed, with every member refused and one error for them all' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest { throw 'The realm did not answer.' }
                $memberArgs = @{
                    Method = 'netgroup_add_member'
                    Name = 'zz-test-eng-nfs'
                    Members = @{ user = @('jnino', 'awhitfield'); group = @('zz-test-all-staff') }
                    Connection = @{ BaseUrl = 'https://ipa.example.com' }
                }
                $added = Add-FreeIPAMember @memberArgs @script:Kept

                $added.Completed | Should-Be 0
                @($added.Refused | Sort-Object) |
                    Should-BeCollection @('awhitfield', 'jnino', 'zz-test-all-staff')
                $script:Kept.ErrorList | Should-BeCollection @('Failed to do it: The realm did not answer.')
                $script:Kept.RecordList | Should-BeCollection -Count 1
                $script:Kept.RecordList[0].Exception.InnerException.Message | Should-Be 'The realm did not answer.'
            }
        }

        It 'gives the name alone of a refused member, for <Case>' -ForEach @(
            @{ Case = 'a reason with a colon'; Pair = '["web01.example.com", "refused: not now"]' }
            @{ Case = 'no reason'; Pair = '["web01.example.com"]' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Pair = $Pair } {
                param($Pair)
                $script:Answer = '{"completed": 0, "failed": {"member": {"host": [' + $Pair + ']}}}'
                Mock Invoke-FreeIPARequest { $script:Answer | ConvertFrom-Json }
                $memberArgs = @{
                    Method = 'hostgroup_add_member'
                    Name = 'zz-test-all-servers'
                    Members = @{ host = @('web01.example.com') }
                    Connection = @{ BaseUrl = 'https://ipa.example.com' }
                }
                $added = Add-FreeIPAMember @memberArgs @script:Kept

                @($added.Refused) | Should-BeCollection @('web01.example.com')
            }
        }
    }
}

Describe 'Set-FreeIPARuleState' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Kept = @{
                ErrorId = 'NotSet'
                ErrorList = [System.Collections.Generic.List[string]]::new()
                RecordList = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
            }
        }
    }

    Context 'Core Functionality' {
        It 'sends <Sent>, and answers <Expected>, for new=<IsNew> and disabled=<Disable>' -ForEach @(
            @{ IsNew = $true; Disable = $false; Sent = 'nothing'; Expected = $true }
            @{ IsNew = $true; Disable = $true; Sent = 'hbacrule_disable'; Expected = $false }
            @{ IsNew = $false; Disable = $false; Sent = 'hbacrule_enable'; Expected = $true }
            @{ IsNew = $false; Disable = $true; Sent = 'hbacrule_disable'; Expected = $false }
        ) {
            $case = @{ IsNew = $IsNew; Disable = $Disable; Sent = $Sent; Expected = $Expected }
            InModuleScope TestEnvironment -Parameters $case {
                param($IsNew, $Disable, $Sent, $Expected)
                $script:Asked = 'nothing'
                Mock Invoke-FreeIPARequest {
                    $script:Asked = $Method
                    # Another answer taken for a repeat would hide a refusal.
                    $repeat = @{ enable = 'AlreadyActive'; disable = 'AlreadyInactive' }
                    $IgnoreError | Should-Be $repeat[($Method -split '_')[1]]
                }
                $stateArgs = @{
                    Noun = 'hbacrule'; Name = 'zz-test-rule'; What = "HBAC rule 'zz-test-rule'"
                    IsNew = $IsNew; Disable = $Disable; Connection = @{}; Confirm = $false
                }

                $state = Set-FreeIPARuleState @stateArgs @script:Kept

                $state | Should-Be $Expected
                $script:Asked | Should-Be $Sent
                $script:Kept.ErrorList | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {
        It 'answers nothing and keeps one error when the realm refuses to <Verb> the rule' -ForEach @(
            @{ Verb = 'enable'; Disable = $false }
            @{ Verb = 'disable'; Disable = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Verb = $Verb; Disable = $Disable } {
                param($Verb, $Disable)
                Mock Invoke-FreeIPARequest { throw 'The realm refused it.' }
                $stateArgs = @{
                    Noun = 'hbacrule'; Name = 'zz-test-rule'; What = "HBAC rule 'zz-test-rule'"
                    Disable = $Disable; Connection = @{}; Confirm = $false
                }

                $state = Set-FreeIPARuleState @stateArgs @script:Kept

                $state | Should-BeNull
                $said = "HBAC rule 'zz-test-rule' exists, but could not be ${Verb}d: The realm refused it."
                $script:Kept.ErrorList | Should-BeCollection @($said)
                $script:Kept.RecordList | Should-BeCollection -Count 1
                $script:Kept.RecordList[0].FullyQualifiedErrorId | Should-Be 'NotSet'
            }
        }
    }
}

Describe 'Connect-FreeIPASession' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'answers success with no reason, after one form post to the login endpoint' {
            InModuleScope TestEnvironment {
                Mock Send-FreeIPAHttpRequest { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = '' } }
                $connection = @{ BaseUrl = 'https://ipa.example.com'; Username = 'svc'; Password = 'pw' }

                $login = Connect-FreeIPASession -Connection $connection

                $login | Should-HaveType 'FreeIPALoginResult'
                $login.Success | Should-BeTrue
                $login.Reason | Should-BeNull
                Should-Invoke Send-FreeIPAHttpRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/ipa/session/login_password' -and $Accept -eq 'text/plain' -and
                    $Form['user'] -eq 'svc' -and $Form['password'] -eq 'pw'
                }
            }
        }

        It 'answers a refusal with the reason the server gave' {
            InModuleScope TestEnvironment {
                Mock Send-FreeIPAHttpRequest {
                    $headers = @{ 'X-IPA-Rejection-Reason' = 'password-expired' }
                    [PSCustomObject]@{ StatusCode = 401; Headers = $headers; Body = '' }
                }
                $connection = @{ BaseUrl = 'https://ipa.example.com'; Username = 'svc'; Password = 'pw' }

                $refused = Connect-FreeIPASession -Connection $connection

                $refused | Should-HaveType 'FreeIPALoginResult'
                $refused.Success | Should-BeFalse
                $refused.Reason | Should-Be 'password-expired'
            }
        }

        It 'answers a refusal that names no reason as denied' {
            InModuleScope TestEnvironment {
                Mock Send-FreeIPAHttpRequest { [PSCustomObject]@{ StatusCode = 401; Headers = @{}; Body = '' } }
                $connection = @{ BaseUrl = 'https://ipa.example.com'; Username = 'svc'; Password = 'pw' }

                $refused = Connect-FreeIPASession -Connection $connection

                $refused | Should-HaveType 'FreeIPALoginResult'
                $refused.Success | Should-BeFalse
                $refused.Reason | Should-Be 'denied'
            }
        }
    }

    Context 'Error Handling' {

        It 'throws the status and the first line of the body for any other answer' {
            InModuleScope TestEnvironment {
                Mock Send-FreeIPAHttpRequest {
                    $body = "`r`nService Unavailable`r`nThe directory server is down"
                    [PSCustomObject]@{ StatusCode = 503; Headers = @{}; Body = $body }
                }
                $connection = @{ BaseUrl = 'https://ipa.example.com'; Username = 'svc'; Password = 'pw' }

                $expected = 'FreeIPA login at https://ipa.example.com answered HTTP 503: Service Unavailable'
                { Connect-FreeIPASession -Connection $connection } | Should-Throw -ExceptionMessage $expected
            }
        }
    }
}
