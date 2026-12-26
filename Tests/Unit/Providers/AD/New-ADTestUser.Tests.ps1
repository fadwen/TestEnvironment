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
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'FailOnce', 'FailuresLeft', 'LookupFailuresLeft'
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

        It 'falls back to the Users container only for an OU that is not there' {
            InModuleScope TestEnvironment {
                Set-TestUserSeed
                Mock Get-ADOrganizationalUnit { Write-Error -Message 'not found' -Category ObjectNotFound -ErrorAction Stop }

                $null = New-ADTestUser -PassThru -Confirm:$false

                Should-Invoke New-ADUser -Times 1 -Exactly -ParameterFilter { $Path -eq 'CN=Users,DC=lab,DC=local' }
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
