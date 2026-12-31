#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The licence step is designed to produce one refusal: Owen has no usage location, and Entra
    refuses every licence for him. That refusal is the result, not an error, or every seed would
    report a failed step. A group that already holds the licence is a re-run, not a failure.
    Every other refusal is an error the seed counts.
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
            'GroupAnswer', 'RefusedUser'
        )
    }
}

Describe 'Set-EntraLicense' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.microsoft.com' } }
            Mock Write-TestProgress { }
            Mock Resolve-EntraSeededId { "id-$Key" }
            $script:GroupAnswer = $null
            $script:RefusedUser = 'ofitzgerald'
            Mock Invoke-EntraRequest {
                if ($Path -eq '/subscribedSkus') {
                    $units = [PSCustomObject]@{ enabled = 10 }
                    return [PSCustomObject]@{
                        value = @([PSCustomObject]@{
                                skuId = 'sku-1'; skuPartNumber = 'FLOW_FREE'; prepaidUnits = $units; consumedUnits = 1
                            })
                    }
                }
                if ($Path -like '/groups/*' -and $script:GroupAnswer) { throw $script:GroupAnswer }
                if ($Path -eq "/users/id-$($script:RefusedUser)/assignLicense") {
                    throw ('Graph POST failed with HTTP 400: Request_BadRequest: License assignment cannot ' +
                        'be done for user with invalid usage location.')
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'records the refusal it was designed to produce, and writes no error for it' {
            InModuleScope TestEnvironment {
                $output = @(Set-EntraLicense -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 0
                $owen = @($output | Where-Object { $_.PSObject.Properties['Target'] -and $_.Target -eq 'ofitzgerald' })
                $owen | Should-BeCollection -Count 1
                $owen[0].Succeeded | Should-BeFalse
            }
        }

        It 'counts a group that already holds the licence as assigned' {
            InModuleScope TestEnvironment {
                $script:GroupAnswer = 'Graph POST failed with HTTP 400: Request_BadRequest: No update in the group licenses.'

                $output = @(Set-EntraLicense -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $group = @($output | Where-Object { $_.PSObject.Properties['TargetType'] -and $_.TargetType -eq 'Group' })
                $group | Should-BeCollection -Count 1
                $group[0].Succeeded | Should-BeTrue
            }
        }

        It 'warns, and writes no error, when no subscribed SKU has a free unit' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    $units = [PSCustomObject]@{ enabled = 10 }
                    [PSCustomObject]@{
                        value = @([PSCustomObject]@{
                                skuId = 'sku-1'; skuPartNumber = 'FLOW_FREE'; prepaidUnits = $units; consumedUnits = 10
                            })
                    }
                } -ParameterFilter { $Path -eq '/subscribedSkus' }

                $output = @(Set-EntraLicense -PassThru -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                $output | Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString 'No subscribed SKU has a free unit*'
                Should-Invoke -CommandName Invoke-EntraRequest -Times 0 -Exactly -ParameterFilter { $Method -ne 'GET' }
            }
        }

        It 'writes an error for a licence group and users that were not seeded, and only warns under -WhatIf' {
            InModuleScope TestEnvironment {
                Mock Resolve-EntraSeededId { }

                $output = @(Set-EntraLicense -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 3
                $output | Should-All { $_.FullyQualifiedErrorId -like 'EntraLicenseTargetNotFound,*' }
                @($output.TargetObject) | Should-BeCollection @('lic-powerbi', 'praghunathan', 'ofitzgerald')
                Should-Invoke Invoke-EntraRequest -Times 0 -Exactly -ParameterFilter { $Method -ne 'GET' }

                $warnArgs = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $output = @(Set-EntraLicense -PassThru -WhatIf -ErrorAction Continue @warnArgs 2>&1)

                $output | Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 3
            }
        }

    }

    Context 'Error Handling' {

        It 'makes the assignment that it can when one user was not seeded, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Resolve-EntraSeededId -ParameterFilter { $Key -eq 'praghunathan' } { }

                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    Set-EntraLicense -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 3
                @($received[0..1].Target) | Should-BeCollection @('lic-powerbi', 'ofitzgerald')
                $received[2].TargetObject | Should-Be 'praghunathan'
            }
        }

        It 'makes the other assignments when <Refused> cannot be looked up, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Preference = $preference
                    Refused = 'lic-powerbi'
                    Message = ('Could not look up the seeded licence group, so no group-based assignment ' +
                        'was made: *')
                }
                @{
                    Preference = $preference
                    Refused = 'praghunathan'
                    Message = ("Could not look up seeded user 'praghunathan', so it was given no direct " +
                        'licence: *')
                }
            }
        ) {
            $parameters = @{ Refused = $Refused; Message = $Message; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Refused, $Message, $Preference)
                $refusedKey = $Refused
                Mock Resolve-EntraSeededId { throw 'HTTP 503 from Graph' } -ParameterFilter {
                    $Key -eq $refusedKey
                }
                $runArgs = @{
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                    WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    Set-EntraLicense @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                $others = @('lic-powerbi', 'praghunathan', 'ofitzgerald' | Where-Object { $_ -ne $Refused })
                @($received[0..1].Target) | Should-BeCollection $others
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraLicenseTargetLookupFailed,*'
                "$($received[2])" | Should-BeLikeString $Message
                "$($received[2])" | Should-BeLikeString '*HTTP 503 from Graph'
                # Nobody knows whether it exists, so nothing says that it does not.
                $warnings | Should-BeCollection -Count 0
            }
        }

        It 'makes the other assignments when Entra refuses <Refused>, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Preference = $preference
                    Refused = 'lic-powerbi'
                    Path = '/groups/id-lic-powerbi/assignLicense'
                }
                @{
                    Preference = $preference
                    Refused = 'praghunathan'
                    Path = '/users/id-praghunathan/assignLicense'
                }
            }
        ) {
            $parameters = @{ Refused = $Refused; RefusedPath = $Path; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Refused, $RefusedPath, $Preference)
                $pathToRefuse = $RefusedPath
                Mock Invoke-EntraRequest { throw 'Authorization_RequestDenied' } -ParameterFilter {
                    $Path -eq $pathToRefuse
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    Set-EntraLicense @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $errors = @($received | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                $errors[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraLicenseNotAssigned,*'
                $errors[0].TargetObject | Should-Be $Refused
                $received[$received.Count - 1] | Should-BeSame $errors[0]
                # A direct assignment that failed is in the result as well, a group assignment is not.
                $made = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $expected = @('lic-powerbi', 'praghunathan', 'ofitzgerald' |
                        Where-Object { $_ -ne $Refused -or $_ -ne 'lic-powerbi' })
                @($made.Target) | Should-BeCollection $expected
            }
        }

        It 'reports the same refusal for a user it was not designed for as an error' {
            InModuleScope TestEnvironment {
                $script:RefusedUser = 'praghunathan'

                $output = @(Set-EntraLicense -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString "*'praghunathan' failed*usage location*"
            }
        }

        It 'reports any other refusal of the group assignment as an error' {
            InModuleScope TestEnvironment {
                $script:GroupAnswer = 'Graph POST failed with HTTP 403: Authorization_RequestDenied'

                $output = @(Set-EntraLicense -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString 'Group licence assignment failed*Authorization_RequestDenied*'
            }
        }
    }
}
