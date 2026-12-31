#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Repair re-runs only the seed steps that own what verification found missing, then verifies
    again. What has to hold: nothing runs when everything passes; the steps come from the
    provider's own map plus what it says every repair needs, and everything else is skipped by
    name through the orchestrator's -Skip; -WhatIf names the steps and runs none; an unexpected
    object is reported and left alone; and every provider's map covers every check its verifier
    judges, so a new check cannot appear without saying which step puts it back. That last one
    is read from the verifier's source, so it holds the day a check is added.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent)
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Helpers\CommandAst.ps1')
    # Read from the commands, so a name is resolved the way PowerShell binds it, and a builder or a
    # parameter added later is known without a list here to keep in step.
    $script:CheckBuilder = & (Get-Module -Name TestEnvironment) {
        $builder = @{}
        foreach ($command in Get-Command -Name 'New-TestEnvironment*Check' -CommandType Function) {
            $builder[$command.Name] = $command.Parameters
        }
        $builder
    }

    function Get-TestVerifierCheck {
        <#
        .SYNOPSIS
        Sorts the calls in a verifier's source that build a check by what they build.

        .DESCRIPTION
        Reads every call of a command named New-TestEnvironment*Check in a parsed source, with its
        arguments on the call and in any table it splats, and emits one object for each set of tables the call can
        be given, so a call whose table differs by branch makes one check for each branch, each
        judged on its own. Kind is Count for an observational count (-FoundCount and no
        -ExpectedCount), Unread for one that was not read (-Unread), Judged for every other
        check, with the literal -Name in Name, and
        Unreadable for a check whose arguments or name cannot be read from the source: a splat
        whose table cannot be read, an argument with no parameter name, a name that matches no
        parameter or several, a parameter with no value, a judged check whose -Name is not a
        string constant, or a command of that name that Builder does not hold. A judged check the
        repair map must cover is never left out without saying so.

        Every parameter name, on the call or as a splat key, is resolved against the parameters of
        the command that is called, the way PowerShell binds it: the exact name or an alias, else the one
        parameter it is the start of. A parameter takes a value unless it is a switch.

        .PARAMETER Ast
        The parsed verifier.

        .PARAMETER Path
        The file the source came from, written into each object.

        .PARAMETER Builder
        The commands that build a check, by name, each with its parameters as Get-Command reports
        them.

        .EXAMPLE
        Get-TestVerifierCheck -Ast $ast -Path $file -Builder $script:CheckBuilder

        Emits one object for each check the calls in the file can build.

        .INPUTS
        None.

        .OUTPUTS
        TestEnvironment.Tests.VerifierCheck, with Kind, Name, Location and Reason.
        #>
        [CmdletBinding()]
        [OutputType('TestEnvironment.Tests.VerifierCheck')]
        param(
            [Parameter(Mandatory)]
            [System.Management.Automation.Language.Ast]$Ast,

            [Parameter(Mandatory)]
            [string]$Path,

            [Parameter(Mandatory)]
            [System.Collections.IDictionary]$Builder
        )

        # The full parameter a written name binds to, or a reason it binds to none.
        $resolve = {
            param([string]$Written, [string]$CommandName)
            $comparison = [System.StringComparison]::OrdinalIgnoreCase
            $known = @($Builder[$CommandName].Values)
            $exact = @($known | Where-Object {
                    [string]::Equals($_.Name, $Written, $comparison) -or
                    @($_.Aliases | Where-Object { [string]::Equals($_, $Written, $comparison) }).Count -gt 0
                })
            if ($exact.Count -eq 1) { return $exact[0] }
            $prefixed = @($known | Where-Object {
                    $_.Name.StartsWith($Written, $comparison) -or
                    @($_.Aliases | Where-Object { $_.StartsWith($Written, $comparison) }).Count -gt 0
                })
            if ($prefixed.Count -eq 1) { return $prefixed[0] }
            if ($prefixed.Count -eq 0) { return "-$Written matches no parameter of $CommandName" }
            "-$Written matches several parameters: $(($prefixed.Name | Sort-Object) -join ', ')"
        }

        $calls = $Ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -like 'New-TestEnvironment*Check'
            }, $true)
        foreach ($call in $calls) {
            $location = '{0}:{1}' -f $Path, $call.Extent.StartLineNumber
            $commandName = $call.GetCommandName()
            if (-not $Builder.Contains($commandName)) {
                [PSCustomObject]@{
                    PSTypeName = 'TestEnvironment.Tests.VerifierCheck'
                    Kind = 'Unreadable'
                    Name = $null
                    Location = $location
                    Reason = "$commandName is no command of the module"
                }
                continue
            }
            $arguments = @{}
            $problem = $null

            $elements = @($call.CommandElements)
            for ($index = 1; $index -lt $elements.Count; $index++) {
                $element = $elements[$index]
                if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                    $bound = & $resolve $element.ParameterName $commandName
                    if ($bound -is [string]) {
                        $problem = $bound
                        continue
                    }
                    $value = $element.Argument
                    $takesValue = $bound.ParameterType -ne [System.Management.Automation.SwitchParameter]
                    if ($null -eq $value -and $takesValue) {
                        $next = if ($index + 1 -lt $elements.Count) { $elements[$index + 1] } else { $null }
                        if ($null -eq $next -or $next -is [System.Management.Automation.Language.CommandParameterAst]) {
                            $problem = "-$($element.ParameterName) has no value"
                            continue
                        }
                        $index++
                        $value = $next
                    }
                    $arguments[$bound.Name] = $value
                } elseif ($element -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $element.Splatted) {
                    # Resolved by Get-TestSplatSet below.
                    continue
                } else {
                    $problem = "an argument with no parameter name: $($element.Extent.Text)"
                }
            }

            # A problem on the call itself is every set's; one in a table is that set's alone.
            foreach ($set in @(Get-TestSplatSet -Command $call -Scope $Ast)) {
                $setArguments = $arguments.Clone()
                $reason = $problem
                foreach ($splat in $set.Splats) {
                    if ($null -eq $splat.Table) {
                        $reason = "@$($splat.Name) is splatted, and its table cannot be read"
                        continue
                    }
                    foreach ($pair in $splat.Table.KeyValuePairs) {
                        $value = $pair.Item2
                        $isOneExpression = $value -is [System.Management.Automation.Language.PipelineAst] -and
                            @($value.PipelineElements).Count -eq 1 -and
                            $value.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]
                        if ($isOneExpression) {
                            $value = $value.PipelineElements[0].Expression
                        }
                        $bound = & $resolve $pair.Item1.Extent.Text.Trim('''', '"') $commandName
                        if ($bound -is [string]) {
                            $reason = $bound
                            continue
                        }
                        $setArguments[$bound.Name] = $value
                    }
                }

                $kind = 'Judged'
                $name = $null
                $isCount = $setArguments.ContainsKey('FoundCount') -and
                    -not $setArguments.ContainsKey('ExpectedCount')
                if ($null -ne $reason) {
                    $kind = 'Unreadable'
                } elseif ($isCount) {
                    $kind = 'Count'
                } elseif ($setArguments.ContainsKey('Unread')) {
                    $kind = 'Unread'
                } elseif ($setArguments['Name'] -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    $name = $setArguments['Name'].Value
                } else {
                    $kind = 'Unreadable'
                    $reason = 'a judged check whose -Name is not a string constant'
                }

                [PSCustomObject]@{
                    PSTypeName = 'TestEnvironment.Tests.VerifierCheck'
                    Kind = $kind
                    Name = $name
                    Location = $location
                    Reason = $reason
                }
            }
        }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'EntraRead', 'EntraSteps',
            'FailedName', 'Failing', 'FileName', 'Generated', 'HasResult', 'MissingCheck', 'OwnPassword',
            'Passing', 'Ran', 'Stored', 'Verdicts', 'Verifications'
        )
    }
}

Describe 'Repair-TestEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:ActiveProvider = 'PingOne'
            Mock Write-TestMessage { }
            $script:Verdicts = [System.Collections.Generic.List[object]]::new()
            Mock Test-PingOneEnvironment { $script:Verdicts[0]; if ($script:Verdicts.Count -gt 1) { $script:Verdicts.RemoveAt(0) } }
            Mock New-PingOneEnvironment { [PSCustomObject]@{ PSTypeName = 'PingOneEnvironmentResult'; Skipped = @($Skip) } }
            $script:Failing = [PSCustomObject]@{ Passed = $false; Checks = @(
                    New-TestEnvironmentCheck -Name 'Populations' -Expected 'a' -Found 'a'
                    New-TestEnvironmentCheck -Name 'Users' -Expected 'zz-test-jnino', 'zz-test-mbell' -Found 'zz-test-jnino', 'zz-test-stray'
                    New-TestEnvironmentCheck -Name 'Group memberships' -Expected 'g <- u' -Found @() -MissingOnly
                    New-TestEnvironmentCheck -Name 'Attributes' -FoundCount 5
                )
            }
            $script:Passing = [PSCustomObject]@{ Passed = $true; Checks = @(New-TestEnvironmentCheck -Name 'Users' -Expected 'a' -Found 'a') }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:ActiveProvider = $null }
    }

    Context 'Core Functionality' {

        It 'runs nothing when every check passes' {
            InModuleScope TestEnvironment {
                $script:Verdicts.Add($script:Passing)
                $result = Repair-TestEnvironment
                $result.Repaired | Should-BeTrue
                @($result.StepsRun) | Should-BeCollection -Count 0
                Should-NotInvoke New-PingOneEnvironment
                Should-Invoke Test-PingOneEnvironment -Times 1 -Exactly
            }
        }

        It 're-runs only the steps that own what failed, skipping every other step by name, and verifies again' {
            InModuleScope TestEnvironment {
                $script:Verdicts.Add($script:Failing)
                $script:Verdicts.Add($script:Passing)

                $result = Repair-TestEnvironment -SkipMembership

                # Users and Group memberships both belong to the users step on PingOne; Populations passed.
                @($result.StepsRun) | Should-BeCollection @('Users')
                Should-Invoke New-PingOneEnvironment -Times 1 -Exactly -ParameterFilter { $PassThru -and (@($Skip | Sort-Object) -join ',') -eq 'Applications,Attributes,Groups,Populations,Resources' }
                Should-Invoke Test-PingOneEnvironment -Times 2 -Exactly -ParameterFilter { $Quiet -and $SkipMembership }
                $result.Repaired | Should-BeTrue
                $result.After.Passed | Should-BeTrue
                $result.SeedResult.Skipped | Should-ContainCollection 'Groups'
                # The stray user is reported and left alone.
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Type -eq 'Warning' -and $Message -like 'Users: 1 object(s) the data does not describe are left alone*zz-test-stray*' }
            }
        }

        It 'runs the groups step after the AD <Step> step, because <Reason>' -ForEach @(
            @{ Step = 'Users'; Check = 'Users'; Reason = 'the user belongs in groups' }
            @{ Step = 'ServiceAccounts'; Check = 'Service accounts'; Reason = 'the account belongs in groups' }
            @{ Step = 'Devices'; Check = 'Computers'; Reason = 'the owner of a device belongs in a group' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Step = $Step; Check = $Check } {
                param($Step, $Check)
                $script:ActiveProvider = 'AD'
                $script:MissingCheck = $Check
                $script:Ran = [System.Collections.Generic.List[string]]::new()
                # As the verifier behaves: the account, or the owner of the device, is expected in the
                # group only once the missing object exists, and is in it only once the groups step
                # has run after that.
                Mock Test-ADEnvironment {
                    $exists = $script:Ran.Count -gt 0
                    $expected = @(if ($exists) { 'group <- account' })
                    $found = @(if ($script:Ran -contains 'Groups') { 'group <- account' })
                    $account = @(if ($exists) { 'account' })
                    $checks = @(
                        New-TestEnvironmentCheck -Name $script:MissingCheck -Expected 'account' -Found $account
                        New-TestEnvironmentCheck -Name 'Group memberships' -Expected $expected -Found $found
                    )
                    [PSCustomObject]@{
                        Passed = @($checks | Where-Object { -not $_.Passed }).Count -eq 0
                        Checks = $checks
                    }
                }
                Mock New-ADEnvironment {
                    $known = (Get-Command -Name New-ADEnvironment).Parameters['Skip'].Attributes |
                        Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
                    foreach ($name in $known.ValidValues) {
                        if ($Skip -notcontains $name) { $script:Ran.Add($name) }
                    }
                    [PSCustomObject]@{ PSTypeName = 'ADEnvironmentResult' }
                }

                $result = Repair-TestEnvironment

                @($result.Before.Checks | Where-Object { -not $_.Passed }).Name | Should-Be $Check
                @($result.StepsRun) -join ',' | Should-Be "OUStructure,$Step,Groups"
                $result.Repaired | Should-BeTrue
            }
        }

        It 'runs the password policies step in the same repair as the group a policy applies to' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'AD'
                Mock Test-ADEnvironment {
                    [PSCustomObject]@{
                        Passed = $false
                        Checks = @(
                            New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()
                            New-TestEnvironmentCheck -Name 'Password policy subjects' -Expected 'p <- a' -Found @()
                        )
                    }
                }
                Mock New-ADEnvironment { }

                $result = Repair-TestEnvironment -WhatIf

                @($result.StepsRun) -join ',' | Should-Be 'OUStructure,Groups,PasswordPolicies'
            }
        }

        It 'runs the AD devices step for a lost computer owner, and the groups step after it' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'AD'
                Mock Test-ADEnvironment {
                    [PSCustomObject]@{
                        Passed = $false
                        Checks = @(
                            New-TestEnvironmentCheck -Name 'Users' -Expected 'a' -Found @()
                            New-TestEnvironmentCheck -Name 'Computer owners' -Expected 'c <- a' -Found @()
                        )
                    }
                }
                Mock New-ADEnvironment { }

                $result = Repair-TestEnvironment -WhatIf

                @($result.StepsRun) -join ',' | Should-Be 'OUStructure,Users,Devices,Groups'
            }
        }

        It 'leaves the AD groups step out under -SkipMembership' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'AD'
                Mock Test-ADEnvironment {
                    [PSCustomObject]@{
                        Passed = $false
                        Checks = @(New-TestEnvironmentCheck -Name 'Users' -Expected 'a' -Found @())
                    }
                }
                Mock New-ADEnvironment { }

                $result = Repair-TestEnvironment -SkipMembership -WhatIf

                @($result.StepsRun) -join ',' | Should-Be 'OUStructure,Users'
            }
        }

        It 'runs the guest step for a deleted Entra group, <Case>' -ForEach @(
            @{ Case = 'which adds the guest again'; SkipMembership = $false
                Expected = 'AdministrativeUnits,Groups,GuestUsers,Containment'
            }
            @{ Case = 'but not under -SkipMembership, which reads no memberships'; SkipMembership = $true
                Expected = 'AdministrativeUnits,Groups,Containment'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ SkipMembership = $SkipMembership; Expected = $Expected } {
                param($SkipMembership, $Expected)
                $script:ActiveProvider = 'Entra'
                # As the verifier answers for it: the memberships of the group's guests are missing with it.
                Mock Test-EntraEnvironment {
                    $checks = @(New-TestEnvironmentCheck -Name 'Groups' -Expected 'g' -Found @())
                    if (-not $SkipMembership) {
                        $checks += New-TestEnvironmentCheck -Name 'Guest memberships' -Expected 'g <- a' -Found @()
                    }
                    [PSCustomObject]@{ Passed = $false; Checks = $checks }
                }
                Mock New-EntraEnvironment { }

                $result = Repair-TestEnvironment -SkipMembership:$SkipMembership -WhatIf

                @($result.StepsRun) -join ',' | Should-Be $Expected
            }
        }

        It 'runs the FreeIPA hosts step after the host groups step for a deleted host group, <Case>' -ForEach @(
            @{ Case = 'which fills it again'; SkipMembership = $false; Expected = 'Hostgroups,Hosts' }
            @{ Case = 'but not under -SkipMembership, which reads no memberships'; SkipMembership = $true
                Expected = 'Hostgroups'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ SkipMembership = $SkipMembership; Expected = $Expected } {
                param($SkipMembership, $Expected)
                $script:ActiveProvider = 'FreeIPA'
                # As the verifier answers for it: every host is there, and none is in the host group.
                Mock Test-FreeIPAEnvironment {
                    $checks = @(New-TestEnvironmentCheck -Name 'Hostgroups' -Expected 'g' -Found @())
                    if (-not $SkipMembership) {
                        foreach ($name in 'Hostgroup memberships', 'Hostgroup nesting') {
                            $checks += New-TestEnvironmentCheck -Name $name -Expected 'g <- h' -Found @()
                        }
                    }
                    [PSCustomObject]@{ Passed = $false; Checks = $checks }
                }
                Mock New-FreeIPAEnvironment { }

                $result = Repair-TestEnvironment -SkipMembership:$SkipMembership -WhatIf

                @($result.StepsRun) -join ',' | Should-Be $Expected
            }
        }

        It 'runs the FreeIPA steps that write the managers when <Case>' -ForEach @(
            @{ Case = 'a user who manages a group and a host group was deleted'; Expected = 'Users,Hostgroups'
                Failed = 'Users', 'Group memberships', 'Group manager users', 'Hostgroup managers'
            }
            @{ Case = 'a group that manages both was deleted'; Expected = 'Groups,Users,Hostgroups'
                Failed = 'Groups', 'Group memberships', 'Group manager groups', 'Hostgroup managers'
            }
            @{ Case = 'a group that a user manages was deleted'; Expected = 'Groups,Users'
                Failed = 'Groups', 'Group memberships', 'Group manager users'
            }
            @{ Case = 'a group lost a group that manages it, and nothing else'; Expected = 'Groups'
                Failed = @('Group manager groups')
            }
            @{ Case = 'a group lost a user who manages it, and nothing else'; Expected = 'Users'
                Failed = @('Group manager users')
            }
            @{ Case = 'a host group lost a manager, and nothing else'; Expected = 'Hostgroups'
                Failed = @('Hostgroup managers')
            }
            @{ Case = 'a host lost the host that manages it, and nothing else'; Expected = 'Hosts'
                Failed = @('Host managers')
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Expected = $Expected; Failed = $Failed } {
                param($Expected, $Failed)
                $script:ActiveProvider = 'FreeIPA'
                $script:FailedName = $Failed
                Mock Test-FreeIPAEnvironment {
                    $checks = foreach ($name in $script:FailedName) {
                        New-TestEnvironmentCheck -Name $name -Expected 'one' -Found @()
                    }
                    [PSCustomObject]@{ Passed = $false; Checks = $checks }
                }
                Mock New-FreeIPAEnvironment { }

                $result = Repair-TestEnvironment -WhatIf

                @($result.StepsRun) -join ',' | Should-Be $Expected
            }
        }

        It 'hands the AD seed what it was given for the passwords, and nothing it was not' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = 'AD'
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-value'
                Mock Test-ADEnvironment { $script:Failing }
                Mock New-ADEnvironment { }

                $null = Repair-TestEnvironment
                $repairArgs = @{
                    AccountPassword = $script:OwnPassword
                    ExportPasswordFile = $true
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    VaultPassword = $script:OwnPassword
                }
                $null = Repair-TestEnvironment @repairArgs

                Should-Invoke New-ADEnvironment -Times 2 -Exactly
                Should-Invoke New-ADEnvironment -Times 1 -Exactly -ParameterFilter {
                    $PassThru -and $Skip -and -not $ExportPasswordFile -and -not $UseSecretStore -and
                    -not $VaultName -and $null -eq $VaultPassword -and $null -eq $AccountPassword
                }
                Should-Invoke New-ADEnvironment -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword) -and
                    [object]::ReferenceEquals($AccountPassword, $script:OwnPassword) -and
                    $VaultName -eq 'LabVault' -and $UseSecretStore -and $ExportPasswordFile
                }
            }
        }

        Context 'A directory that shows the repair late' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    $script:ActiveProvider = 'Entra'
                    Mock Start-Sleep { }
                    $script:EntraRead = 0
                    $script:EntraSteps = @(
                        [PSCustomObject]@{ Step = 'Groups'; Status = 'Completed'; ErrorId = @() }
                    )
                    Mock New-EntraEnvironment { [PSCustomObject]@{ Steps = $script:EntraSteps } }
                    Mock Test-EntraEnvironment {
                        $script:EntraRead++
                        $verdict = $script:Verdicts[[Math]::Min($script:EntraRead, $script:Verdicts.Count) - 1]
                        New-TestEnvironmentVerification -Provider 'Entra' -Target 't' -Check $verdict -Quiet
                    }
                }
            }

            It 'is repaired when a later read passes, and skips the memberships that had passed' {
                InModuleScope TestEnvironment {
                    $lost = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()
                    $there = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found 'a'
                    foreach ($check in $lost, $lost, $there) { $script:Verdicts.Add(@($check)) }

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-BeTrue
                    $result.After.Passed | Should-BeTrue
                    Should-Invoke Start-Sleep -Times 1 -Exactly
                    Should-Invoke Test-EntraEnvironment -Times 3 -Exactly
                    Should-Invoke Test-EntraEnvironment -Times 1 -Exactly -ParameterFilter { $SkipMembership }
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq 'Repaired: every check passes.'
                    }
                }
            }

            It 'reads the memberships again when they are what fails' {
                InModuleScope TestEnvironment {
                    $lostArgs = @{ Name = 'Group memberships'; Expected = 'a <- b'; MissingOnly = $true }
                    $lost = New-TestEnvironmentCheck @lostArgs
                    $there = New-TestEnvironmentCheck @lostArgs -Found 'a <- b'
                    foreach ($check in $lost, $lost, $there) { $script:Verdicts.Add(@($check)) }

                    (Repair-TestEnvironment).Repaired | Should-BeTrue

                    Should-Invoke Test-EntraEnvironment -Times 0 -Exactly -ParameterFilter { $SkipMembership }
                }
            }

            It 'judges the memberships of a guest who appears late: <Case>' -ForEach @(
                @{ Case = 'in the group'; Found = 'g <- b', 'g <- c'; IsRepaired = $true; Reads = 3 }
                @{ Case = 'not in the group'; Found = @('g <- b'); IsRepaired = $false; Reads = 6 }
            ) {
                $parameters = @{ Found = $Found; IsRepaired = $IsRepaired; Reads = $Reads }
                InModuleScope TestEnvironment -Parameters $parameters {
                    param($Found, $IsRepaired, $Reads)
                    # The guest check judges the guests who are found, so it passes while one is missing.
                    $early = @(
                        New-TestEnvironmentCheck -Name 'Guests' -FoundCount 3 -ExpectedCount 4
                        New-TestEnvironmentCheck -Name 'Guest memberships' -Expected 'g <- b' -Found 'g <- b'
                    )
                    $lateArgs = @{ Name = 'Guest memberships'; Expected = 'g <- b', 'g <- c'; Found = $Found }
                    $later = @(
                        New-TestEnvironmentCheck -Name 'Guests' -FoundCount 4 -ExpectedCount 4
                        New-TestEnvironmentCheck @lateArgs
                    )
                    foreach ($verdict in $early, $early, $later) { $script:Verdicts.Add($verdict) }

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-Be $IsRepaired
                    $check = $result.After.Checks | Where-Object { $_.Name -eq 'Guest memberships' }
                    $check.Expected | Should-Be 2
                    Should-Invoke Test-EntraEnvironment -Times $Reads -Exactly
                    Should-Invoke Test-EntraEnvironment -Times 0 -Exactly -ParameterFilter { $SkipMembership }
                }
            }

            It 'reads no membership again under -SkipMembership, also when a guest is late' {
                InModuleScope TestEnvironment {
                    foreach ($found in 3, 3, 4) {
                        $check = New-TestEnvironmentCheck -Name 'Guests' -FoundCount $found -ExpectedCount 4
                        $script:Verdicts.Add(@($check))
                    }

                    (Repair-TestEnvironment -SkipMembership).Repaired | Should-BeTrue

                    Should-Invoke Test-EntraEnvironment -Times 3 -Exactly -ExclusiveFilter { $SkipMembership }
                }
            }

            It 'does not call a check repaired that could not be read again, and says so' {
                InModuleScope TestEnvironment {
                    $script:Verdicts.Add(@(
                            New-TestEnvironmentCheck -Name 'Users' -Expected 'u' -Found 'u'
                            New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()
                        ))
                    $script:Verdicts.Add(@(
                            New-TestEnvironmentCheck -Name 'Users' -Expected 'u' -Found 'u'
                            New-TestEnvironmentCheck -Name 'Groups' -Unread
                        ))

                    $result = Repair-TestEnvironment

                    $result.After.Passed | Should-BeTrue
                    $result.Repaired | Should-BeFalse
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq 'Not known to be repaired: Groups could not be read again.'
                    }
                    Should-NotInvoke Start-Sleep
                }
            }

            It 'has nothing to repair for a check that could not be read' {
                InModuleScope TestEnvironment {
                    $script:Verdicts.Add(@(
                            New-TestEnvironmentCheck -Name 'Users' -Expected 'u' -Found 'u'
                            New-TestEnvironmentCheck -Name 'Groups' -Unread
                        ))

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-BeTrue
                    @($result.StepsRun) | Should-BeCollection -Count 0
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq ('Nothing to repair: every check that could be read passed. ' +
                            'Not read: Groups.')
                    }
                }
            }

            It 'is repaired beside a check that was never read, and names that one' {
                InModuleScope TestEnvironment {
                    foreach ($found in @(), 'u') {
                        $script:Verdicts.Add(@(
                                New-TestEnvironmentCheck -Name 'Users' -Expected 'u' -Found $found
                                New-TestEnvironmentCheck -Name 'NamedLocations' -Unread
                            ))
                    }

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-BeTrue
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq ('Repaired: every check that could be read passes. ' +
                            'Not read: NamedLocations.')
                    }
                }
            }

            It 'names what still fails and what could not be read again in one line' {
                InModuleScope TestEnvironment {
                    $lost = New-TestEnvironmentCheck -Name 'Users' -Expected 'u' -Found @()
                    $script:Verdicts.Add(@(
                            $lost
                            New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()
                        ))
                    $script:Verdicts.Add(@($lost, (New-TestEnvironmentCheck -Name 'Groups' -Unread)))

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-BeFalse
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq ('Not repaired: 1 check(s) still fail (Users). ' +
                            'Groups could not be read again.')
                    }
                }
            }

            It 'ends within two minutes of waiting when the check never passes' {
                InModuleScope TestEnvironment {
                    $script:Verdicts.Add(@(New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()))

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-BeFalse
                    @($result.After.Checks[0].Missing) | Should-BeCollection @('a')
                    $delay = $script:EntraRepairStep.LateReadDelay
                    ($delay | Measure-Object -Sum).Sum | Should-BeLessThanOrEqual 120
                    Should-Invoke Start-Sleep -Times $delay.Count -Exactly
                }
            }

            It 'does not wait for <Case>' -ForEach @(
                @{ Case = 'an object the data does not describe'; ErrorId = @()
                    Check = @{ Name = 'Groups'; Expected = 'a'; Found = 'a', 'stray' }
                }
                @{ Case = 'one guest too many'; ErrorId = @()
                    Check = @{ Name = 'Guests'; FoundCount = 5; ExpectedCount = 4 }
                }
                @{ Case = 'a group that Graph refused'; ErrorId = @('EntraGroupNotCreated')
                    Check = @{ Name = 'Groups'; Expected = 'a'; Found = @() }
                }
                @{ Case = 'a guest whose invitation was refused'; ErrorId = @('Other', 'EntraGuestNotCreated')
                    Check = @{ Name = 'Guests'; FoundCount = 3; ExpectedCount = 4 }
                }
                # A missing user or group is also missing from the checks that name it.
                foreach ($name in 'User managers', 'Group memberships', 'Directory extension values') {
                    @{ Case = "the $name of a user after EntraUserNotCreated"; ErrorId = @('EntraUserNotCreated')
                        Check = @{ Name = $name; Compared = 2; Mismatch = 'a: missing' }
                    }
                }
                @{ Case = 'a guest membership Graph refused'; ErrorId = @('EntraGuestMembershipNotAdded')
                    Check = @{ Name = 'Guest memberships'; Compared = 2; Mismatch = 'g <- a' }
                }
                foreach ($name in 'Group memberships', 'Guest memberships', 'Directory extension values') {
                    $ids = 'NotCreated', 'KindNotSupported', 'RuleMissing', 'RuleNotScoped'
                    foreach ($id in $ids | ForEach-Object { "EntraGroup$_" }) {
                        @{ Case = "the $name of a group after $id"; ErrorId = @($id)
                            Check = @{ Name = $name; Compared = 2; Mismatch = 'a: missing' }
                        }
                    }
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ CheckArgs = $Check; ErrorId = $ErrorId } {
                    param($CheckArgs, $ErrorId)
                    $script:EntraSteps[0].ErrorId = $ErrorId
                    $script:Verdicts.Add(@(New-TestEnvironmentCheck @CheckArgs))

                    (Repair-TestEnvironment).Repaired | Should-BeFalse

                    Should-Invoke Start-Sleep -Times 0 -Exactly
                    Should-Invoke Test-EntraEnvironment -Times 2 -Exactly
                }
            }

            It 'waits although the step reported <ErrorId>, which says nothing about the check' -ForEach @(
                @{ ErrorId = 'EntraContainmentFailed' }
                @{ ErrorId = 'EntraGroupMembershipNotAdded' }
                @{ ErrorId = 'EntraUserNotCreated' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ ErrorId = $ErrorId } {
                    param($ErrorId)
                    $script:EntraSteps[0].Status = 'Failed'
                    $script:EntraSteps[0].ErrorId = @($ErrorId)
                    $lost = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()
                    $there = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found 'a'
                    foreach ($check in $lost, $lost, $there) { $script:Verdicts.Add(@($check)) }

                    (Repair-TestEnvironment).Repaired | Should-BeTrue

                    Should-Invoke Start-Sleep -Times 1 -Exactly
                }
            }

            It 'waits for <Name> after <ErrorId>, because the object can be there' -ForEach @(
                # The UPN is held by a user that Graph does not list yet.
                foreach ($name in 'Users', 'User managers', 'Group memberships', 'Directory extension values') {
                    @{ Name = $name; ErrorId = 'EntraUserUpnTaken'; Lost = @{ Expected = 'a'; Found = @() }
                        There = @{ Expected = 'a'; Found = 'a' }
                    }
                }
                @{ Name = 'Guests'; ErrorId = 'EntraGuestLookupFailed'
                    Lost = @{ FoundCount = 3; ExpectedCount = 4 }; There = @{ FoundCount = 4; ExpectedCount = 4 }
                }
                @{ Name = 'Group memberships'; ErrorId = 'EntraGroupUserLookupFailed'
                    Lost = @{ Expected = 'g <- a'; Found = @() }
                    There = @{ Expected = 'g <- a'; Found = 'g <- a' }
                }
                # The step read a listing that did not have the user or the group yet.
                @{ Name = 'Group memberships'; ErrorId = 'EntraGroupMemberNotFound'
                    Lost = @{ Expected = 'g <- a'; Found = @() }
                    There = @{ Expected = 'g <- a'; Found = 'g <- a' }
                }
                $guestId = 'EntraGuestLookupFailed', 'EntraGuestGroupLookupFailed', 'EntraGuestGroupNotFound'
                foreach ($id in $guestId) {
                    @{ Name = 'Guest memberships'; ErrorId = $id; Lost = @{ Expected = 'g <- a'; Found = @() }
                        There = @{ Expected = 'g <- a'; Found = 'g <- a' }
                    }
                }
            ) {
                $parameters = @{ Name = $Name; ErrorId = $ErrorId; Lost = $Lost; There = $There }
                InModuleScope TestEnvironment -Parameters $parameters {
                    param($Name, $ErrorId, $Lost, $There)
                    $script:EntraSteps[0].Status = 'Failed'
                    $script:EntraSteps[0].ErrorId = @($ErrorId)
                    foreach ($answer in $Lost, $Lost, $There) {
                        $script:Verdicts.Add(@(New-TestEnvironmentCheck -Name $Name @answer))
                    }

                    (Repair-TestEnvironment).Repaired | Should-BeTrue

                    Should-Invoke Start-Sleep -Times 1 -Exactly
                }
            }

            It 'stops waiting when the missing object is there and only a stray one is left' {
                InModuleScope TestEnvironment {
                    $lost = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found 'stray'
                    $there = New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found 'a', 'stray'
                    foreach ($check in $lost, $lost, $there) { $script:Verdicts.Add(@($check)) }

                    $result = Repair-TestEnvironment

                    $result.Repaired | Should-BeFalse
                    @($result.After.Checks[0].Missing) | Should-BeCollection -Count 0
                    @($result.After.Checks[0].Unexpected) | Should-BeCollection @('stray')
                    Should-Invoke Start-Sleep -Times 1 -Exactly
                }
            }

            It 'writes the result and then the error of a later read that failed, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $script:Verdicts.Add(@(New-TestEnvironmentCheck -Name 'Groups' -Expected 'a' -Found @()))
                    Mock Test-EntraEnvironment { throw 'The service did not answer.' } -ParameterFilter {
                        $script:EntraRead -eq 2
                    }
                    $received = [System.Collections.Generic.List[object]]::new()
                    try {
                        Repair-TestEnvironment -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                    } catch {
                        $received.Add($_)
                    }

                    $received | Should-BeCollection -Count 2
                    $received[0].Repaired | Should-BeFalse
                    @($received[0].After.Checks[0].Missing) | Should-BeCollection @('a')
                    $received[1].Exception.Message | Should-Be 'The service did not answer.'
                }
            }
        }

        It 'names the steps and runs none of them under -WhatIf' {
            InModuleScope TestEnvironment {
                $script:Verdicts.Add($script:Failing)
                $result = Repair-TestEnvironment -WhatIf
                @($result.StepsRun) | Should-BeCollection @('Users')
                $result.After | Should-BeNull
                $result.Repaired | Should-BeNull
                Should-NotInvoke New-PingOneEnvironment
            }
        }
    }

    Context 'Error Handling' {

        It 'says so when the second verification still fails' {
            InModuleScope TestEnvironment {
                Mock Start-Sleep { }
                $script:Verdicts.Add($script:Failing)
                $script:Verdicts.Add($script:Failing)
                $result = Repair-TestEnvironment
                $result.Repaired | Should-BeFalse
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Type -eq 'Warning' -and $Message -like 'Not repaired: 2 check(s) still fail*' }
                # A provider whose reads are not behind is asked twice and never waited for.
                Should-Invoke Test-PingOneEnvironment -Times 2 -Exactly
                Should-Invoke Start-Sleep -Times 0 -Exactly
            }
        }

        It 'keeps the seed''s result and verifies again when <Case>, under <Preference>' -ForEach @(
            foreach ($preference in 'Stop', 'Continue') {
                @{ Case = 'a step failed'; HasResult = $true; Preference = $preference }
                @{ Case = 'the seed ended without a result'; HasResult = $false; Preference = $preference }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ HasResult = $HasResult; Preference = $Preference } {
                param($HasResult, $Preference)
                $script:HasResult = $HasResult
                # The order of the AD and Entra seeds: the result, then the errors of the steps.
                Mock New-PingOneEnvironment {
                    if ($script:HasResult) { [PSCustomObject]@{ Password = 'only here' } }
                    Write-Error -Message 'The users step failed.' -ErrorId 'StepFailed'
                }
                $script:Verdicts.Add($script:Failing)
                $script:Verdicts.Add($script:Passing)
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    Repair-TestEnvironment -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $results = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $results | Should-BeCollection -Count 1
                $results[0] | Should-HaveType 'TestEnvironmentRepair'
                $results[0].Repaired | Should-BeTrue
                $results[0].After.Passed | Should-BeTrue
                $results[0].SeedResult.Password | Should-Be $(if ($HasResult) { 'only here' })
                Should-Invoke Test-PingOneEnvironment -Times 2 -Exactly
                $errors = @($received | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                if ($Preference -eq 'Stop') {
                    $errors | Should-BeCollection -Count 0
                    $errors = @($caught)
                }
                $errors | Should-BeCollection -Count 1
                $errors[0].Exception.Message | Should-Be 'The users step failed.'
            }
        }

        It 'says where the new password of the users is, or nothing, when the repair <Case>' -ForEach @(
            @{ Case = 'kept it in its result only'; Generated = $true; FileName = $null; Expected = 1 }
            @{ Case = 'wrote it to a file'; Generated = $true; FileName = 'TestAccountPW-1.txt'; Expected = 0 }
            @{ Case = 'generated none'; Generated = $false; FileName = $null; Expected = 0 }
        ) {
            InModuleScope TestEnvironment -Parameters @{
                Generated = $Generated; FileName = $FileName; Expected = $Expected
            } {
                param($Generated, $FileName, $Expected)
                $script:Generated = $Generated
                $script:FileName = $FileName
                Mock New-PingOneEnvironment {
                    $password = if ($script:Generated) { 'stand-in' }
                    $users = [PSCustomObject]@{ GeneratedPassword = $password; PasswordFile = $script:FileName }
                    [PSCustomObject]@{ Operations = @{ Users = @{ Results = $users } } }
                }
                $script:Verdicts.Add($script:Failing)
                $script:Verdicts.Add($script:Passing)

                $null = Repair-TestEnvironment -WarningVariable warnings -WarningAction SilentlyContinue

                @($warnings) | Should-BeCollection -Count $Expected
                if ($Expected) {
                    "$($warnings[0])" | Should-BeLikeString '*SeedResult.Operations.Users.Results.GeneratedPassword*'
                    # The users exist by now, so a second repair with an option changes nothing for them.
                    "$($warnings[0])" | Should-BeLikeString '*or reset it later*only on the repair that creates*'
                }
            }
        }

        It 'counts the service account passwords that are only in the result when <Case>' -ForEach @(
            @{ Case = 'none was stored'; Stored = 0; FileName = $null; Unstored = 2 }
            @{ Case = 'the vault took one'; Stored = 1; FileName = $null; Unstored = 1 }
            @{ Case = 'the vault took both'; Stored = 2; FileName = $null; Unstored = 0 }
            @{ Case = 'they are in a file'; Stored = 0; FileName = 'TestAccountPW-1.txt'; Unstored = 0 }
        ) {
            InModuleScope TestEnvironment -Parameters @{
                Stored = $Stored; FileName = $FileName; Unstored = $Unstored
            } {
                param($Stored, $FileName, $Unstored)
                $script:Stored = $Stored
                $script:FileName = $FileName
                Mock New-PingOneEnvironment {
                    $accounts = [PSCustomObject]@{
                        PasswordData = @('one', 'two')
                        PasswordsStored = $script:Stored
                        PasswordFile = $script:FileName
                    }
                    [PSCustomObject]@{ Operations = @{ ServiceAccounts = @{ Results = $accounts } } }
                }
                $script:Verdicts.Add($script:Failing)
                $script:Verdicts.Add($script:Passing)

                $null = Repair-TestEnvironment -WarningVariable warnings -WarningAction SilentlyContinue

                @($warnings) | Should-BeCollection -Count ([Math]::Min($Unstored, 1))
                if ($Unstored) {
                    $start = "The new passwords of $Unstored service account(s) are "
                    "$($warnings[0])" | Should-BeLikeString "$start*"
                    # The account step's own warning gives the advice, with the condition it needs.
                    "$($warnings[0])" | Should-NotBeLikeString '*-UseSecretStore*'
                }
            }
        }

        It 'refuses <Given> on <Provider> before it verifies or runs anything' -ForEach @(
            @{
                Provider = 'PingOne'; Given = 'ExportPasswordFile'
                Taken = 'It takes no parameter for a password.'
            }
            @{
                Provider = 'Okta'; Given = 'UseSecretStore'
                Taken = 'It takes -AccountPassword, -ExportPasswordFile.'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Provider = $Provider; Given = $Given; Taken = $Taken } {
                param($Provider, $Given, $Taken)
                $script:ActiveProvider = $Provider
                Mock Test-OktaEnvironment { }
                Mock New-OktaEnvironment { }
                $repairArgs = @{ $Given = $true }

                { Repair-TestEnvironment @repairArgs } | Should-Throw -ExceptionMessage (
                    "A repair of the $Provider seed does not take -$Given, so nothing was run. $Taken"
                ) -FullyQualifiedErrorId 'RepairParameterNotApplicable,*'

                Should-NotInvoke "Test-${Provider}Environment"
                Should-NotInvoke "New-${Provider}Environment"
            }
        }

        It 'refuses <Name> without -UseSecretStore before it verifies or runs anything' -ForEach @(
            @{ Name = '-VaultName'; Given = @('VaultName') }
            @{ Name = '-VaultPassword'; Given = @('VaultPassword') }
            @{ Name = '-VaultName and -VaultPassword'; Given = @('VaultName', 'VaultPassword') }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Name = $Name; Given = $Given } {
                param($Name, $Given)
                $script:ActiveProvider = 'AD'
                Mock Test-ADEnvironment { }
                Mock New-ADEnvironment { }
                $repairArgs = @{}
                if ($Given -contains 'VaultName') { $repairArgs['VaultName'] = 'Lab' }
                if ($Given -contains 'VaultPassword') {
                    $repairArgs['VaultPassword'] = [System.Security.SecureString]::new()
                }

                { Repair-TestEnvironment @repairArgs } | Should-Throw -ExceptionMessage (
                    "$Name was given without -UseSecretStore, so no password would go to a vault and nothing " +
                    'was run. Add -UseSecretStore.'
                ) -FullyQualifiedErrorId 'RepairVaultWithoutSecretStore,*'

                Should-NotInvoke Test-ADEnvironment
                Should-NotInvoke New-ADEnvironment
            }
        }

        It 'verifies again and writes its result when the seed throws, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-PingOneEnvironment { throw 'The prerequisites are not met.' }
                $script:Verdicts.Add($script:Failing)
                $script:Verdicts.Add($script:Failing)
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    Repair-TestEnvironment -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                # Under Continue nothing is thrown, so the script that called goes on.
                if ($Preference -eq 'Stop') { $received.Add($caught) } else { $caught | Should-BeNull }
                $received | Should-BeCollection -Count 2
                $received[0] | Should-HaveType 'TestEnvironmentRepair'
                $received[0].SeedResult | Should-BeNull
                $received[0].After.Passed | Should-BeFalse
                $received[0].Repaired | Should-BeFalse
                $received[1].Exception.Message | Should-Be 'The prerequisites are not met.'
                Should-Invoke Test-PingOneEnvironment -Times 2 -Exactly
            }
        }

        It 'loses neither reason when the seed and the second verification both fail, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $script:Verifications = 0
                Mock Test-PingOneEnvironment {
                    $script:Verifications++
                    if ($script:Verifications -eq 1) { return $script:Failing }
                    throw 'The service did not answer.'
                }
                Mock New-PingOneEnvironment {
                    [PSCustomObject]@{ Password = 'only here' }
                    Write-Error -Message 'The users step failed.' -ErrorId 'StepFailed'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    Repair-TestEnvironment -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $results = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $results | Should-BeCollection -Count 1
                $results[0].SeedResult.Password | Should-Be 'only here'
                $results[0].After | Should-BeNull
                $results[0].Repaired | Should-BeFalse
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                    $Type -eq 'Warning' -and $Message -like 'Not known to be repaired*The service did not answer.'
                }
                $errors = @($received | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                if ($Preference -eq 'Stop') {
                    # Only the first can be written: it ends the command.
                    $errors | Should-BeCollection -Count 0
                    $caught.Exception.Message | Should-Be 'The users step failed.'
                } else {
                    $errors | Should-BeCollection -Count 2
                    $errors[0].Exception.Message | Should-Be 'The users step failed.'
                    $errors[1].Exception.Message | Should-Be 'The service did not answer.'
                }
            }
        }

        It 'keeps the seed''s result when the second verification fails to run, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $script:Verifications = 0
                Mock Test-PingOneEnvironment {
                    $script:Verifications++
                    if ($script:Verifications -eq 1) { return $script:Failing }
                    throw 'The service did not answer.'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    Repair-TestEnvironment -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                if ($Preference -eq 'Stop') { $received.Add($caught) }
                $received | Should-BeCollection -Count 2
                $received[0].SeedResult | Should-NotBeNull
                $received[0].After | Should-BeNull
                $received[0].Repaired | Should-BeFalse
                $received[1].Exception.Message | Should-Be 'The service did not answer.'
            }
        }

        It 'refuses to run before anything is connected' {
            InModuleScope TestEnvironment {
                $script:ActiveProvider = $null
                { Repair-TestEnvironment } | Should-Throw -ExceptionMessage '*Not connected*'
            }
        }
    }
}


Describe 'The repair map' -Tag 'Unit', 'Contract' {

    BeforeDiscovery {
        $script:Provider = @(Get-ChildItem -Path (Join-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -ChildPath 'Providers') -Directory |
                ForEach-Object { @{ Name = $_.Name } })
    }

    It 'reads every check call it can, and names the one it cannot' {
        # The rule itself, on one snippet: a literal name, one from a splatted table, an
        # observational count by name or by splat, and the three calls a repair map could not
        # be held to, each reported with its line.
        $snippet = @(
            '$checks.Add((New-TestEnvironmentCheck -Name ''Users'' -Expected $a -Found $b))'
            '$pairs = @{ Name = ''Groups''; Expected = $a; Found = $b; IgnoreCase = $true }'
            '$checks.Add((New-TestEnvironmentCheck @pairs))'
            '$checks.Add((New-TestEnvironmentCheck -Name $type -FoundCount $count))'
            '$counted = @{ FoundCount = $count }'
            '$checks.Add((New-TestEnvironmentCheck -Name $type @counted))'
            '$checks.Add((New-TestEnvironmentCheck -Name $label -Expected $a -Found $b))'
            '$judgedCount = @{ ExpectedCount = 3 }'
            '$checks.Add((New-TestEnvironmentCheck -Name $label -FoundCount $count @judgedCount))'
            '$checks.Add((New-TestEnvironmentCheck -Name ''Roles'' @neverAssigned))'
            '$checks.Add((New-TestEnvironmentCheck -Name ''Seats'' -FoundCount $count -ExpectedC 3))'
            '$short = @{ ExpectedC = 3; Ign = $true }'
            '$checks.Add((New-TestEnvironmentCheck -Nam ''Licences'' -FoundCount $count @short))'
            '$checks.Add((New-TestEnvironmentCheck -Name ''Apps'' -Expected $a -Found $b -Bogus 1))'
            '$checks.Add((New-TestEnvironmentCheck -Name ''Hosts'' -Ex $a -Found $b))'
            '$checks.Add((New-TestEnvironmentCheck -Name ''Sites'' -IgnoreCase -Expected $a -Found $b))'
            '$checks.Add((New-TestEnvironmentCheck -Name -Expected $a -Found $b))'
            '$checks.Add((New-TestEnvironmentCheck -Name $type -Unread))'
        ) -join [Environment]::NewLine
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)

        $found = @(Get-TestVerifierCheck -Ast $ast -Path 'snippet' -Builder $script:CheckBuilder |
                ForEach-Object { '{0} {1} {2}' -f $_.Kind, $_.Name, $_.Location })

        ($found -join '; ') | Should-Be (@(
                'Judged Users snippet:1', 'Judged Groups snippet:3', 'Count  snippet:4', 'Count  snippet:6',
                'Unreadable  snippet:7', 'Unreadable  snippet:9', 'Unreadable  snippet:10',
                'Judged Seats snippet:11', 'Judged Licences snippet:13', 'Unreadable  snippet:14',
                'Unreadable  snippet:15', 'Judged Sites snippet:16', 'Unreadable  snippet:17',
                'Unread  snippet:18'
            ) -join '; ')
    }

    It 'makes one check for each table a branch can splat into the call' {
        # Reading only the last table written would judge Groups and never ask the repair map
        # about Users, which the same call reports when the other branch runs.
        $snippet = @(
            'if ($byGroup) {'
            '    $pairs = @{ Name = ''Users''; Expected = $a; Found = $b }'
            '} else {'
            '    $pairs = @{ Name = ''Groups''; Expected = $a; Found = $b }'
            '}'
            '$checks.Add((New-TestEnvironmentCheck @pairs))'
        ) -join [Environment]::NewLine
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)

        $found = @(Get-TestVerifierCheck -Ast $ast -Path 'snippet' -Builder $script:CheckBuilder |
                ForEach-Object { '{0} {1} {2}' -f $_.Kind, $_.Name, $_.Location })

        ($found -join '; ') | Should-Be 'Judged Groups snippet:6; Judged Users snippet:6'
    }

    It 'reads every command that builds a check, and names one that the module does not have' {
        $script:CheckBuilder.ContainsKey('New-TestEnvironmentCheck') | Should-BeTrue
        $script:CheckBuilder.ContainsKey('New-TestEnvironmentPartialCheck') | Should-BeTrue
        $snippet = @(
            '$pairs = @{ Expected = $a; Found = $b; Unknown = $c; IgnoreCase = $true }'
            '$checks.Add((New-TestEnvironmentPartialCheck -Name ''Group nesting'' @pairs))'
            '$checks.Add((New-TestEnvironmentCheck -Name ''Users'' @pairs))'
            '$checks.Add((New-TestEnvironmentOtherCheck -Name ''Users''))'
        ) -join [Environment]::NewLine
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)

        $found = @(Get-TestVerifierCheck -Ast $ast -Path 'snippet' -Builder $script:CheckBuilder |
                ForEach-Object { '{0} {1} {2} {3}' -f $_.Kind, $_.Name, $_.Location, $_.Reason })

        # -Unknown belongs to the second builder alone, so a call is read with its own parameters.
        $found | Should-BeCollection @(
            'Judged Group nesting snippet:2 '
            'Unreadable  snippet:3 -Unknown matches no parameter of New-TestEnvironmentCheck'
            'Unreadable  snippet:4 New-TestEnvironmentOtherCheck is no command of the module'
        )
    }

    It 'reports only the branch it cannot read: <Case>' -ForEach @(
        @{ Case = 'a table that is no literal'; Table = 'Get-Pair'; Reason = '*its table cannot be read' }
        @{ Case = 'a key that is no parameter'; Table = '@{ Name = ''Users''; Bogus = 1 }'; Reason = '-Bogus matches no parameter*' }
    ) {
        $snippet = @(
            'if ($byGroup) {'
            "    `$pairs = $Table"
            '} else {'
            '    $pairs = @{ Name = ''Groups''; Expected = $a; Found = $b }'
            '}'
            '$checks.Add((New-TestEnvironmentCheck @pairs))'
        ) -join [Environment]::NewLine
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)

        $found = @(Get-TestVerifierCheck -Ast $ast -Path 'snippet' -Builder $script:CheckBuilder)

        $found | Should-BeCollection -Count 2
        $judged = @($found | Where-Object { $_.Kind -eq 'Judged' })
        $judged | Should-BeCollection -Count 1
        $judged[0].Name | Should-Be 'Groups'
        $unreadable = @($found | Where-Object { $_.Kind -eq 'Unreadable' })
        $unreadable | Should-BeCollection -Count 1
        $unreadable[0].Reason | Should-BeLikeString $Reason
    }

    It 'the <Name> provider''s repair map names the password parameters its seed has' -ForEach $script:Provider {
        InModuleScope TestEnvironment -Parameters @{ Provider = $Name } {
            param($Provider)
            $map = Get-Variable -Name ('{0}RepairStep' -f $Provider) -Scope Script -ValueOnly
            $named = @(if ($map.ContainsKey('Parameter')) { $map.Parameter })
            $seed = (Get-Command -Name ('New-{0}Environment' -f $Provider)).Parameters
            $repair = (Get-Command -Name Repair-TestEnvironment).Parameters

            $unknown = @($named | Where-Object { -not $seed.ContainsKey($_) -or -not $repair.ContainsKey($_) })
            ($unknown -join ', ') | Should-Be ''
            # Every seed uses these two for its users, a step that every repair can run. Those for a
            # vault are left to the map, because in some seeds no step of a repair uses them.
            $left = @('AccountPassword', 'ExportPasswordFile' |
                    Where-Object { $seed.ContainsKey($_) -and $named -notcontains $_ })
            ($left -join ', ') | Should-Be ''
        }
    }

    It 'the <Name> provider''s repair map says what its later reads need, if any' -ForEach $script:Provider {
        $folder = Join-Path -Path $script:ModuleRoot -ChildPath "Providers/$Name/Public"
        $source = @(Get-ChildItem -LiteralPath $folder -File -ErrorAction Stop |
                ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
        InModuleScope TestEnvironment -Parameters @{ Provider = $Name; Source = $source } {
            param($Provider, $Source)
            $map = Get-Variable -Name ('{0}RepairStep' -f $Provider) -Scope Script -ValueOnly
            $used = @('MembershipCheck', 'MembershipOf', 'SettledBy' | Where-Object { $map.ContainsKey($_) })
            if (-not $map.ContainsKey('LateReadDelay')) {
                $used | Should-BeCollection -Count 0
                return
            }

            $used | Should-BeCollection @('MembershipCheck', 'MembershipOf', 'SettledBy')
            @($map.MembershipCheck).Count | Should-BeGreaterThan 0
            $unknown = @(@($map.MembershipCheck) + @($map.SettledBy.Keys) |
                    Where-Object { -not $map.Step.ContainsKey($_) })
            ($unknown -join ', ') | Should-Be ''
            @($map.MembershipOf.Keys | Where-Object { $map.MembershipCheck -notcontains $_ }).Count | Should-Be 0
            @($map.MembershipOf.Values | Where-Object { -not $map.Step.ContainsKey($_) }).Count | Should-Be 0
            # An id that no step writes settles nothing, and the repair waits as if there were none.
            $unwritten = @($map.SettledBy.Values | ForEach-Object { $_ } |
                    Where-Object { -not $Source.Contains("'$_'") })
            ($unwritten -join ', ') | Should-Be ''
        }
    }

    It 'the <Name> provider''s seed lists -Skip in the order in which its steps run' -ForEach $script:Provider {
        # Repair-TestEnvironment takes the order that it reports from that list.
        $fileName = 'Providers/{0}/Public/New-{0}Environment.ps1' -f $Name
        $file = Join-Path -Path $script:ModuleRoot -ChildPath $fileName
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
        # EdgeCases is the one step that is asked for with a switch of its own and not left out with -Skip.
        $inTable = @(Get-TestSeedStep -Ast $ast | ForEach-Object { $_.Name } | Where-Object { $_ -ne 'EdgeCases' })
        $inTable.Count | Should-BeGreaterThan 5

        $listed = InModuleScope TestEnvironment -Parameters @{ Provider = $Name } {
            param($Provider)
            $skip = (Get-Command -Name ('New-{0}Environment' -f $Provider)).Parameters['Skip']
            @($skip.Attributes | Where-Object {
                    $_ -is [System.Management.Automation.ValidateSetAttribute]
                })[0].ValidValues
        }

        ($listed -join ', ') | Should-Be ($inTable -join ', ')
    }

    It 'the <Name> provider''s repair map covers every check its verifier judges, with steps the orchestrator knows' -ForEach $script:Provider {
        # Every judged check the verifier builds, read from its source with the arguments it
        # splats. A call that cannot be read fails here, naming its line, rather than being left
        # out of the map without a word.
        $file = Join-Path -Path $script:ModuleRoot -ChildPath ('Providers\{0}\Public\Test-{0}Environment.ps1' -f $Name)
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
        $checks = @(Get-TestVerifierCheck -Ast $ast -Path $file -Builder $script:CheckBuilder)
        $unreadable = @($checks | Where-Object { $_.Kind -eq 'Unreadable' } |
                ForEach-Object { '{0}: {1}' -f $_.Location, $_.Reason })
        ($unreadable -join '; ') | Should-Be ''
        $judgedNames = @($checks | Where-Object { $_.Kind -eq 'Judged' } | ForEach-Object { $_.Name })

        InModuleScope TestEnvironment -Parameters @{ Provider = $Name; Judged = $judgedNames } {
            param($Provider, $Judged)
            $map = Get-Variable -Name ('{0}RepairStep' -f $Provider) -Scope Script -ValueOnly -ErrorAction SilentlyContinue
            $map | Should-NotBeNull

            @($Judged).Count | Should-BeGreaterThan 0
            $uncovered = @($Judged | Where-Object { -not $map.Step.ContainsKey($_) })
            ($uncovered -join ', ') | Should-Be ''

            $steps = @(@((Get-Command -Name ('New-{0}Environment' -f $Provider)).Parameters['Skip'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })[0].ValidValues)
            $membership = @(if ($map.ContainsKey('Membership')) { $map.Membership.Step; $map.Membership.After })
            $named = @($map.Step.Values) + @($map.Always) + $membership
            $unknown = @($named | Sort-Object -Unique | Where-Object { $steps -notcontains $_ })
            ($unknown -join ', ') | Should-Be ''
        }
    }
}
