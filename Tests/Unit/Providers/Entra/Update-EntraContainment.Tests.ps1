#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Containment is the seed's last step, and what it reports decides whether the seed calls
    itself failed. An object it tried to place and could not is an error. An object it was
    never allowed to try, under -WhatIf or a declined -Confirm, is not. A type whose
    administrative unit does not exist is an error as soon as it has objects to place.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestUnits'
        )
    }
}

Describe 'Update-EntraContainment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.microsoft.com' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' }
            }
            Mock Write-TestProgress { }

            # Two seeded users, one of them already in the unit.
            $script:TestUnits = @([PSCustomObject]@{ id = 'au-users'; displayName = 'ZZ-TEST-Users' })
            Mock Get-EntraSeededObject {
                switch ($Type) {
                    'AdministrativeUnits' { $script:TestUnits }
                    'Users' {
                        [PSCustomObject]@{ id = 'user-inside' }
                        [PSCustomObject]@{ id = 'user-outside' }
                    }
                }
            }
            Mock Invoke-EntraRequest { [PSCustomObject]@{ id = 'user-inside' } }
            Mock Add-EntraUnitMember { @($ObjectId).Count }
        }
    }

    Context 'Parameter Validation' {

        It 'rejects an object type that has no administrative unit' {
            InModuleScope TestEnvironment {
                { Update-EntraContainment -ObjectType 'Policies' } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Update-EntraContainment'
            }
        }
    }

    Context 'Core Functionality' {

        It 'places what is outside its unit and writes no error when all of it was placed' {
            InModuleScope TestEnvironment {
                $output = @(Update-EntraContainment -ObjectType Users -PassThru -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 1
                $output[0].Missing | Should-Be 1
                $output[0].Placed | Should-Be 1
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    @($ObjectId).Count -eq 1 -and $ObjectId[0] -eq 'user-outside'
                }
            }
        }

        It 'writes no error under -WhatIf for a placement it did not attempt' {
            InModuleScope TestEnvironment {
                $output = @(Update-EntraContainment -ObjectType Users -PassThru -WhatIf -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 1
                $output[0].Missing | Should-Be 1
                $output[0].Placed | Should-Be 0
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }

        It 'only warns under -WhatIf of an administrative unit that does not exist' {
            InModuleScope TestEnvironment {
                $script:TestUnits = @()

                $warnArgs = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $runArgs = @{ ObjectType = 'Users'; PassThru = $true; WhatIf = $true; ErrorAction = 'Continue' }
                $output = @(Update-EntraContainment @runArgs @warnArgs 2>&1)

                $output | Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" |
                    Should-BeLikeString "No seeded administrative unit called 'ZZ-TEST-Users' exists*"
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }

        It 'says nothing of a missing unit for a type that has no seeded objects' {
            InModuleScope TestEnvironment {
                $output = @(Update-EntraContainment -ObjectType Groups -PassThru -ErrorAction Continue 3>&1 2>&1)

                $output | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'reports objects it tried to place and could not as an error' {
            InModuleScope TestEnvironment {
                Mock Add-EntraUnitMember { 0 }

                $output = @(Update-EntraContainment -ObjectType Users -PassThru -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString 'Some objects could not be placed in their administrative unit.*'
                $results = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $results | Should-BeCollection -Count 1
                $results[0].Placed | Should-Be 0
            }
        }

        It 'reports a unit whose members could not be read as an error, and places nothing in it' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest { throw 'Authorization_RequestDenied' }

                $output = @(Update-EntraContainment -ObjectType Users -PassThru -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                "$($output[0])" |
                    Should-Be "Could not read the members of 'ZZ-TEST-Users': Authorization_RequestDenied"
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }

        It 'goes on past <Case>, and writes its error after the summary, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{ Case = 'a type whose listing was refused'; Fault = 'Listing'; Preference = $preference }
                @{ Case = 'a unit whose members could not be read'; Fault = 'Members'; Preference = $preference }
                @{ Case = 'a placement that ended in an error'; Fault = 'Placement'; Preference = $preference }
                @{ Case = 'a unit that does not exist'; Fault = 'Unit'; Preference = $preference }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Fault = $Fault; Preference = $Preference } {
                param($Fault, $Preference)
                $script:TestUnits = @(
                    [PSCustomObject]@{ id = 'au-users'; displayName = 'ZZ-TEST-Users' }
                    [PSCustomObject]@{ id = 'au-groups'; displayName = 'ZZ-TEST-Groups' }
                )
                Mock Get-EntraSeededObject { [PSCustomObject]@{ id = 'group-outside' } } -ParameterFilter {
                    $Type -eq 'Groups'
                }
                if ($Fault -eq 'Listing') {
                    Mock Get-EntraSeededObject { throw 'HTTP 503' } -ParameterFilter { $Type -eq 'Users' }
                } elseif ($Fault -eq 'Members') {
                    Mock Invoke-EntraRequest { throw 'HTTP 503' } -ParameterFilter { $Path -like '*/au-users/*' }
                } elseif ($Fault -eq 'Unit') {
                    $script:TestUnits = @($script:TestUnits | Where-Object { $_.id -ne 'au-users' })
                } else {
                    Mock Add-EntraUnitMember { throw 'HTTP 503' } -ParameterFilter { $UnitId -eq 'au-users' }
                }

                $output = [System.Collections.Generic.List[object]]::new()
                try {
                    Update-EntraContainment -ObjectType Users, Groups -PassThru -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $output.Add($_) }
                } catch {
                    $output.Add($_)
                }

                $output | Should-BeCollection -Count 2
                $output[0].ObjectType | Should-Be 'Groups'
                $output[0].Placed | Should-Be 1
                $output[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                $expected = @{
                    Listing = 'ReadError', '*HTTP 503'
                    Members = 'ReadError', '*HTTP 503'
                    Placement = 'WriteError', '*HTTP 503'
                    Unit = 'ObjectNotFound', "*'ZZ-TEST-Users' exists, so the 2 seeded Users are not contained*"
                }[$Fault]
                "$($output[1].CategoryInfo.Category)" | Should-Be $expected[0]
                "$($output[1])" | Should-BeLikeString $expected[1]
            }
        }
    }
}
