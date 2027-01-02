#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    New-ADTestDevice creates its computers on background jobs. Here Start-Job is mocked with a body
    that runs the job's script block in this session, so what the block does is tested against
    mocked directory cmdlets. What a real job cannot see - module scope - is the contract suite's.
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
            'JobArguments', 'LookupFailuresLeft', 'Made', 'NewOwnerFailuresLeft', 'OwnerFailuresLeft'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'New-ADTestDevice' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Write-Progress { }
            Mock Start-Sleep { }
            Mock Get-ADTestDomain { @{ DNSName = 'lab.local'; DomainDN = 'DC=lab,DC=local'; ForestDN = 'DC=lab,DC=local' } }
            Mock Import-Csv {
                foreach ($name in 'WS-01', 'WS-02') {
                    [PSCustomObject]@{
                        DeviceName = $name; DeviceType = 'Workstation'; AssignedUser = 'Ada Byron'; Office = 'Oslo'
                        Description = 'A workstation'; OperatingSystem = ''; SerialNumber = ''; AssetTag = ''
                        Manufacturer = ''; Model = ''; Department = ''; Enabled = 'TRUE'
                    }
                }
            }

            Mock Start-Job {
                $script:JobArguments = $ArgumentList
                [PSCustomObject]@{ Name = $Name; State = 'Completed'; Output = (& $ScriptBlock @ArgumentList) }
            }
            Mock Receive-Job -RemoveParameterType Job { $Job.Output }
            Mock Remove-Job -RemoveParameterType Job { }

            Mock Import-Module { }
            Mock Get-ADObject { @() }
            Mock Set-ADObject { }
            Mock Get-ADOrganizationalUnit { [PSCustomObject]@{ Name = 'Workstations' } }
            Mock Get-ADUser { [PSCustomObject]@{ DistinguishedName = 'CN=Ada Byron,DC=lab,DC=local' } }
            $script:Made = [System.Collections.Generic.List[string]]::new()
            Mock Get-ADComputer { @($script:Made | Where-Object { $Filter -like "*'$_'*" }) }
            Mock New-ADComputer { $script:Made.Add($Name) }

            # Loses the connection as many times as a test asks, when the owner of WS-01 is written.
            $script:OwnerFailuresLeft = 0
            Mock Set-ADComputer {
                if ($ManagedBy -and $Identity -eq 'WS-01' -and $script:OwnerFailuresLeft -gt 0) {
                    $script:OwnerFailuresLeft--
                    throw ('A connection to the directory on which to process the request was unavailable. ' +
                        'This is likely a transient condition.')
                }
            }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:ADConnection = $null; Set-ADTestServerPin -Clear }
    }

    Context 'Core Functionality' {

        It 'passes on an error from further down the pipeline as that error, not as its own' {
            InModuleScope TestEnvironment {
                $caught = $null
                try {
                    New-ADTestDevice -PassThru -Confirm:$false | ForEach-Object { throw 'consumer failed' }
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-Be 'consumer failed'
            }
        }

        It 'creates every device with its owner' {
            InModuleScope TestEnvironment {
                $r = New-ADTestDevice -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestDeviceResult'

                $r.CreatedDevices | Should-Be 2
                @($r.Errors) | Should-BeCollection -Count 0
                Should-Invoke New-ADComputer -Times 2 -Exactly
                Should-Invoke Set-ADComputer -Times 2 -Exactly -ParameterFilter {
                    $ManagedBy -eq 'CN=Ada Byron,DC=lab,DC=local'
                }
            }
        }

        It 'sends the calls of a job to the controller the connection chose' {
            # The session's pin does not travel to a job, and discovery there handed back a
            # controller that was registered and switched off.
            InModuleScope TestEnvironment {
                $script:ADConnection = [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Server = 'dc01.lab.local' }

                $null = New-ADTestDevice -PassThru -Confirm:$false

                Should-Invoke New-ADComputer -Times 2 -Exactly -ParameterFilter { $Server -eq 'dc01.lab.local' }
            }
        }

        It 'lists a device whose owner is not seeded, and does not call it an error' {
            # -Tier Core leaves out every person the devices belong to.
            InModuleScope TestEnvironment {
                Mock Get-ADUser { }

                $r = New-ADTestDevice -PassThru -Confirm:$false

                $r.CreatedDevices | Should-Be 2
                @($r.OwnersNotFound) | Should-BeCollection @('WS-01', 'WS-02')
                @($r.Errors) | Should-BeCollection -Count 0
            }
        }

        It 'gives a device that exists the owner it lost, and counts it' {
            InModuleScope TestEnvironment {
                $script:Made.Add('ZZ-TEST-WS-01')
                Mock Get-ADUser { [PSCustomObject]@{ Name = 'Ada Byron'; DistinguishedName = 'CN=Ada Byron,DC=lab,DC=local'; adminDescription = 'ZZ-TEST-seed' } }
                Mock Get-ADObject -ParameterFilter { $LDAPFilter -eq '(objectClass=computer)' } {
                    [PSCustomObject]@{ Name = 'ZZ-TEST-WS-01'; DistinguishedName = 'CN=ZZ-TEST-WS-01,DC=lab,DC=local'; managedBy = $null; adminDescription = 'ZZ-TEST-seed' }
                }

                $r = New-ADTestDevice -PassThru -Confirm:$false

                $r.OwnersUpdated | Should-Be 1
                $r.SkippedDevices | Should-Be 1
                Should-Invoke Set-ADObject -Times 1 -Exactly -ParameterFilter {
                    $Identity -like 'CN=ZZ-TEST-WS-01,*' -and $Replace['managedBy'] -eq 'CN=Ada Byron,DC=lab,DC=local'
                }
            }
        }

        It 'counts the owner of a device that exists when the second attempt writes it, and no other' {
            InModuleScope TestEnvironment {
                # WS-01 exists, and its owner is lost once. WS-02 is made by this run and loses its own.
                $script:Made.Add('ZZ-TEST-WS-01')
                Mock Get-ADUser { [PSCustomObject]@{ Name = 'Ada Byron'; DistinguishedName = 'CN=Ada Byron,DC=lab,DC=local'; adminDescription = 'ZZ-TEST-seed' } }
                Mock Get-ADObject -ParameterFilter { $LDAPFilter -eq '(objectClass=computer)' } {
                    [PSCustomObject]@{ Name = 'ZZ-TEST-WS-01'; DistinguishedName = 'CN=ZZ-TEST-WS-01,DC=lab,DC=local'; managedBy = $null; adminDescription = 'ZZ-TEST-seed' }
                }
                Mock Set-ADObject { throw 'Unable to contact the server.' }
                $script:NewOwnerFailuresLeft = 1
                Mock Set-ADComputer -ParameterFilter { $ManagedBy -and $Identity -eq 'WS-02' } {
                    if ($script:NewOwnerFailuresLeft -gt 0) {
                        $script:NewOwnerFailuresLeft--
                        throw 'Unable to contact the server.'
                    }
                }

                $r = New-ADTestDevice -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection -Count 0
                Should-Invoke Set-ADComputer -Times 1 -Exactly -ParameterFilter { $ManagedBy -and $Identity -eq 'WS-01' }
                Should-Invoke Set-ADComputer -Times 2 -Exactly -ParameterFilter { $ManagedBy -and $Identity -eq 'WS-02' }
                $r.OwnersUpdated | Should-Be 1
                $r.CreatedDevices | Should-Be 1
            }
        }

        It 'writes the owner again when the first attempt lost its connection' {
            InModuleScope TestEnvironment {
                $script:OwnerFailuresLeft = 1

                $r = New-ADTestDevice -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection -Count 0
                $r.CreatedDevices | Should-Be 2
                Should-Invoke New-ADComputer -Times 2 -Exactly
                Should-Invoke Set-ADComputer -Times 2 -Exactly -ParameterFilter { $ManagedBy -and $Identity -eq 'WS-01' }
                Should-Invoke Set-ADComputer -Times 1 -Exactly -ParameterFilter { $ManagedBy -and $Identity -eq 'WS-02' }
            }
        }

        It 'looks the owner up again when the lookup lost its connection, and does not call it unseeded' {
            # A lookup that fails writes a non-terminating error and answers nothing, which is
            # what an owner that is not seeded answers too.
            InModuleScope TestEnvironment {
                $script:LookupFailuresLeft = 1
                Mock Get-ADUser {
                    if ($script:LookupFailuresLeft -gt 0) {
                        $script:LookupFailuresLeft--
                        Write-Error ('A connection to the directory on which to process the request was ' +
                            'unavailable. This is likely a transient condition.')
                        return
                    }
                    [PSCustomObject]@{ DistinguishedName = 'CN=Ada Byron,DC=lab,DC=local' }
                }

                $r = New-ADTestDevice -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection -Count 0
                @($r.OwnersNotFound) | Should-BeCollection -Count 0
                Should-Invoke Set-ADComputer -Times 2 -Exactly -ParameterFilter {
                    $ManagedBy -eq 'CN=Ada Byron,DC=lab,DC=local'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'keeps the error when the second attempt loses its connection too' {
            InModuleScope TestEnvironment {
                $script:OwnerFailuresLeft = 2

                $r = New-ADTestDevice -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString 'Managed by error for WS-01: *transient condition*'
            }
        }

        It 'creates the devices and reports it when the owners of existing ones cannot be read, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-ADObject { throw 'Access is denied' }

                $r = New-ADTestDevice -PassThru -Confirm:$false -ErrorAction $Preference

                $r.CreatedDevices | Should-Be 2
                @($r.Errors) | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString 'Could not compare the owners*OU=Devices: Access is denied'
            }
        }

        It 'reports a device whose OU cannot be read, and creates nothing for it, <Case>' -ForEach @(
            @{ Case = 'in a seed'; Preview = $false }
            @{ Case = 'in a preview'; Preview = $true }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preview = $Preview } {
                param($Preview)
                Mock Get-ADOrganizationalUnit { throw 'Access is denied' }

                $r = New-ADTestDevice -PassThru -Confirm:$false -WhatIf:$Preview

                $r.CreatedDevices | Should-Be 0
                @($r.Errors) | Should-BeCollection -Count 2
                $r.Errors[0] | Should-BeLikeString 'OU check error for WS-01: *Access is denied'
                Should-NotInvoke New-ADComputer
            }
        }

        Context 'A domain whose OU for a device does not exist' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit {
                        $exception = [System.InvalidOperationException]::new('Directory object not found')
                        $category = [System.Management.Automation.ErrorCategory]::ObjectNotFound
                        throw [System.Management.Automation.ErrorRecord]::new(
                            $exception, 'Missing', $category, $Identity)
                    }
                }
            }

            It 'counts every device in a preview, and calls none a failure' {
                InModuleScope TestEnvironment {
                    $output = @(New-ADTestDevice -PassThru -WhatIf 3>&1)
                    $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                    $r = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                    $r.CreatedDevices | Should-Be 2
                    @($r.Errors) | Should-BeCollection -Count 0
                    $warnings | Should-BeCollection -Count 0
                    Should-NotInvoke New-ADComputer
                }
            }

            It 'creates nothing and names the device and its OU, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    $output = @(New-ADTestDevice -PassThru -Confirm:$false -ErrorAction $Preference 3>&1)
                    $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                    $r = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                    $r.CreatedDevices | Should-Be 0
                    @($r.Errors) | Should-BeCollection -Count 2
                    $r.Errors[0] | Should-BeLikeString 'OU not found: OU=Workstations,OU=Devices,*WS-01*'
                    $r.Errors[1] | Should-BeLikeString 'OU not found: OU=Workstations,OU=Devices,*WS-02*'
                    @($warnings | ForEach-Object { $_.Message }) | Should-BeCollection @($r.Errors)
                    Should-NotInvoke New-ADComputer
                }
            }

            It 'names a device whose batch came back while the next one waited for its place' {
                # Two devices in one batch never meet the loop that waits for a free place, which is where
                # most batches of a real seed come back.
                InModuleScope TestEnvironment {
                    $runArgs = @{ PassThru = $true; Confirm = $false; BatchSize = 1; ThrottleLimit = 1 }
                    $r = New-ADTestDevice @runArgs -WarningAction SilentlyContinue

                    @($r.Errors) | Should-BeCollection -Count 2
                    Should-NotInvoke New-ADComputer
                }
            }

            It 'names a device whose missing OU only the second attempt found' {
                InModuleScope TestEnvironment {
                    $script:LookupFailuresLeft = 1
                    Mock Get-ADComputer {
                        if ($Filter -like '*WS-01*' -and $script:LookupFailuresLeft -gt 0) {
                            $script:LookupFailuresLeft--
                            throw 'Unable to contact the server.'
                        }
                    }

                    $r = New-ADTestDevice -PassThru -Confirm:$false -WarningAction SilentlyContinue

                    @($r.Errors) | Should-BeCollection -Count 2
                    @($r.Errors | Where-Object { $_ -like 'OU not found:*WS-01*' }) | Should-BeCollection -Count 1
                    Should-NotInvoke New-ADComputer
                }
            }
        }
    }
}
