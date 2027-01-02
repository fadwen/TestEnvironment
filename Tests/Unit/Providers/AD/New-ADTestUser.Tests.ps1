#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    New-ADTestUser creates its users on background jobs. The decisions it makes before any job starts
    are in Select-ADTestSeedUser and tested there. Here Start-Job is mocked with a body that runs the
    job's script block in this session, against mocked directory cmdlets. What a real job cannot see
    - module scope - is the contract suite's.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/AnsweringHost.ps1')
    $script:Manifest = Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1'
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'FailOnce', 'FailuresLeft', 'LookupFailuresLeft', 'SentPasswords', 'FailingJobName',
            'UnitAsked', 'UserExists'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'New-ADTestUser' -Tag 'Unit', 'Public' {

    BeforeAll {
        InModuleScope TestEnvironment {
            function script:Set-TestUserSeed {
                # One user with a manager, and jobs that run their block in this session.
                $script:ADConnection = [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Server = 'dc01.lab.local' }
                $script:FailuresLeft = @{}
                $fail = {
                    param($name)
                    if ($script:FailuresLeft[$name] -gt 0) {
                        $script:FailuresLeft[$name]--
                        throw 'This is likely a transient condition.'
                    }
                }
                $script:FailOnce = $fail
                Mock Write-TestMessage { }
                Mock Write-TestInformation { }
                Mock Write-Progress { }
                Mock Start-Sleep { }
                Mock Import-Module { }
                Mock Get-ADTestDomain { @{ DNSName = 'lab.local'; DomainDN = 'DC=lab,DC=local'; ForestDN = 'DC=lab,DC=local' } }
                Mock Select-ADTestSeedUser {
                    $row = [PSCustomObject]@{ Name = 'Ada Byron'; SamAccountName = 'abyron'; Manager = 'CN=Grace Hopper'; Department = 'IT'; Enabled = 'TRUE' }
                    [PSCustomObject]@{ Users = @($row); ManagerAssignments = @($row) }
                }
                Mock Start-Job {
                    [PSCustomObject]@{ Name = $Name; State = 'Completed'; Output = (& $ScriptBlock @ArgumentList) }
                }
                Mock Receive-Job -RemoveParameterType Job { $Job.Output }
                Mock Remove-Job -RemoveParameterType Job { }
                Mock Get-ADOrganizationalUnit { [PSCustomObject]@{ Name = 'IT' } }
                Mock Get-ADUser { if ($Filter -like 'Name -eq*') { [PSCustomObject]@{ DistinguishedName = 'CN=Grace Hopper,DC=lab,DC=local' } } }
                Mock New-ADUser { & $script:FailOnce 'New-ADUser' }
                Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }
                Mock Set-ADUser { & $script:FailOnce 'Set-ADUser' }
            }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:ADConnection = $null; Set-ADTestServerPin -Clear }
    }

    AfterAll {
        InModuleScope TestEnvironment { Remove-Item -Path function:Set-TestUserSeed }
    }

    Context 'Core Functionality' {

        It 'asks for the tier it was given before any job starts' {
            InModuleScope TestEnvironment {
                Mock Write-TestMessage { }
                Mock Get-ADTestDomain { @{ DNSName = 'lab.local'; DomainDN = 'DC=lab,DC=local'; ForestDN = 'DC=lab,DC=local' } }
                Mock Select-ADTestSeedUser { [PSCustomObject]@{ Users = @(); ManagerAssignments = @() } }
                Mock Start-Job { throw 'a job escaped the mocks' }

                $null = New-ADTestUser -Tier Core -Confirm:$false 6>$null

                Should-Invoke Select-ADTestSeedUser -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' -and $Path -like '*ADUsers.csv' }
                Should-NotInvoke Start-Job
            }
        }

        It 'creates every user of a run with one generated password, and another in the next run' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Select-ADTestSeedUser {
                    $rows = foreach ($name in 'Ada Byron', 'Grace Hopper') {
                        $sam = $name.Replace(' ', '.')
                        [PSCustomObject]@{ Name = $name; SamAccountName = $sam; Manager = ''; Department = 'IT'; Enabled = 'TRUE' }
                    }
                    [PSCustomObject]@{ Users = @($rows); ManagerAssignments = @() }
                }
                $script:SentPasswords = [System.Collections.Generic.List[string]]::new()
                Mock New-ADUser { $script:SentPasswords.Add((ConvertFrom-TestSecureString -SecureString $AccountPassword)) }
                Mock New-TestPassword { "Generated-$([guid]::NewGuid().ToString('N'))" }

                $first = New-ADTestUser -PassThru -Confirm:$false
                $second = New-ADTestUser -PassThru -Confirm:$false

                $script:SentPasswords | Should-BeCollection -Count 4
                $script:SentPasswords[1] | Should-Be $script:SentPasswords[0]
                $script:SentPasswords[2] | Should-NotBe $script:SentPasswords[0]
                $first.GeneratedPassword | Should-HaveType ([System.Security.SecureString])
                ConvertFrom-TestSecureString -SecureString $first.GeneratedPassword | Should-Be $script:SentPasswords[0]
                ConvertFrom-TestSecureString -SecureString $second.GeneratedPassword | Should-Be $script:SentPasswords[2]
                # Complexity refuses a password that holds a part of the user's name, and one
                # password serves them all.
                Should-Invoke New-TestPassword -Times 2 -Exactly -ExclusiveFilter {
                    @('Ada', 'Byron', 'Ada.Byron', 'Grace', 'Hopper', 'Grace.Hopper' | Where-Object { $NotContaining -notcontains $_ }).Count -eq 0
                }
            }
        }

        It 'uses the password it was given, and neither returns nor writes it' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock New-TestPassword { throw 'no password should be generated' }
                $own = ConvertTo-TestSecureString -PlainText 'chosen-value'

                $r = New-ADTestUser -AccountPassword $own -ExportPasswordFile -PassThru -Confirm:$false

                Should-Invoke New-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    (ConvertFrom-TestSecureString -SecureString $AccountPassword) -ceq 'chosen-value'
                }
                $r.GeneratedPassword | Should-BeNull
                $r.PasswordFile | Should-BeNull
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'writes the generated password to a file only under -ExportPasswordFile' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed

                $without = New-ADTestUser -PassThru -Confirm:$false
                Should-NotInvoke Export-TestPasswordDocumentation
                $with = New-ADTestUser -ExportPasswordFile -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $without.PasswordFile | Should-BeNull
                $with.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
            }
        }

        It 'keeps no password for a run that <Case>' -ForEach @(
            @{ Case = 'found every user there already'; Existing = $true; WhatIfRun = $false }
            @{ Case = 'was a -WhatIf'; Existing = $false; WhatIfRun = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Existing = $Existing; WhatIfRun = $WhatIfRun } {
                Set-TestUserSeed
                if ($Existing) {
                    Mock Get-ADUser {
                        [PSCustomObject]@{
                            SamAccountName = 'abyron'; DistinguishedName = 'CN=Ada Byron,DC=lab,DC=local'
                        }
                    }
                }

                $r = New-ADTestUser -ExportPasswordFile -PassThru -Confirm:$false -WhatIf:$WhatIfRun -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke New-ADUser
                $r.GeneratedPassword | Should-BeNull
                Should-NotInvoke Export-TestPasswordDocumentation
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        It 'keeps the password when <Case>, although it counted no user as created' -Tag 'Safety' -ForEach @(
            @{ Case = 'the answer to a creation was lost and the retry found the user'; Lost = $true; Skipped = 1 }
            @{ Case = 'a batch job failed'; Lost = $false; Skipped = 0 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Lost = $Lost; Skipped = $Skipped } {
                param($Lost, $Skipped)
                Set-TestUserSeed
                Mock Write-TestUserPasswordWarning { }
                $script:UserExists = $false
                if ($Lost) {
                    Mock New-ADUser { $script:UserExists = $true; throw 'This is likely a transient condition.' }
                    Mock Get-ADUser {
                        if ($Filter -like 'Name -eq*' -or $script:UserExists) {
                            [PSCustomObject]@{ DistinguishedName = 'CN=Ada Byron,DC=lab,DC=local' }
                        }
                    }
                } else {
                    Mock Start-Job {
                        $state = if ($Name -like 'UserBatch_*') { 'Failed' } else { 'Completed' }
                        [PSCustomObject]@{ Name = $Name; State = $state; Output = (& $ScriptBlock @ArgumentList) }
                    }
                }

                $r = New-ADTestUser -PassThru -Confirm:$false
                $r.CreatedUsers | Should-Be 0
                $r.SkippedUsers | Should-Be $Skipped
                $r.GeneratedPassword | Should-HaveType ([System.Security.SecureString])

                $script:UserExists = $false
                $null = New-ADTestUser -ExportPasswordFile -Confirm:$false -WarningAction SilentlyContinue
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
                $script:UserExists = $false
                $null = New-ADTestUser -Confirm:$false
                Should-Invoke Write-TestUserPasswordWarning -Times 1 -Exactly
            }
        }

        It 'asks about each user under -Confirm, and once about the managers, and leaves out who was declined' {
            # The runspace has none of this suite's mocks, so the directory is made of functions there.
            $run = Invoke-WithAnswer -Answer 'Yes', 'No', 'Yes', 'Yes' -Argument $script:Manifest -ScriptBlock {
                param($Manifest)
                Import-Module -Name $Manifest
                & (Get-Module -Name TestEnvironment) {
                    $script:Written = [System.Collections.Generic.List[string]]::new()
                    function script:Write-TestInformation { }
                    function script:Import-Module { }
                    function script:Get-ADTestDomain { @{ DNSName = 'lab.local'; DomainDN = 'DC=lab,DC=local' } }
                    function script:Select-ADTestSeedUser {
                        $rows = foreach ($pair in 'Ada>Grace', 'Grace>Ada', 'Alan>Ada') {
                            $name, $manager = $pair -split '>'
                            [PSCustomObject]@{
                                Name = $name; SamAccountName = $name; Manager = "CN=$manager"; Department = 'IT'
                                GivenName = ''; Surname = ''; mail = ''; UserPrincipalName = ''; Title = ''
                                OfficePhone = ''; MobilePhone = ''; Office = ''; StreetAddress = ''; City = ''
                                State = ''; PostalCode = ''; Description = ''; EmployeeID = ''
                                EmployeeType = ''; Enabled = 'TRUE'
                            }
                        }
                        [PSCustomObject]@{ Users = @($rows); ManagerAssignments = @($rows) }
                    }
                    function script:Start-Job {
                        param($Name, $ScriptBlock, $ArgumentList)
                        $output = & $ScriptBlock @ArgumentList
                        [PSCustomObject]@{ Name = $Name; State = 'Completed'; Output = $output }
                    }
                    function script:Receive-Job { param($Job) $Job.Output }
                    # Asks as the real one does, so a job that is tidied up without -Confirm:$false shows.
                    function script:Remove-Job {
                        [CmdletBinding(SupportsShouldProcess)]
                        param($Job, [switch]$Force)
                        $null = $PSCmdlet.ShouldProcess($Job.Name, "Remove-Job, force $Force")
                    }
                    function script:Get-ADOrganizationalUnit { }
                    function script:Get-ADUser {
                        param($Filter)
                        if ($Filter -match "^Name -eq '(.+)'$") {
                            [PSCustomObject]@{ DistinguishedName = "CN=$($Matches[1])" }
                        }
                    }
                    function script:New-ADUser { param($Name) $script:Written.Add("new $Name") }
                    function script:Set-ADUser {
                        param($Identity, $Manager)
                        $script:Written.Add("$Identity under $Manager")
                    }

                    $quiet = @{ WarningAction = 'SilentlyContinue' }
                    $result = New-ADTestUser -PassThru -Confirm @quiet
                    [PSCustomObject]@{ Created = $result.CreatedUsers; Written = $script:Written.ToArray() }
                }
            }

            $run.Question | Should-BeCollection -Count 4
            $run.Question[1] | Should-BeLikeString '*"Create AD User" on target "Grace"*'
            $run.Question[3] | Should-BeLikeString '*"Set the manager" on target "1 users"*'
            $run.Output[0].Created | Should-Be 2
            # Ada's manager and Grace were declined, which leaves Alan.
            $run.Output[0].Written | Should-BeCollection @('new Ada', 'new Alan', 'Alan under CN=Ada')
        }

        It 'keeps no password for a run in which every new user was declined' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Request-ADTestNewRow {
                    [PSCustomObject]@{ Approved = @(); Existing = @(); Declined = @($Row) }
                }

                $r = New-ADTestUser -ExportPasswordFile -PassThru -Confirm:$false

                $r.CreatedUsers | Should-Be 0
                $r.ManagersSet | Should-Be 0
                $r.GeneratedPassword | Should-BeNull
                Should-NotInvoke Start-Job
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'keeps no password when one user was there, one was declined and the last one has no unit' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Select-ADTestSeedUser {
                    $rows = foreach ($name in 'Ada', 'Grace', 'Alan') {
                        [PSCustomObject]@{
                            Name = $name; SamAccountName = $name; Manager = ''; Department = 'IT'; Enabled = 'TRUE'
                        }
                    }
                    [PSCustomObject]@{ Users = @($rows); ManagerAssignments = @() }
                }
                Mock Request-ADTestNewRow {
                    [PSCustomObject]@{ Existing = @($Row[0]); Declined = @($Row[1]); Approved = @($Row[2]) }
                }
                Mock Get-ADOrganizationalUnit {
                    Write-Error -Message 'not found' -Category ObjectNotFound -ErrorAction Stop
                }

                $r = New-ADTestUser -ExportPasswordFile -PassThru -Confirm:$false -WarningAction SilentlyContinue

                # The user who was there is counted, and nobody was created who has the password.
                $r.SkippedUsers | Should-Be 1
                $r.CreatedUsers | Should-Be 0
                $r.Errors | Should-BeCollection -Count 1
                $r.GeneratedPassword | Should-BeNull
                Should-NotInvoke New-ADUser
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'writes the password to the file it was given' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed

                $null = New-ADTestUser -ExportPasswordFile -ExportFilePath 'C:\pw\run.txt' -Confirm:$false -WarningAction SilentlyContinue

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ExclusiveFilter { $FilePath -eq 'C:\pw\run.txt' }
            }
        }

        It 'passes on an error from further down the pipeline as that error, not as its own' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                $caught = $null
                try {
                    New-ADTestUser -PassThru -Confirm:$false | ForEach-Object { throw 'consumer failed' }
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-Be 'consumer failed'
            }
        }

        It 'creates a user and sets a manager again when the first attempt lost its connection' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                $script:FailuresLeft = @{ 'New-ADUser' = 1; 'Set-ADUser' = 1 }

                $r = New-ADTestUser -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestUserResult'

                @($r.Errors) | Should-BeCollection -Count 0
                $r.CreatedUsers | Should-Be 1
                $r.ManagersSet | Should-Be 1
                Should-Invoke New-ADUser -Times 2 -Exactly -ParameterFilter { $Server -eq 'dc01.lab.local' }
                Should-Invoke Set-ADUser -Times 2 -Exactly -ParameterFilter { $Server -eq 'dc01.lab.local' }
            }
        }

        It 'looks the manager up again when the lookup lost its connection, and does not call it missing' {
            # A failed lookup writes a non-terminating error and answers nothing, as a manager who
            # is not there does.
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                $script:LookupFailuresLeft = 1
                Mock Get-ADUser {
                    if ($Filter -notlike 'Name -eq*') { return }
                    if ($script:LookupFailuresLeft -gt 0) {
                        $script:LookupFailuresLeft--
                        Write-Error ('A connection to the directory on which to process the request was ' +
                            'unavailable. This is likely a transient condition.')
                        return
                    }
                    [PSCustomObject]@{ DistinguishedName = 'CN=Grace Hopper,DC=lab,DC=local' }
                }

                $r = New-ADTestUser -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection -Count 0
                $r.ManagersSet | Should-Be 1
            }
        }

    }

    Context 'Error Handling' {

        It 'leaves jobs alone that a caller keeps under the name of one of its own lists' {
            # The seed data cannot be read, so the manager pass is never reached. A list that is
            # assigned only there would be the caller's one, and its jobs would be stopped.
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Select-ADTestSeedUser { throw 'The seed data cannot be read.' }
                Mock Stop-Job -RemoveParameterType Job { }
                $managerJobs = [System.Collections.Generic.List[object]]::new()
                $managerJobs.Add([PSCustomObject]@{ Name = 'a job of the caller'; State = 'Running' })
                $processingJobs = [System.Collections.Generic.List[object]]::new()
                $processingJobs.Add([PSCustomObject]@{ Name = 'another one'; State = 'Running' })

                { New-ADTestUser -Confirm:$false } | Should-Throw -ExceptionMessage '*seed data cannot be read*'

                $managerJobs | Should-BeCollection -Count 1
                $processingJobs | Should-BeCollection -Count 1
                Should-NotInvoke Stop-Job
                Should-NotInvoke Remove-Job
            }
        }

        It 'has written the password when <Case> ends the step after users were created' -ForEach @(
            @{ Case = 'the manager pass'; FailingJob = 'ManagerBatch_*' }
            @{ Case = 'a later user batch'; FailingJob = 'UserBatch_2' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ FailingJob = $FailingJob } {
                Set-TestUserSeed
                Mock Select-ADTestSeedUser {
                    $rows = foreach ($name in 'Ada Byron', 'Grace Hopper') {
                        [PSCustomObject]@{ Name = $name; SamAccountName = $name.Replace(' ', '.'); Manager = 'CN=Grace Hopper'; Department = 'IT'; Enabled = 'TRUE' }
                    }
                    [PSCustomObject]@{ Users = @($rows); ManagerAssignments = @($rows) }
                }
                Mock Stop-Job -RemoveParameterType Job { }
                $script:FailingJobName = $FailingJob
                Mock Start-Job {
                    if ($Name -like $script:FailingJobName) { throw 'The job could not be started.' }
                    [PSCustomObject]@{ Name = $Name; State = 'Completed'; Output = (& $ScriptBlock @ArgumentList) }
                }

                { New-ADTestUser -BatchSize 1 -ExportPasswordFile -Confirm:$false -WarningAction SilentlyContinue } |
                    Should-Throw -ExceptionMessage '*could not be started*'

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
            }
        }

        It 'says once that the password is lost when the manager pass fails and <Case>' -ForEach @(
            @{ Case = 'the result was to hold it'; PassThru = $true }
            @{ Case = 'no result was asked for'; PassThru = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ PassThru = $PassThru } {
                Set-TestUserSeed
                Mock Stop-Job -RemoveParameterType Job { }
                Mock Write-TestUserPasswordWarning { }
                Mock Start-Job {
                    if ($Name -like 'ManagerBatch_*') { throw 'The job could not be started.' }
                    [PSCustomObject]@{ Name = $Name; State = 'Completed'; Output = (& $ScriptBlock @ArgumentList) }
                }

                { New-ADTestUser -PassThru:$PassThru -Confirm:$false } |
                    Should-Throw -ExceptionMessage '*could not be started*'

                Should-Invoke Write-TestUserPasswordWarning -Times 1 -Exactly
            }
        }

        It 'skips a user whose unit does not exist, and creates the others, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Set-TestUserSeed
                Mock Select-ADTestSeedUser {
                    $rows = foreach ($name in 'Ada Byron', 'Grace Hopper') {
                        [PSCustomObject]@{
                            Name = $name; SamAccountName = $name.Replace(' ', '.'); Manager = 'CN=Alan Turing'
                            Department = $name.Split(' ')[0]; Enabled = 'TRUE'
                        }
                    }
                    [PSCustomObject]@{ Users = @($rows); ManagerAssignments = @($rows) }
                }
                # The unit of the first user is not there, and a lost connection hides that at first.
                $script:FailuresLeft = @{ 'Get-ADOrganizationalUnit' = 1 }
                Mock Get-ADOrganizationalUnit {
                    & $script:FailOnce 'Get-ADOrganizationalUnit'
                    Write-Error -Message 'not found' -Category ObjectNotFound -ErrorAction Stop
                } -ParameterFilter { $Identity -like 'OU=Ada,*' }

                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $r = New-ADTestUser @runArgs -WarningVariable warned -WarningAction SilentlyContinue

                $said = ('OU not found: OU=Ada,OU=Users,OU=ZZ-TEST-TestData,DC=lab,DC=local. Skipping user ' +
                    'creation for Ada Byron. Please ensure OU structure is created first.')
                @($r.Errors) | Should-BeCollection @($said)
                @($warned | Where-Object { "$_" -ceq $said }) | Should-BeCollection -Count 1
                $r.CreatedUsers | Should-Be 1
                $r.ManagersSet | Should-Be 1
                Should-Invoke New-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $Path -eq 'OU=Grace,OU=Users,OU=ZZ-TEST-TestData,DC=lab,DC=local'
                }
                Should-Invoke Set-ADUser -Times 1 -Exactly -ExclusiveFilter { $Identity -eq 'Grace.Hopper' }
            }
        }

        It 'keeps no password for a run in which no user has a unit' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Write-TestUserPasswordWarning { }
                Mock Select-ADTestSeedUser {
                    $rows = foreach ($name in 'Ada', 'Grace') {
                        [PSCustomObject]@{
                            Name = $name; SamAccountName = $name; Manager = ''; Department = 'IT'; Enabled = 'TRUE'
                        }
                    }
                    [PSCustomObject]@{ Users = @($rows); ManagerAssignments = @() }
                }
                Mock Get-ADOrganizationalUnit {
                    Write-Error -Message 'not found' -Category ObjectNotFound -ErrorAction Stop
                }

                # One job at a time, so that the first is received while the second waits for its place.
                $runArgs = @{
                    PassThru = $true; ExportPasswordFile = $true; Confirm = $false
                    BatchSize = 1; ThrottleLimit = 1
                }
                $r = New-ADTestUser @runArgs -WarningAction SilentlyContinue

                @($r.Errors) | Should-BeCollection -Count 2
                $r.CreatedUsers | Should-Be 0
                $r.GeneratedPassword | Should-BeNull
                $r.PasswordFile | Should-BeNull
                Should-NotInvoke New-ADUser
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'keeps no password when only the retry finds that no user has a unit' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Write-TestUserPasswordWarning { }
                $script:UnitAsked = 0
                Mock Get-ADOrganizationalUnit {
                    $script:UnitAsked++
                    if ($script:UnitAsked -eq 1) { throw 'This is likely a transient condition.' }
                    Write-Error -Message 'not found' -Category ObjectNotFound -ErrorAction Stop
                }

                $runArgs = @{ PassThru = $true; ExportPasswordFile = $true; Confirm = $false }
                $r = New-ADTestUser @runArgs -WarningAction SilentlyContinue

                $script:UnitAsked | Should-Be 2
                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString 'OU not found: *'
                $r.CreatedUsers | Should-Be 0
                $r.GeneratedPassword | Should-BeNull
                $r.PasswordFile | Should-BeNull
                Should-NotInvoke New-ADUser
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'previews every user of a domain that has no unit yet, and counts none as created' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Request-ADTestNewRow {
                    [PSCustomObject]@{ Approved = @(); Existing = @(); Declined = @() }
                }
                Mock Get-ADOrganizationalUnit {
                    Write-Error -Message 'not found' -Category ObjectNotFound -ErrorAction Stop
                }

                $r = New-ADTestUser -PassThru -WhatIf

                Should-Invoke Request-ADTestNewRow -Times 1 -Exactly -ExclusiveFilter {
                    $Row.SamAccountName -eq 'abyron' -and $ObjectClass -eq 'user'
                }
                $r.CreatedUsers | Should-Be 0
                @($r.Errors) | Should-BeCollection -Count 0
                Should-NotInvoke Start-Job
                Should-NotInvoke New-ADUser
                Should-NotInvoke Set-ADUser
            }
        }

        It 'ends before it starts a job when it cannot read which users are there' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Get-ADUser { throw 'Access is denied' }

                { New-ADTestUser -Confirm:$false -ErrorAction Continue } |
                    Should-Throw -ExceptionMessage '*which users are there already: Access is denied'

                Should-NotInvoke Start-Job
            }
        }

        It 'creates no user outside the seed when the OU cannot be read' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Get-ADOrganizationalUnit { throw 'The server is not operational' }

                $r = New-ADTestUser -PassThru -Confirm:$false

                Should-NotInvoke New-ADUser
                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString 'User creation error for Ada Byron: *not operational*'
            }
        }
    }
}
