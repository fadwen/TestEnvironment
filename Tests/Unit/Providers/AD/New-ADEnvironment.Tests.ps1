#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The Active Directory orchestrator. Three things are pinned:

    - The order. The OU tree before anything is placed in it, users before the devices and
      groups that reference them, groups before the password policies applied to them.
    - Honesty. A step that returned errors is a failed step, a step that threw is recorded and
      the rest still run, and a domain controller that stops answering ends the run with one
      message rather than a failure per remaining object.
    - The result. -PassThru carries each step's own result object. It once carried nothing for
      four of the eight steps, because those were called without -PassThru, so a caller reading
      CreatedUsers from the returned object found no such property and no error.

    The step functions are mocked at the module boundary, and the RSAT cmdlets beneath them are
    mocked to throw, so a step added to the orchestrator without a mock here fails loudly rather
    than reaching a domain.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Helpers\AnsweringHost.ps1')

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
            'OwnPassword', 'Reachable', 'StepOrder', 'UserFilePath', 'UserStepFails'
        )
    }
}


Describe 'New-ADEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Test-ADTestPrerequisite { $true }
            Mock Test-ADTestDirectoryReachable { $true }

            $script:StepOrder = [System.Collections.Generic.List[string]]::new()
            Mock New-ADTestOUStructure { $script:StepOrder.Add('OUStructure'); [PSCustomObject]@{ Created = @(); Skipped = @(1..33); Errors = @() } }
            Mock New-ADTestUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ CreatedUsers = 311; SkippedUsers = 0; ManagersSet = 310; Errors = @() } }
            Mock New-ADTestDevice { $script:StepOrder.Add('Devices'); [PSCustomObject]@{ CreatedDevices = 688; SkippedDevices = 0; Errors = @() } }
            Mock New-ADTestServiceAccount { $script:StepOrder.Add('ServiceAccounts'); [PSCustomObject]@{ CreatedAccounts = 25; Errors = @() } }
            Mock New-ADTestGroupPolicy { [PSCustomObject]@{ Warnings = @() } }
            Mock New-ADTestSecurityGroups { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ CreatedGroups = 90; MembersAdded = 5969; GroupsNested = 42; Errors = @() } }
            Mock New-ADTestPasswordPolicy { $script:StepOrder.Add('PasswordPolicies'); [PSCustomObject]@{ CreatedPolicies = 3; SubjectsApplied = 3; Errors = @() } }
            Mock New-ADTestDnsZone { $script:StepOrder.Add('Dns'); [PSCustomObject]@{ ZonesCreated = 2; RecordsCreated = 8; DnsAvailable = $true; Errors = @() } }
            Mock New-ADTestEdgeCase { $script:StepOrder.Add('EdgeCases'); [PSCustomObject]@{ Created = @(); Errors = @() } }

            # The backstop. Every step is mocked above; anything that reaches for the directory
            # anyway is a step added without a mock, and it fails here rather than on a domain.
            foreach ($cmdlet in 'New-ADUser', 'New-ADComputer', 'New-ADGroup', 'New-ADOrganizationalUnit', 'Add-ADGroupMember', 'Get-ADUser', 'Get-ADGroup', 'Start-Job') {
                Mock $cmdlet { throw "A directory call escaped the mocks: $cmdlet" }
            }
        }
    }

    Context 'Core Functionality' {

        It 'warns once that -GlobalVault has no effect, and only when it is given' {
            InModuleScope TestEnvironment {
                $null = New-ADEnvironment -UseSecretStore -Confirm:$false -GlobalVault -WarningVariable withSwitch -WarningAction SilentlyContinue
                $null = New-ADEnvironment -UseSecretStore -Confirm:$false -WarningVariable withoutSwitch -WarningAction SilentlyContinue

                @($withSwitch | Where-Object { "$_" -like '-GlobalVault has no effect*' }) |
                    Should-BeCollection -Count 1
                @($withoutSwitch | Where-Object { "$_" -like '*GlobalVault*' }) | Should-BeCollection -Count 0
                # The step would write the warning a second time.
                Should-NotInvoke New-ADTestServiceAccount -ParameterFilter { $GlobalVault }
            }
        }

        It 'runs the seven steps in dependency order, and the edge cases only when asked' {
            InModuleScope TestEnvironment {
                $null = New-ADEnvironment -Confirm:$false
                $script:StepOrder | Should-BeCollection @('OUStructure', 'Users', 'Devices', 'ServiceAccounts', 'Groups', 'PasswordPolicies', 'Dns')

                $script:StepOrder.Clear()
                $null = New-ADEnvironment -IncludeEdgeCase -Confirm:$false
                $script:StepOrder | Should-BeCollection @('OUStructure', 'Users', 'Devices', 'ServiceAccounts', 'Groups', 'PasswordPolicies', 'Dns', 'EdgeCases')
            }
        }

        It 'asks about a step once: <Command> is told not to ask about each object as well' -ForEach @(
            @{ Command = 'New-ADTestOUStructure' }
            @{ Command = 'New-ADTestUser' }
            @{ Command = 'New-ADTestDevice' }
            @{ Command = 'New-ADTestServiceAccount' }
            @{ Command = 'New-ADTestGroupPolicy' }
            @{ Command = 'New-ADTestSecurityGroups' }
            @{ Command = 'New-ADTestPasswordPolicy' }
            @{ Command = 'New-ADTestDnsZone' }
            @{ Command = 'New-ADTestEdgeCase' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                param($Command)
                $null = New-ADEnvironment -IncludeEdgeCase -Confirm:$false

                Should-Invoke $Command -Times 1 -Exactly -ExclusiveFilter { $null -ne $Confirm -and -not $Confirm }
            }
        }

        It 'creates the deny-logon policy right after the service accounts it names' {
            InModuleScope TestEnvironment {
                Mock New-ADTestGroupPolicy { $script:StepOrder.Add('GroupPolicy'); [PSCustomObject]@{ Warnings = @() } }

                $null = New-ADEnvironment -Confirm:$false
                $script:StepOrder.IndexOf('GroupPolicy') | Should-Be ($script:StepOrder.IndexOf('ServiceAccounts') + 1)
            }
        }

        It 'skips what it is told to and attempts the rest' {
            InModuleScope TestEnvironment {
                $r = New-ADEnvironment -Skip Users, Devices -PassThru -Confirm:$false

                $script:StepOrder | Should-BeCollection @('OUStructure', 'ServiceAccounts', 'Groups', 'PasswordPolicies', 'Dns')
                $r.Operations.Users.Attempted | Should-BeFalse
                $r.Summary.TotalOperations | Should-Be 5
                $r.Summary.SuccessfulOperations | Should-Be 5
                $r.Summary.FailedOperations | Should-Be 0
            }
        }

        It 'carries every step result in the object -PassThru returns' {
            # The OU, user, device and group steps were once called without -PassThru, so these
            # four were empty in the returned object while the summary said they had succeeded.
            InModuleScope TestEnvironment {
                $r = New-ADEnvironment -PassThru -Confirm:$false

                $r | Should-HaveType 'ADEnvironmentResult'
                $r.Operations.OUStructure.Results.Skipped.Count | Should-Be 33
                $r.Operations.Users.Results.CreatedUsers | Should-Be 311
                $r.Operations.Users.Results.ManagersSet | Should-Be 310
                $r.Operations.Devices.Results.CreatedDevices | Should-Be 688
                $r.Operations.ServiceAccounts.Results.CreatedAccounts | Should-Be 25
                $r.Operations.Groups.Results.MembersAdded | Should-Be 5969
                $r.Operations.PasswordPolicies.Results.CreatedPolicies | Should-Be 3
                $r.Operations.Dns.Results.ZonesCreated | Should-Be 2
                $r.Summary.SuccessfulOperations | Should-Be 7
            }
        }

        It 'returns nothing without -PassThru' {
            InModuleScope TestEnvironment {
                @(New-ADEnvironment -Confirm:$false) | Should-BeCollection -Count 0
            }
        }

        It 'runs every step as a preview under -WhatIf, because a step is what names its objects' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                $commands = @('New-ADTestOUStructure', 'New-ADTestUser', 'New-ADTestDevice', 'New-ADTestServiceAccount',
                    'New-ADTestGroupPolicy', 'New-ADTestSecurityGroups', 'New-ADTestPasswordPolicy', 'New-ADTestDnsZone',
                    'New-ADTestEdgeCase')
                foreach ($command in $commands) {
                    Mock $command {
                        $script:StepOrder.Add("preview $WhatIfPreference")
                        [PSCustomObject]@{ Created = @(); Errors = @(); Warnings = @() }
                    }
                }

                $result = New-ADEnvironment -IncludeEdgeCase -PassThru -WhatIf

                foreach ($command in $commands) { Should-Invoke $command -Times 1 -Exactly }
                $script:StepOrder | Should-BeCollection -Count 9
                $script:StepOrder | Should-All { $_ -eq 'preview True' }
                $result.Summary.SuccessfulOperations | Should-Be 8
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                    $Message -eq 'This was a preview. Nothing was created.'
                }
                Should-NotInvoke Write-TestMessage -ParameterFilter { $Message -like '*creation complete*' }
            }
        }

        It 'leaves a whole step out when the question about it is answered with No' -Tag 'Safety' {
            # Mocks do not reach the runspace that answers, so the steps are stand-ins in the module there.
            $manifest = Join-Path -Path (Get-Module TestEnvironment).ModuleBase -ChildPath 'TestEnvironment.psd1'
            $run = Invoke-WithAnswer -Answer 'No', 'Yes' -Argument $manifest -ScriptBlock {
                param($Manifest)
                Import-Module -Name $Manifest
                & (Get-Module -Name TestEnvironment) {
                    function script:Test-ADTestPrerequisite { $true }
                    function script:Write-TestMessage { }
                    function script:Write-TestInformation { }
                    function script:New-ADTestUser { [PSCustomObject]@{ Ran = 'Users'; Errors = @() } }
                    function script:New-ADTestDevice { [PSCustomObject]@{ Ran = 'Devices'; Errors = @() } }
                    $skip = 'OUStructure', 'ServiceAccounts', 'Groups', 'PasswordPolicies', 'Dns'
                    New-ADEnvironment -Skip $skip -PassThru -Confirm
                }
            }

            $run.Question | Should-BeCollection -Count 2
            $run.Question[0] | Should-BeLikeString '*"Create AD Test Users" on target "User Accounts"*'
            $run.Output[0].Operations.Users.Results | Should-BeNull
            $run.Output[0].Operations.Devices.Results.Ran | Should-Be 'Devices'
        }

        It 'passes -Tier through to the users step and nowhere else' {
            InModuleScope TestEnvironment {
                $null = New-ADEnvironment -Tier Core -Confirm:$false
                Should-Invoke New-ADTestUser -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' -and $PassThru }
                Should-Invoke New-ADTestDevice -Times 1 -Exactly

                $null = New-ADEnvironment -Confirm:$false
                Should-Invoke New-ADTestUser -Times 1 -Exactly -ParameterFilter { $null -eq $Tier }
            }
        }

        It 'passes a password of the caller to the users step, and the file switch only when given' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                $own = ConvertTo-TestSecureString -PlainText 'chosen-value'
                $null = New-ADEnvironment -AccountPassword $own -Confirm:$false
                Should-Invoke New-ADTestUser -Times 1 -Exactly -ExclusiveFilter {
                    [object]::ReferenceEquals($AccountPassword, $own) -and -not $ExportPasswordFile
                }

                $null = New-ADEnvironment -ExportPasswordFile -Confirm:$false
                Should-Invoke New-ADTestUser -Times 1 -Exactly -ParameterFilter {
                    $null -eq $AccountPassword -and $ExportPasswordFile
                }
            }
        }

        It 'gives the users and the service account step one password file when the users step <Case>' -ForEach @(
            @{ Case = 'returns its result'; Fails = $false }
            @{ Case = 'fails after it wrote the file'; Fails = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Fails = $Fails } {
                param($Fails)
                $script:UserStepFails = $Fails
                $script:UserFilePath = $null
                Mock New-ADTestUser {
                    $script:UserFilePath = $ExportFilePath
                    if ($script:UserStepFails) { throw 'The manager pass failed.' }
                    [PSCustomObject]@{ PasswordFile = $ExportFilePath; GeneratedPassword = 'stand-in'; Errors = @() }
                }

                $null = New-ADEnvironment -ExportPasswordFile -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1

                Split-Path -Path $script:UserFilePath -Leaf | Should-MatchString '^TestAccountPW-\d{8}-\d{6}\.txt$'
                Split-Path -Path $script:UserFilePath -Parent | Should-Be (Get-Location).Path
                Should-Invoke New-ADTestServiceAccount -Times 1 -Exactly -ExclusiveFilter {
                    $ExportPasswordFile -and $ExportFilePath -eq $script:UserFilePath
                }
                @($warnings | Where-Object { "$_" -like '*password*' }) | Should-BeCollection -Count 0
            }
        }

        It 'says the password of the users is lost only when it went to no file and no result' {
            InModuleScope TestEnvironment {
                Mock New-ADTestUser {
                    [PSCustomObject]@{ PasswordFile = $null; GeneratedPassword = 'stand-in'; Errors = @() }
                }

                $null = New-ADEnvironment -Confirm:$false -WarningVariable lost -WarningAction SilentlyContinue
                $null = New-ADEnvironment -PassThru -Confirm:$false -WarningVariable returned -WarningAction SilentlyContinue

                @($lost | Where-Object { "$_" -like 'The password generated for the seeded users was not kept*' }) |
                    Should-BeCollection -Count 1
                @($returned) | Should-BeCollection -Count 0
            }
        }

        It 'asks the service account step for no password file unless -ExportPasswordFile is given' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Mock New-ADTestServiceAccount { $script:StepOrder.Add('ServiceAccounts'); [PSCustomObject]@{ CreatedAccounts = 2; PasswordData = @(@{ Name = 'a' }, @{ Name = 'b' }); PasswordFile = $null; Errors = @() } }
                Mock Export-TestPasswordDocumentation { 'C:\pw\TestAccountPW.txt' }
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 2; Errors = @() } }

                $r = New-ADEnvironment -Skip Users, Devices, Groups, PasswordPolicies, Dns -PassThru -Confirm:$false

                Should-Invoke New-ADTestServiceAccount -Times 1 -Exactly -ParameterFilter {
                    $PassThru -and -not $ExportPasswordFile -and -not $UseSecretStore
                }
                $r.Operations.ServiceAccounts.Results.PasswordFile | Should-BeNull
                # The step keeps the passwords. The orchestrator once did it a second time itself.
                Should-NotInvoke Export-TestPasswordDocumentation
                Should-NotInvoke Invoke-ADTestSecretStoreOrchestration
            }
        }

        It 'passes -ExportPasswordFile and the vault choices to the service account step, and reports what it kept' {
            InModuleScope TestEnvironment {
                Mock New-ADTestServiceAccount {
                    $script:StepOrder.Add('ServiceAccounts')
                    [PSCustomObject]@{
                        TotalAccounts = 2
                        CreatedAccounts = 2
                        PasswordData = @(@{ Name = 'a' }, @{ Name = 'b' })
                        PasswordFile = if ($ExportPasswordFile) { 'C:\pw\TestAccountPW.txt' } else { $null }
                        SecretStoreResult = if ($UseSecretStore) { [PSCustomObject]@{ PasswordsStored = 2; Errors = @() } } else { $null }
                        PasswordsStored = if ($UseSecretStore) { 2 } else { 0 }
                        UseSecretStore = [bool]$UseSecretStore
                        VaultName = if ($UseSecretStore) { $VaultName } else { $null }
                        Errors = @()
                    }
                }

                $r = New-ADEnvironment -Skip Users, Devices, Groups, PasswordPolicies, Dns -ExportPasswordFile -PassThru -Confirm:$false
                Should-Invoke New-ADTestServiceAccount -Times 1 -Exactly -ParameterFilter { $ExportPasswordFile -and -not $UseSecretStore }
                $r.Operations.ServiceAccounts.Results.PasswordFile | Should-Be 'C:\pw\TestAccountPW.txt'

                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $vaultArgs = @{ UseSecretStore = $true; VaultName = 'Lab'; VaultPassword = $script:OwnPassword }
                $r = New-ADEnvironment -Skip Users, Devices, Groups, PasswordPolicies, Dns @vaultArgs -PassThru -Confirm:$false
                Should-Invoke New-ADTestServiceAccount -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and $VaultName -eq 'Lab' -and -not $ExportPasswordFile -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
                $r.Operations.ServiceAccounts.Results.UseSecretStore | Should-BeTrue
                $r.Operations.ServiceAccounts.Results.VaultName | Should-Be 'Lab'
                $r.Operations.ServiceAccounts.Results.SecretStoreResult.PasswordsStored | Should-Be 2
                $r.Operations.ServiceAccounts.Results.PasswordFile | Should-BeNull
            }
        }

        It 'reports the password file as well as the vault when both were asked for' {
            InModuleScope TestEnvironment {
                Mock Write-Verbose { }
                Mock New-ADTestServiceAccount {
                    $script:StepOrder.Add('ServiceAccounts')
                    [PSCustomObject]@{
                        TotalAccounts = 2
                        CreatedAccounts = 2
                        PasswordData = @(@{ Name = 'a' }, @{ Name = 'b' })
                        PasswordFile = 'C:\pw\TestAccountPW.txt'
                        SecretStoreResult = [PSCustomObject]@{ PasswordsStored = 2; Errors = @() }
                        PasswordsStored = 2
                        PasswordsKept = $true
                        UseSecretStore = $true
                        VaultName = $VaultName
                        Errors = @()
                    }
                }

                $bothArgs = @{
                    Skip = 'Users', 'Devices', 'Groups', 'PasswordPolicies', 'Dns'
                    UseSecretStore = $true
                    VaultName = 'Lab'
                    ExportPasswordFile = $true
                    ShowProgress = $true
                    Confirm = $false
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                $null = New-ADEnvironment @bothArgs

                Should-Invoke New-ADTestServiceAccount -Times 1 -Exactly -ParameterFilter { $UseSecretStore -and $ExportPasswordFile }
                # The number is the orchestration's PasswordsStored. The line once read a property
                # that result does not have and said 'Stored  passwords in vault'.
                Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter { $Message -eq 'Stored 2 of 2 passwords in vault: Lab' }
                Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter {
                    $Message -eq 'Password file created: C:\pw\TestAccountPW.txt'
                }
                # Kept, so nothing is said about lost passwords.
                @($warnings | Where-Object { "$_" -like '*cannot be recovered*' }) | Should-BeCollection -Count 0
            }
        }

        It 'says the passwords are lost when they were kept nowhere and the run was not given -PassThru' {
            InModuleScope TestEnvironment {
                Mock New-ADTestServiceAccount {
                    $script:StepOrder.Add('ServiceAccounts')
                    [PSCustomObject]@{
                        TotalAccounts = 2
                        CreatedAccounts = 2
                        PasswordData = @(@{ Name = 'a' }, @{ Name = 'b' })
                        PasswordFile = $null
                        SecretStoreResult = $null
                        PasswordsKept = $false
                        Errors = @()
                    }
                }
                $lostArgs = @{
                    Skip = 'Users', 'Devices', 'Groups', 'PasswordPolicies', 'Dns'
                    Confirm = $false
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }

                $null = New-ADEnvironment @lostArgs
                $lost = @($warnings | Where-Object { "$_" -like '*not given -PassThru*2 service account passwords*cannot be recovered*' })
                $lost | Should-BeCollection -Count 1
                "$($lost[0])" | Should-BeLikeString '*Operations.ServiceAccounts.Results.PasswordData*'

                # With -PassThru the result reaches the caller, and the step's own warning covers it.
                $null = New-ADEnvironment @lostArgs -PassThru
                @($warnings | Where-Object { "$_" -like '*not given -PassThru*' }) | Should-BeCollection -Count 0
            }
        }

        It 'reports nothing about the vault when the run generated no password' {
            # A re-run finds every account and generates no password, so the vault is never
            # reached; "Stored 0 of 0" would read as if it had been.
            InModuleScope TestEnvironment {
                Mock Write-Verbose { }
                Mock New-ADTestServiceAccount {
                    $script:StepOrder.Add('ServiceAccounts')
                    [PSCustomObject]@{
                        TotalAccounts = 2
                        CreatedAccounts = 0
                        PasswordData = @()
                        PasswordFile = $null
                        SecretStoreResult = $null
                        PasswordsStored = 0
                        PasswordsKept = $false
                        UseSecretStore = $true
                        VaultName = $VaultName
                        Errors = @()
                    }
                }

                $null = New-ADEnvironment -Skip Users, Devices, Groups, PasswordPolicies, Dns -UseSecretStore -VaultName 'Lab' -ShowProgress -PassThru -Confirm:$false -WarningAction SilentlyContinue

                Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter { $Message -eq 'Created 0 new service accounts' }
                Should-NotInvoke Write-Verbose -ParameterFilter { $Message -like 'Stored * passwords in vault*' }
            }
        }
    }

    Context 'Error Handling' {

        It 'does not create the deny-logon policy when the service accounts it names failed' {
            # A policy naming accounts that were never created would deny logon to nobody, and it
            # used to be attempted anyway, including under -WhatIf.
            InModuleScope TestEnvironment {
                Mock New-ADTestGroupPolicy { $script:StepOrder.Add('GroupPolicy'); [PSCustomObject]@{ Warnings = @() } }
                Mock New-ADTestServiceAccount { $script:StepOrder.Add('ServiceAccounts'); throw 'refused' }

                $null = New-ADEnvironment -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                $script:StepOrder | Should-ContainCollection 'ServiceAccounts'
                $script:StepOrder | Should-NotContainCollection 'GroupPolicy'
            }
        }

        It 'counts the <Key> step as failed when it returned errors, and names them' -ForEach @(
            @{ Key = 'OUStructure'; Command = 'New-ADTestOUStructure' }
            @{ Key = 'Users'; Command = 'New-ADTestUser' }
            @{ Key = 'Devices'; Command = 'New-ADTestDevice' }
            @{ Key = 'ServiceAccounts'; Command = 'New-ADTestServiceAccount' }
            @{ Key = 'Groups'; Command = 'New-ADTestSecurityGroups' }
            @{ Key = 'PasswordPolicies'; Command = 'New-ADTestPasswordPolicy' }
            @{ Key = 'Dns'; Command = 'New-ADTestDnsZone' }
            @{ Key = 'EdgeCases'; Command = 'New-ADTestEdgeCase' }
        ) {
            # A live run lost the owner of one computer and said 8 of 8 operations had completed.
            InModuleScope TestEnvironment -Parameters @{ Key = $Key; Command = $Command } {
                param($Key, $Command)
                Mock $Command { [PSCustomObject]@{ Created = @(); Errors = @('one row was lost') } }

                $output = @(New-ADEnvironment -IncludeEdgeCase -PassThru -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)
                $failures = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $r = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })[0]

                $r.Operations[$Key].Success | Should-BeFalse
                @($r.Operations[$Key].Results.Errors) | Should-BeCollection @('one row was lost')
                $r.Summary.TotalOperations | Should-Be 8
                $r.Summary.FailedOperations | Should-Be 1
                $r.Summary.SuccessfulOperations | Should-Be 7
                $failures | Should-BeCollection -Count 1
                $failures[0].ToString() | Should-BeLikeString '*reported 1 error(s): one row was lost'
                Should-NotInvoke Write-TestMessage -ParameterFilter { $Message -like '*creation complete*' }
            }
        }

        Context 'A step that writes its result and then ends on its own error' {
            # New-ADTestServiceAccount writes its result, with the passwords it generated, and then
            # its errors. Under an error preference of Stop the first of those ends the call, and
            # an orchestrator that assigned the call's result lost the passwords, the deny-logon
            # policy and every later step (#311).

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock New-ADTestServiceAccount {
                        $script:StepOrder.Add('ServiceAccounts')
                        [PSCustomObject]@{
                            CreatedAccounts = 24
                            PasswordData = @([PSCustomObject]@{ Name = 'svc-web' })
                            PasswordsKept = $true
                            Errors = @('svc-sql refused')
                        }
                        Write-Error 'svc-sql refused'
                    }
                }
            }

            It 'keeps the result and runs the policy and later steps, erring once, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $received = [System.Collections.Generic.List[object]]::new()
                    $caught = $null
                    $errorsSeen = $null
                    try {
                        $seedArgs = @{
                            PassThru = $true
                            Confirm = $false
                            ErrorAction = $Preference
                            ErrorVariable = 'errorsSeen'
                            WarningAction = 'SilentlyContinue'
                        }
                        # The errors are merged into the output, so none of them reaches the console
                        # of a run that passes. The step's own error arrives as the step writes it,
                        # under Continue before the result, so only the result is read from it here.
                        New-ADEnvironment @seedArgs 2>&1 | ForEach-Object { $received.Add($_) }
                    } catch {
                        $caught = $_
                    }

                    $written = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                    $written | Should-BeCollection -Count 1
                    $r = $written[0]
                    @($r.Operations.ServiceAccounts.Results.PasswordData) | Should-BeCollection -Count 1
                    $r.Operations.ServiceAccounts.Success | Should-BeFalse
                    Should-Invoke New-ADTestGroupPolicy -Times 1 -Exactly
                    $script:StepOrder | Should-ContainCollection @('Groups', 'PasswordPolicies', 'Dns')
                    $r.Summary.FailedOperations | Should-Be 1
                    $r.Summary.SuccessfulOperations | Should-Be 6
                    # The variable also holds the error the step wrote itself. Under Stop the
                    # orchestrator's own error ends the call and reaches the catch instead.
                    $seen = @($errorsSeen)
                    if ($Preference -eq 'Stop') {
                        $caught | Should-NotBeNull
                        $seen = @($seen) + @($caught)
                    } else {
                        $caught | Should-BeNull
                    }
                    $passedOn = @($seen | Where-Object { "$_" -like 'Service account creation*' })
                    $passedOn | Should-BeCollection -Count 1
                    "$($passedOn[0])" | Should-Be 'Service account creation reported 1 error(s): svc-sql refused'
                    @($seen | Where-Object { "$_" -like 'Failed to create test environment*' }) |
                        Should-BeCollection -Count 0
                }
            }
        }

        It 'keeps the deny-logon policy result and warns that it is not complete, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-ADTestGroupPolicy {
                    [PSCustomObject]@{ Created = $true; Linked = $true; Warnings = @(); Errors = @('rights refused') }
                    Write-Error 'rights refused'
                }

                $seedArgs = @{
                    PassThru = $true
                    Confirm = $false
                    ErrorAction = $Preference
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                $output = @(New-ADEnvironment @seedArgs 2>&1)

                # One object: the result, and no error, because the accounts are valid without it.
                $output | Should-BeCollection -Count 1
                $output[0].Operations.ServiceAccounts.Policy.Linked | Should-BeTrue
                $output[0].Summary.SuccessfulOperations | Should-Be 7
                $reported = @($warnings | Where-Object { "$_" -like 'Deny-logon policy*' })
                $reported | Should-BeCollection -Count 1
                "$($reported[0])" | Should-Be 'Deny-logon policy linked, but not complete: rights refused'
            }
        }

        It 'passes on an error from further down the pipeline as that error, not as a failed seed' {
            InModuleScope TestEnvironment {
                $caught = $null
                try {
                    New-ADEnvironment -PassThru -Confirm:$false | ForEach-Object { throw 'consumer failed' }
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-Be 'consumer failed'
            }
        }

        It 'counts a step that returns nothing as failed, and says so' {
            InModuleScope TestEnvironment {
                Mock New-ADTestUser { }

                $seedArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = 'Continue' }
                $output = @(New-ADEnvironment @seedArgs -WarningAction SilentlyContinue 2>&1)
                $failures = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $r = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })[0]

                $failures | Should-BeCollection -Count 1
                "$($failures[0])" | Should-Be 'User creation failed: The step returned no result.'
                $r.Operations.Users.Success | Should-BeFalse
                $r.Summary.FailedOperations | Should-Be 1
                ($r.Summary.SuccessfulOperations + $r.Summary.FailedOperations) |
                    Should-Be $r.Summary.TotalOperations
                Should-NotInvoke Write-TestMessage -ParameterFilter { $Message -like '*creation complete*' }
            }
        }

        It 'writes its result and then one error for a step that threw: <Case>, under <Preference>' -ForEach @(
            foreach ($preference in 'Stop', 'Continue') {
                @{ Case = 'later steps run'; Reachable = $true; Preference = $preference }
                @{ Case = 'the directory is lost'; Reachable = $false; Preference = $preference }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Reachable = $Reachable; Preference = $Preference } {
                param($Reachable, $Preference)
                $script:Reachable = $Reachable
                Mock Test-ADTestDirectoryReachable { $script:Reachable }
                Mock New-ADTestDevice { $script:StepOrder.Add('Devices'); throw 'device batch exploded' }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    $seedArgs = @{
                        PassThru = $true
                        Confirm = $false
                        ErrorAction = $Preference
                        WarningAction = 'SilentlyContinue'
                    }
                    New-ADEnvironment @seedArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                # The result is first and the error after it. Under Stop the error ends the call.
                if ($Preference -eq 'Stop') {
                    $caught | Should-NotBeNull
                    $received.Add($caught)
                } else {
                    $caught | Should-BeNull
                }
                $received | Should-BeCollection -Count 2
                $received[0] | Should-HaveType 'ADEnvironmentResult'
                $received[0].Operations.Devices.Results | Should-Be 'device batch exploded'
                $received[0].Summary.FailedOperations | Should-Be 1
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'ADEnvironmentStepFailed*'
                $received[1].Exception.InnerException.Message | Should-Be 'device batch exploded'

                $ran = 'OUStructure,Users,Devices'
                if ($Reachable) { $ran += ',ServiceAccounts,Groups,PasswordPolicies,Dns' }
                $script:StepOrder -join ',' | Should-Be $ran
            }
        }

        It 'names the first five errors of a step and counts the rest' {
            InModuleScope TestEnvironment {
                Mock New-ADTestUser { [PSCustomObject]@{ Errors = @(1..8 | ForEach-Object { "row $_" }) } }

                $output = @(New-ADEnvironment -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].ToString() | Should-BeLikeString '*reported 8 error(s): row 1; row 2; row 3; row 4; row 5; and 3 more'
            }
        }

        It 'still creates the deny-logon policy when one service account failed' {
            # The policy names the accounts that are there. They must not go without it because of
            # the one that is not.
            InModuleScope TestEnvironment {
                Mock New-ADTestServiceAccount { [PSCustomObject]@{ CreatedAccounts = 24; Errors = @('svc-sql refused') } }

                $r = New-ADEnvironment -PassThru -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                Should-Invoke New-ADTestGroupPolicy -Times 1 -Exactly
                $r.Operations.ServiceAccounts.Success | Should-BeFalse
            }
        }

        It 'stops after a step that returned errors because the domain controller stopped answering' {
            InModuleScope TestEnvironment {
                Mock New-ADTestServiceAccount { $script:StepOrder.Add('ServiceAccounts'); [PSCustomObject]@{ CreatedAccounts = 3; Errors = @('a', 'b') } }
                Mock Test-ADTestDirectoryReachable { $false }

                $r = New-ADEnvironment -PassThru -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                $script:StepOrder | Should-BeCollection @('OUStructure', 'Users', 'Devices', 'ServiceAccounts')
                Should-NotInvoke New-ADTestGroupPolicy
                $r.Operations.Groups.Attempted | Should-BeFalse
                $r.Summary.FailedOperations | Should-Be 1
            }
        }

        It 'keeps going when a step throws while the directory still answers' {
            InModuleScope TestEnvironment {
                Mock New-ADTestDevice { $script:StepOrder.Add('Devices'); throw 'device batch exploded' }

                $r = New-ADEnvironment -PassThru -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                $r.Operations.Devices.Success | Should-BeFalse
                $r.Operations.Devices.Results | Should-Be 'device batch exploded'
                $r.Summary.FailedOperations | Should-Be 1
                $script:StepOrder | Should-ContainCollection @('ServiceAccounts', 'Groups', 'PasswordPolicies', 'Dns')
            }
        }

        It 'stops after the step during which the domain controller stopped answering' {
            # The alternative is the same error once per remaining object: a live run once reported
            # it twenty-five times for the service accounts, again for the groups and again for the
            # policies, and then summarised four of seven steps as successful.
            InModuleScope TestEnvironment {
                Mock New-ADTestDevice { $script:StepOrder.Add('Devices'); throw 'unable to find a default server with Active Directory Web Services running' }
                Mock Test-ADTestDirectoryReachable { $false }

                $r = New-ADEnvironment -PassThru -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                $script:StepOrder | Should-BeCollection @('OUStructure', 'Users', 'Devices')
                $r.Operations.ServiceAccounts.Attempted | Should-BeFalse
                $r.Operations.Groups.Attempted | Should-BeFalse
                $r.Summary.FailedOperations | Should-Be 1
            }
        }

        It 'refuses to start when the prerequisites are not met' {
            InModuleScope TestEnvironment {
                Mock Test-ADTestPrerequisite { $false }

                { New-ADEnvironment -Confirm:$false } | Should-Throw -ExceptionMessage '*Prerequisites not met*'
                $script:StepOrder.Count | Should-Be 0
            }
        }

        It 'says which steps were not attempted once the domain controller stopped answering, rather than calling them skipped as requested' {
            InModuleScope TestEnvironment {
                Mock New-ADTestDevice { $script:StepOrder.Add('Devices'); throw 'unable to find a default server' }
                Mock Test-ADTestDirectoryReachable { $false }

                $null = New-ADEnvironment -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Message -like 'Step 4: Not attempting Service Accounts*stopped answering*' }
                Should-NotInvoke Write-TestMessage -ParameterFilter { $Message -like '*(as requested)*' }
            }
        }

        It 'says how many passwords the vault took, and that only the rest are lost, after a partial store' {
            # A vault that took some is not "kept", and the warning once said every password was
            # gone when three of five were in the vault.
            InModuleScope TestEnvironment {
                Mock Write-Verbose { }
                Mock New-ADTestServiceAccount {
                    $script:StepOrder.Add('ServiceAccounts')
                    [PSCustomObject]@{
                        TotalAccounts = 2
                        CreatedAccounts = 2
                        PasswordData = @(@{ Name = 'a' }, @{ Name = 'b' })
                        PasswordFile = $null
                        SecretStoreResult = [PSCustomObject]@{ PasswordsStored = 1; Errors = @() }
                        PasswordsStored = 1
                        PasswordsKept = $false
                        UseSecretStore = $true
                        VaultName = $VaultName
                        Errors = @()
                    }
                }
                $partialArgs = @{
                    Skip = 'Users', 'Devices', 'Groups', 'PasswordPolicies', 'Dns'
                    UseSecretStore = $true
                    VaultName = 'Lab'
                    ShowProgress = $true
                    Confirm = $false
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }

                $null = New-ADEnvironment @partialArgs

                Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter { $Message -eq 'Stored 1 of 2 passwords in vault: Lab' }
                $lost = @($warnings | Where-Object { "$_" -like '*not given -PassThru*' })
                $lost | Should-BeCollection -Count 1
                "$($lost[0])" | Should-BeLikeString '*The vault took 1 of the 2 service account passwords; the other 1 were in that result only and cannot be recovered.*'
            }
        }

        It 'reports none stored when the vault step returned nothing' {
            InModuleScope TestEnvironment {
                Mock Write-Verbose { }
                Mock New-ADTestServiceAccount {
                    $script:StepOrder.Add('ServiceAccounts')
                    [PSCustomObject]@{
                        TotalAccounts = 2
                        CreatedAccounts = 2
                        PasswordData = @(@{ Name = 'a' }, @{ Name = 'b' })
                        PasswordFile = $null
                        SecretStoreResult = $null
                        PasswordsStored = 0
                        PasswordsKept = $false
                        UseSecretStore = $true
                        VaultName = $VaultName
                        Errors = @()
                    }
                }

                $null = New-ADEnvironment -Skip Users, Devices, Groups, PasswordPolicies, Dns -UseSecretStore -VaultName 'Lab' -ShowProgress -PassThru -Confirm:$false -WarningAction SilentlyContinue

                Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter { $Message -eq 'Stored 0 of 2 passwords in vault: Lab' }
            }
        }
    }
}
