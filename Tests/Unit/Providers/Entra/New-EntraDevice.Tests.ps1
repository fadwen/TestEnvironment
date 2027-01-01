#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Graph creates a device only for Microsoft's own applications, so the step creates none: it
    reuses the seeded devices that exist and skips the rest with one warning. An owner Graph
    refuses is an error the seed counts as a failed step, and so is one that nobody seeded, which
    is written after the result. An owner that is already set is a re-run.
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
            'TestDeviceKeys', 'TestExistingDevices', 'TestOwnerRefusal', 'TestSeededUsers'
        )
    }
}

Describe 'New-EntraDevice' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.microsoft.com' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' }
            }
            Mock Write-TestProgress { }
            $script:TestDeviceKeys = @('laptop', 'phone')
            Mock Get-EntraSeedData {
                $owners = @{ laptop = 'jnino'; phone = 'zmueller' }
                foreach ($key in $script:TestDeviceKeys) {
                    $owner = ''
                    if ($owners.ContainsKey($key)) { $owner = $owners[$key] }
                    [PSCustomObject]@{
                        Key = $key; DisplayName = "Device $key"; OperatingSystem = 'Windows'
                        OperatingSystemVersion = '10.0.26100'; IsCompliant = 'TRUE'; IsManaged = 'TRUE'
                        AccountEnabled = 'TRUE'; RegisteredOwner = $owner; Tier = 'Core'; Purpose = 'x'
                    }
                }
            }
            $script:TestSeededUsers = @('jnino', 'zmueller')
            $script:TestExistingDevices = @('laptop', 'phone')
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

            # What Graph answers an owner reference with; $null is success.
            $script:TestOwnerRefusal = $null
            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    $refusal = $script:TestOwnerRefusal
                    [PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $item.Reference
                        Success = $null -eq $refusal
                        Status = if ($refusal) { 400 } else { 204 }
                        Body = $null
                        Error = $refusal
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'reuses the seeded devices, puts their owners and their unit back, and writes no error' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraDevice -PassThru -ErrorAction Continue -WarningVariable warnings 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 2
                (@($output | ForEach-Object { $_.Id } | Sort-Object) -join ',') | Should-Be 'found-laptop,found-phone'
                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly
                Should-Invoke -CommandName Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    $Activity -eq 'Assigning device owners' -and @($Request).Count -eq 2
                }
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 2 }
            }
        }

        It 'sets and names no owner under -SkipOwners' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraDevice -SkipOwners -PassThru)

                $output | Should-BeCollection -Count 2
                @($output | Where-Object { $_.RegisteredOwner }) | Should-BeCollection -Count 0
                Should-NotInvoke -CommandName Invoke-EntraBatch
                Should-NotInvoke -CommandName Get-EntraSeededObject -ParameterFilter { $Type -eq 'Users' }
            }
        }

        It 'takes an owner that is already set as set, and writes no error for it' {
            InModuleScope TestEnvironment {
                $script:TestOwnerRefusal = 'One or more added object references already exist for the following modified properties: ''registeredOwners''.'

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 2
                @($output.RegisteredOwner) | Should-BeCollection @('jnino', 'zmueller') -IgnoreOrder
            }
        }

        It 'returns both devices, then an error for the owner not seeded, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $script:TestSeededUsers = @('jnino')

                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-EntraDevice -PassThru -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 3
                $received[0..1] | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraDeviceOwnerNotFound,*'
                "$($received[2])" |
                    Should-BeLikeString '1 device(s) named an owner that does not exist*: zmueller of phone.'
                $received[2].TargetObject | Should-BeCollection @('zmueller of phone')
                @($received[0..1] | Where-Object { $_.Key -eq 'laptop' }).RegisteredOwner | Should-Be 'jnino'
                @($received[0..1] | Where-Object { $_.Key -eq 'phone' }).RegisteredOwner | Should-BeNull
            }
        }

        It 'skips a device that does not exist with one warning, and sends no create for it' {
            InModuleScope TestEnvironment {
                $script:TestExistingDevices = @('laptop')

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 1
                $output[0].Key | Should-Be 'laptop'
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString ('Skipping 1 seeded device(s) that do not exist: ' +
                    "ZZ-TEST-Device phone. Graph creates a device only for Microsoft's own applications*")
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly -ParameterFilter {
                    @($Request | Where-Object { $_.Url -eq '/devices' }).Count -gt 0
                }
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    @($ObjectId).Count -eq 1 -and $ObjectId[0] -eq 'found-laptop'
                }
            }
        }

        It 'names three missing devices and counts the rest' {
            InModuleScope TestEnvironment {
                $script:TestDeviceKeys = @('a', 'b', 'c', 'd', 'e')
                $script:TestExistingDevices = @()

                $output = @(New-EntraDevice -PassThru -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                $output | Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString ('Skipping 5 seeded device(s) that do not exist: ' +
                    'ZZ-TEST-Device a, ZZ-TEST-Device b, ZZ-TEST-Device c and 2 more. *')
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }

        It 'only warns about missing devices under -ErrorAction Stop' {
            InModuleScope TestEnvironment {
                $script:TestExistingDevices = @('laptop')

                $output = @(New-EntraDevice -PassThru -ErrorAction Stop -WarningAction SilentlyContinue)

                $output | Should-BeCollection -Count 1
                Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly
            }
        }

        It 'sends nothing and writes no error under -WhatIf' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraDevice -WhatIf -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 0
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'goes on without the owners when the users cannot be listed, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeededObject { throw 'HTTP 503 reading users' } -ParameterFilter {
                    $Type -eq 'Users'
                }
                $runArgs = @{
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                    WarningVariable = 'warned'; WarningAction = 'SilentlyContinue'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraDevice @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                @($received[0..1].Key) | Should-BeCollection @('laptop', 'phone') -IgnoreOrder
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraDeviceUserLookupFailed,*'
                "$($received[2])" | Should-BeLikeString '*no device was given an owner*HTTP 503 reading users'
                @($warned) | Should-BeCollection -Count 0
                Should-Invoke Invoke-EntraBatch -Times 0 -Exactly
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 2 }
            }
        }

        It 'contains and returns the devices whose owners Graph refused, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $script:TestOwnerRefusal = 'Authorization_RequestDenied'
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraDevice @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraDeviceOwnerNotSet,*'
                @($received[0..1]) | Should-All { $null -eq $_.RegisteredOwner }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 2 }
            }
        }

        It 'returns what it seeded, then the error, when no unit can be listed, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeededObject { throw 'HTTP 503 reading units' } -ParameterFilter {
                    $Type -eq 'AdministrativeUnits'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraDevice @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                @($received[0..1] | ForEach-Object { $_.PSObject.TypeNames[0] }) |
                    Should-All { $_ -eq 'EntraDevice' }
                $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraContainmentFailed,*'
                "$($received[2])" | Should-BeLikeString '*were not placed in*HTTP 503 reading units*'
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
