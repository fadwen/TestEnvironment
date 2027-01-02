#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    New-ADTestOUStructure creates the tree everything else is placed in. A part of it that failed
    has to reach New-ADEnvironment under the name every step uses for its failures.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-ADTestOUStructure' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Get-ADTestDomain {
                @{ DNSName = 'lab.local'; DomainDN = 'DC=lab,DC=local'; ForestDN = 'DC=lab,DC=local' }
            }
            Mock New-ADTestOU { [PSCustomObject]@{ Action = 'Created'; Message = '' } }
        }
    }

    Context 'Core Functionality' {

        It 'reports no error for a tree that was created' {
            InModuleScope TestEnvironment {
                $r = New-ADTestOUStructure -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestOUStructureResult'

                $r.Created | Should-ContainCollection @('Devices\Printers')
                @($r.Errors) | Should-BeCollection -Count 0
            }
        }

        It 'names the domain, and announces each kind of unit once' {
            InModuleScope TestEnvironment {
                $output = @(New-ADTestOUStructure -Confirm:$false -Verbose 4>&1)

                @($output | Where-Object { "$_" -like 'Detected domain: *' }).Message |
                    Should-Be 'Detected domain: lab.local (DN: DC=lab,DC=local)'
                foreach ($said in 'main TestData OU', 'Groups category sub-OUs', 'Device type sub-OUs',
                    'department sub-OUs') {
                    Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                        $Message -eq "Creating $said..."
                    }
                }
            }
        }

        It 'does not try the units in one that the caller declined' {
            InModuleScope TestEnvironment {
                # What New-ADTestOU answers when its ShouldProcess says no, which under -Confirm is the caller.
                Mock New-ADTestOU { @{ Success = $true; Action = 'WhatIf'; Message = '' } } -ParameterFilter {
                    $Name -eq 'Groups'
                }

                $output = @(New-ADTestOUStructure -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                @($output[0].Errors) | Should-BeCollection -Count 0
                $output[0].Created | Should-ContainCollection @('Users', 'Devices\Printers')
                Should-NotInvoke New-ADTestOU -ParameterFilter { $Path -like 'OU=Groups,*' }
            }
        }

        It 'previews every unit under -WhatIf, those in one that does not exist too' {
            InModuleScope TestEnvironment {
                Mock New-ADTestOU { @{ Success = $true; Action = 'WhatIf'; Message = '' } }

                New-ADTestOUStructure -WhatIf

                Should-Invoke New-ADTestOU -Times 6 -Exactly -ParameterFilter { $Path -like 'OU=Groups,*' }
            }
        }

        It 'makes each parent before the units in it, and a unit for each department' {
            InModuleScope TestEnvironment {
                Mock New-ADTestOU { @{ Action = 'Skipped'; Message = '' } }

                $r = New-ADTestOUStructure -PassThru -Confirm:$false

                $dataFile = Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADUsers.csv'
                $departments = @(Import-Csv -LiteralPath $dataFile | ForEach-Object { $_.Department } |
                        Where-Object { $_ } | Sort-Object -Unique)
                $departments.Count | Should-BeGreaterThan 5
                @($r.Skipped).Count | Should-Be (15 + $departments.Count)
                $r.Skipped[0] | Should-Be $script:ADTestRootName
                foreach ($label in $r.Skipped | Where-Object { $_.Contains('\') }) {
                    $r.Skipped.IndexOf($label.Split('\')[0]) | Should-BeLessThan $r.Skipped.IndexOf($label)
                }
                Should-Invoke New-ADTestOU -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'Printers' -and $Path -eq "OU=Devices,OU=$($script:ADTestRootName),DC=lab,DC=local"
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'passes on an error from further down the pipeline as that error, not as its own' {
            InModuleScope TestEnvironment {
                $caught = $null
                try {
                    New-ADTestOUStructure -PassThru -Confirm:$false | ForEach-Object { throw 'consumer failed' }
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-Be 'consumer failed'
            }
        }

        It 'tries every other unit, then writes the result and the error, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                # The real New-ADTestOU over a domain that refuses one unit.
                Mock Get-ADOrganizationalUnit { }
                Mock New-ADOrganizationalUnit { }
                Mock New-ADOrganizationalUnit { Write-Error 'access denied' } -ParameterFilter {
                    $Name -eq 'Printers'
                }
                $unitCommand = Get-Command -Name New-ADTestOU -CommandType Function
                $original = $unitCommand.ScriptBlock
                Mock New-ADTestOU { & $original @PesterBoundParameters }

                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-ADTestOUStructure -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 2
                $message = "Devices\Printers: Failed to create OU 'Printers': access denied"
                @($received[0].Errors) | Should-BeCollection @($message)
                @($received[0].Failed) | Should-BeCollection @($message)
                $received[0].Created | Should-ContainCollection @('Devices\Mobile', 'ServiceAccounts')
                $received[1].FullyQualifiedErrorId | Should-Be 'ADTestOUNotCreated,New-ADTestOUStructure'
                "$($received[1])" | Should-Be $message
            }
        }

        It 'tries no unit in one that failed, says so, and goes on beside it' {
            InModuleScope TestEnvironment {
                Mock New-ADTestOU -ParameterFilter { $Name -eq 'Groups' } {
                    @{
                        Action = 'Failed'; Message = "access denied.`r`n"
                        DistinguishedName = 'OU=Groups'; Exception = $null
                    }
                }

                $output = @(New-ADTestOUStructure -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                @($output[0].Errors) |
                    Should-BeCollection @('Groups: access denied. The units in it were not tried.')
                @($output[0].Created | Where-Object { $_ -like 'Groups*' }) | Should-BeCollection @()
                $output[0].Created | Should-ContainCollection @('Users', 'Devices\Printers')
                Should-NotInvoke New-ADTestOU -ParameterFilter { $Path -like 'OU=Groups,*' }
            }
        }

        It 'makes the units in one that could not be looked up, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                # The real New-ADTestOU over a domain that loses the connection for one lookup.
                Mock New-ADOrganizationalUnit { }
                Mock Get-ADOrganizationalUnit { }
                Mock Get-ADOrganizationalUnit { Write-Error 'connection unavailable' } -ParameterFilter {
                    "$Filter" -like '*''OU=Users,*'
                }
                $unitCommand = Get-Command -Name New-ADTestOU -CommandType Function
                $original = $unitCommand.ScriptBlock
                Mock New-ADTestOU { & $original @PesterBoundParameters }

                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-ADTestOUStructure -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 2
                $message = ("Users: Could not look up OU 'Users', so it is not known whether it exists: " +
                    'connection unavailable')
                @($received[0].Errors) | Should-BeCollection @($message)
                @($received[0].Created | Where-Object { $_ -like 'Users\*' }).Count | Should-BeGreaterThan 5
                $received[1].FullyQualifiedErrorId | Should-Be 'ADTestOULookupFailed,New-ADTestOUStructure'
                "$($received[1])" | Should-Be $message
            }
        }

        It 'ends with one error, and makes no unit, when <Missing>' -ForEach @(
            @{ Missing = 'the domain cannot be read'; Fault = 'Domain'; Reason = 'Unable to contact the server' }
            @{ Missing = 'ADUsers.csv is missing'; Fault = 'File'; Reason = 'ADUsers.csv' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Fault = $Fault; Reason = $Reason } {
                param($Fault, $Reason)
                Mock Test-ADTestPrerequisite { $true }
                if ($Fault -eq 'Domain') {
                    Mock Get-ADTestDomain { throw 'Unable to contact the server' }
                } else {
                    Mock Get-ADTestDataPath { 'TestDrive:' }
                }

                $throwArgs = @{
                    FullyQualifiedErrorId = 'ADTestOUStructureFailed,New-ADTestOUStructure'
                    ExceptionMessage = "Failed to create organizational structure: *$Reason*"
                }
                { New-ADTestOUStructure -PassThru -Confirm:$false } | Should-Throw @throwArgs
                Should-NotInvoke New-ADTestOU
            }
        }

        It 'names the root OU and the reason when the root cannot be created' {
            InModuleScope TestEnvironment {
                Mock New-ADTestOU -ParameterFilter { $Path -eq 'DC=lab,DC=local' } {
                    @{
                        Action = 'Failed'; Message = 'access denied'
                        DistinguishedName = 'OU=x'; Exception = $null
                    }
                }

                $output = @(New-ADTestOUStructure -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                @($output[0].Failed) | Should-BeCollection -Count 1
                $output[0].Failed[0] | Should-BeLikeString "$($script:ADTestRootName): access denied*"
                Should-Invoke New-ADTestOU -Times 1 -Exactly
            }
        }
    }
}
