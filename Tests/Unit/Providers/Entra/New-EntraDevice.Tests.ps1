#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    A device Graph refuses, and an owner it refuses, are errors the seed counts as a failed
    step. A device that names an owner nobody seeded is a gap in the data the step warns about
    and goes on from, and an owner that is already set is a re-run.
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
            'TestCreateRefusal', 'TestExistingDevices', 'TestOwnerRefusal', 'TestSeededUsers'
        )
    }
}

Describe 'New-EntraDevice' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection {
                @{
                    TenantId = 'tenant-1'
                    GraphBaseUri = 'https://graph.microsoft.com'
                    AuthMode = 'Certificate'
                    DeviceSession = @{ AuthMode = 'DeviceCode'; GraphBaseUri = 'https://graph.microsoft.com' }
                }
            }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' }
            }
            Mock Write-TestProgress { }
            Mock Get-EntraSeedData {
                foreach ($row in @{ Key = 'laptop'; Owner = 'jnino' }, @{ Key = 'phone'; Owner = 'zmueller' }) {
                    [PSCustomObject]@{
                        Key = $row.Key; DisplayName = "Device $($row.Key)"; OperatingSystem = 'Windows'
                        OperatingSystemVersion = '10.0.26100'; IsCompliant = 'TRUE'; IsManaged = 'TRUE'
                        AccountEnabled = 'TRUE'; RegisteredOwner = $row.Owner; Tier = 'Core'; Purpose = 'x'
                    }
                }
            }
            $script:TestSeededUsers = @('jnino', 'zmueller')
            $script:TestExistingDevices = @()
            Mock Get-EntraSeededObject {
                switch ($Type) {
                    'Devices' {
                        foreach ($key in $script:TestExistingDevices) {
                            [PSCustomObject]@{ id = "found-$key"; displayName = "ZZ-TEST-Device $key" }
                        }
                    }
                    'AdministrativeUnits' { [PSCustomObject]@{ id = 'au-devices'; displayName = 'ZZ-TEST-Devices' } }
                    'Users' {
                        foreach ($key in $script:TestSeededUsers) {
                            [PSCustomObject]@{ id = "user-$key"; userPrincipalName = "ZZ-TEST-$key@lab.example.com" }
                        }
                    }
                }
            }
            Mock Add-EntraUnitMember { @($ObjectId).Count }

            # What Graph answers a create and an owner reference with; $null is success.
            $script:TestCreateRefusal = @{}
            $script:TestOwnerRefusal = $null
            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    $refusal = $null
                    if ($item.Url -eq '/devices') {
                        $refusal = $script:TestCreateRefusal[$item.Reference]
                    } else {
                        $refusal = $script:TestOwnerRefusal
                    }
                    [PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $item.Reference
                        Success = $null -eq $refusal
                        Status = if ($refusal) { 400 } else { 201 }
                        Body = if ($refusal) { $null } else { [PSCustomObject]@{ id = "id-$($item.Reference)" } }
                        Error = $refusal
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the devices, sets their owners and writes no error' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 2
                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    $Activity -eq 'Assigning device owners' -and @($Request).Count -eq 2
                }
            }
        }

        It 'takes an owner that is already set as set, and writes no error for it' {
            InModuleScope TestEnvironment {
                $script:TestOwnerRefusal = 'One or more added object references already exist for the following modified properties: ''registeredOwners''.'

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 2
            }
        }

        It 'warns, and writes no error, for a device whose owner was not seeded' {
            InModuleScope TestEnvironment {
                $script:TestSeededUsers = @('jnino')

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 2
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '1 device(s) named an owner that does not exist*'
            }
        }

        It 'sends nothing and writes no error under -WhatIf' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraDevice -PassThru -WhatIf -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 0
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
            }
        }

        It 'reuses the devices of an earlier run, and puts their owners and their unit back' {
            InModuleScope TestEnvironment {
                $script:TestExistingDevices = @('laptop', 'phone')

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 2
                (@($output | ForEach-Object { $_.Id } | Sort-Object) -join ',') | Should-Be 'found-laptop,found-phone'
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly -ParameterFilter { $Activity -eq 'Seeding devices' }
                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    $Activity -eq 'Assigning device owners' -and @($Request).Count -eq 2
                }
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 2 }
            }
        }

        It 'creates only the devices an earlier run did not' {
            InModuleScope TestEnvironment {
                $script:TestExistingDevices = @('laptop')

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    $Activity -eq 'Seeding devices' -and @($Request).Count -eq 1 -and $Request[0].Reference -eq 'phone'
                }
            }
        }

        It 'sends nothing under -WhatIf when the devices exist' {
            InModuleScope TestEnvironment {
                $script:TestExistingDevices = @('laptop', 'phone')

                $null = New-EntraDevice -WhatIf -ErrorAction Continue

                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'sends the creates and the owners on the signed-in session, and the rest on the app' {
            InModuleScope TestEnvironment {
                $null = New-EntraDevice -ErrorAction Stop

                Should-Invoke -CommandName Invoke-EntraBatch -Times 2 -Exactly -ParameterFilter {
                    $Connection.AuthMode -eq 'DeviceCode'
                }
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly -ParameterFilter {
                    $Connection.AuthMode -ne 'DeviceCode'
                }
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    $Connection.AuthMode -eq 'Certificate'
                }
            }
        }

        It 'ends with EntraDeviceNeedsSignIn and sends nothing under -ErrorAction <Preference> without a signed-in person' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; AuthMode = 'Certificate'; DeviceSession = $null } }

                $callArgs = @{ ErrorAction = $Preference }
                { New-EntraDevice @callArgs } |
                    Should-Throw -FullyQualifiedErrorId 'EntraDeviceNeedsSignIn*'
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
                Should-Invoke -CommandName Get-EntraSeededObject -Times 0 -Exactly
            }
        }

        It 'reports a device Graph refused as an error and still returns the one it created' {
            InModuleScope TestEnvironment {
                $script:TestCreateRefusal = @{ phone = 'Authorization_RequestDenied: Insufficient privileges' }

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" |
                    Should-Be "Could not create device 'phone': Authorization_RequestDenied: Insufficient privileges"
                $created = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $created | Should-BeCollection -Count 1
                $created[0].Key | Should-Be 'laptop'
            }
        }

        It 'reports owners Graph refused as one error naming how many and the first refusal' {
            InModuleScope TestEnvironment {
                $script:TestOwnerRefusal = 'Authorization_RequestDenied'

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" |
                    Should-Be '2 device owner(s) could not be set. First error: Authorization_RequestDenied'
                @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 2
            }
        }
    }
}
