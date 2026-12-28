#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A user Graph refuses is an error the seed counts as a failed step. A seeded user that already
    exists is a re-run over a seeded tenant, and is not; a UPN held by a user that Entra does not list is.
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
            'CreateRefusal', 'ExistingUsers', 'ExpectedActivity', 'Sent'
        )
    }
}

Describe 'New-EntraUser' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.microsoft.com' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' }
            }
            Mock Write-TestProgress { }
            Mock Get-EntraSeedData {
                foreach ($key in 'zmueller', 'hkobayashi') {
                    [PSCustomObject]@{
                        Key = $key; DisplayName = $key; GivenName = ''; Surname = ''; Department = ''; JobTitle = ''
                        EmployeeId = ''; EmployeeType = ''; UsageLocation = 'US'; AccountEnabled = 'TRUE'
                        Manager = ''; Tier = 'Core'
                    }
                }
            }
            $script:ExistingUsers = @()
            Mock Get-EntraSeededObject {
                if ($Type -eq 'Users') { return $script:ExistingUsers }
                @([PSCustomObject]@{ id = 'au-users'; displayName = 'ZZ-TEST-Users' })
            }
            Mock Add-EntraUnitMember { @($ObjectId).Count }
            $script:CreateRefusal = 'Request_BadRequest: Another object with the same value for property userPrincipalName already exists.'
            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    $refused = $item.Url -eq '/users' -and $item.Reference -eq 'hkobayashi'
                    [PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $item.Reference
                        Success = -not $refused
                        Status = if ($refused) { 400 } else { 201 }
                        Body = if ($refused) { $null } else { [PSCustomObject]@{ id = "id-$($item.Reference)" } }
                        Error = if ($refused) { $script:CreateRefusal } else { $null }
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'reports a UPN held by a user that Entra does not list, and seeds the rest, under Continue' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                $errors[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraUserUpnTaken,*'
                $expected = "User 'ZZ-TEST-hkobayashi@lab.example.com' was not created*does not list*" +
                    'Wait a few minutes and run again.'
                "$($errors[0])" | Should-BeLikeString $expected
                $created = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $created | Should-BeCollection -Count 1
                $created[0].Key | Should-Be 'zmueller'
                Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    @($Request | Where-Object { $_.Method -eq 'PATCH' }).Count -eq 1 -and
                    @($Request | Where-Object { $_.Url -like '*hkobayashi*' }).Count -eq 0
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId) -join ',' -eq 'id-zmueller' }
            }
        }

        It 'reports a UPN held by a user that Entra does not list after seeding the rest, under Stop' {
            InModuleScope TestEnvironment {
                { New-EntraUser -Confirm:$false -ErrorAction Stop } |
                    Should-Throw -FullyQualifiedErrorId 'EntraUserUpnTaken,*'

                Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                    @($Request | Where-Object { $_.Method -eq 'PATCH' }).Count -eq 1
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId) -join ',' -eq 'id-zmueller' }
            }
        }

        It 'warns, and writes no error, when the Users administrative unit does not exist' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeededObject { if ($Type -eq 'Users') { return $script:ExistingUsers } }
                $script:ExistingUsers = @(
                    [PSCustomObject]@{ id = 'old-hkobayashi'; userPrincipalName = 'ZZ-TEST-hkobayashi@lab.example.com' }
                )

                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                @($output.Key | Sort-Object) | Should-BeCollection -Count 2
                ($output.Key | Sort-Object) -join ',' | Should-Be 'hkobayashi,zmueller'
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString 'No ZZ-TEST-Users administrative unit exists*'
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }

        Context 'A re-run over a seeded tenant' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    Mock Get-EntraSeedData {
                        foreach ($row in @(@('zmueller', ''), @('hkobayashi', 'zmueller'))) {
                            [PSCustomObject]@{
                                Key = $row[0]; DisplayName = $row[0]; GivenName = ''; Surname = ''; Department = ''
                                JobTitle = ''; EmployeeId = ''; EmployeeType = ''; UsageLocation = 'US'
                                AccountEnabled = 'TRUE'; Manager = $row[1]; Tier = 'Core'
                            }
                        }
                    }
                    # The UPN comes back in another case than the seed writes it, as Entra may store it.
                    $script:ExistingUsers = @(
                        [PSCustomObject]@{
                            id = 'old-zmueller'
                            userPrincipalName = 'zz-test-ZMUELLER@LAB.example.com'
                        }
                    )
                    $script:Sent = [System.Collections.Generic.List[object]]::new()
                    Mock Invoke-EntraBatch {
                        foreach ($item in $Request) {
                            $script:Sent.Add($item)
                            [PSCustomObject]@{
                                PSTypeName = 'EntraBatchResult'
                                Reference = $item.Reference
                                Success = $true
                                Status = 201
                                Body = [PSCustomObject]@{ id = "id-$($item.Reference)" }
                                Error = $null
                            }
                        }
                    }
                }
            }

            It 'sends no create for a user that exists, and still tags it, sets its manager and contains it' {
                InModuleScope TestEnvironment {
                    $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Stop)

                    $creates = @($script:Sent | Where-Object { $_.Method -eq 'POST' -and $_.Url -eq '/users' })
                    $creates | Should-BeCollection -Count 1
                    $creates[0].Reference | Should-Be 'hkobayashi'
                    @($script:Sent |
                            Where-Object { $_.Method -eq 'PATCH' -and $_.Url -eq '/users/old-zmueller' }) |
                        Should-BeCollection -Count 1
                    $manager = @($script:Sent | Where-Object { $_.Method -eq 'PUT' })
                    $manager | Should-BeCollection -Count 1
                    $manager[0].Url | Should-Be '/users/id-hkobayashi/manager/$ref'
                    $manager[0].Body['@odata.id'] | Should-Be 'https://graph.microsoft.com/v1.0/users/old-zmueller'
                    Should-Invoke -CommandName Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                        @($ObjectId) -contains 'old-zmueller' -and @($ObjectId) -contains 'id-hkobayashi'
                    }
                    @($output | ForEach-Object { $_.Id } | Sort-Object) | Should-BeCollection -Count 2
                    ($output | Where-Object { $_.Key -eq 'zmueller' }).Id | Should-Be 'old-zmueller'
                }
            }

            It 'sets the manager when both users exist, and creates nobody' {
                InModuleScope TestEnvironment {
                    $script:ExistingUsers = @('zmueller', 'hkobayashi' | ForEach-Object {
                            [PSCustomObject]@{ id = "old-$_"; userPrincipalName = "ZZ-TEST-$_@lab.example.com" }
                        })

                    New-EntraUser -Confirm:$false -ErrorAction Stop

                    @($script:Sent | Where-Object { $_.Method -eq 'POST' }) | Should-BeCollection -Count 0
                    $manager = @($script:Sent | Where-Object { $_.Method -eq 'PUT' })
                    $manager | Should-BeCollection -Count 1
                    $manager[0].Url | Should-Be '/users/old-hkobayashi/manager/$ref'
                    $manager[0].Body['@odata.id'] |
                        Should-Be 'https://graph.microsoft.com/v1.0/users/old-zmueller'
                }
            }

            It 'has a 404 sent again while <Activity>, for a user the directory does not show yet' -ForEach @(
                @{ Activity = 'Tagging users' }
                @{ Activity = 'Setting managers' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Expected = $Activity } {
                    param($Expected)
                    $script:ExpectedActivity = $Expected

                    New-EntraUser -Confirm:$false -ErrorAction Stop

                    Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ParameterFilter {
                        $Activity -eq $script:ExpectedActivity -and $RetryOnNotFound
                    }
                }
            }

            It 'sets the manager of a user from a manager outside -UserKey that exists' {
                InModuleScope TestEnvironment {
                    New-EntraUser -UserKey 'hkobayashi' -Confirm:$false -ErrorAction Stop

                    $manager = @($script:Sent | Where-Object { $_.Method -eq 'PUT' })
                    $manager | Should-BeCollection -Count 1
                    $manager[0].Body['@odata.id'] | Should-Be 'https://graph.microsoft.com/v1.0/users/old-zmueller'
                }
            }

            It 'sends nothing for an existing user under -WhatIf' {
                InModuleScope TestEnvironment {
                    $script:ExistingUsers = @(
                        [PSCustomObject]@{
                            id = 'old-zmueller'
                            userPrincipalName = 'ZZ-TEST-zmueller@lab.example.com'
                        }
                        [PSCustomObject]@{
                            id = 'old-hkobayashi'
                            userPrincipalName = 'ZZ-TEST-hkobayashi@lab.example.com'
                        }
                    )

                    New-EntraUser -WhatIf 6>$null

                    $script:Sent | Should-BeCollection -Count 0
                    Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
                }
            }

            It 'ends before any change when the seeded users cannot be listed, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Get-EntraSeededObject {
                        if ($Type -eq 'Users') { throw 'Graph GET failed with HTTP 503' }
                    }

                    $thrown = $null
                    try { New-EntraUser -Confirm:$false -ErrorAction $Preference } catch { $thrown = $_ }

                    $thrown.Exception.Message | Should-BeLikeString '*HTTP 503*'
                    $script:Sent | Should-BeCollection -Count 0
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'writes the created user and the refused one when no unit can be listed, under <Preference>' -ForEach @(
            @{ Preference = 'Continue'; Ids = 'EntraUserNotCreated', 'EntraContainmentFailed' }
            @{ Preference = 'Stop'; Ids = @('EntraUserNotCreated') }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference; Ids = $Ids } {
                param($Preference, $Ids)
                $script:CreateRefusal = 'Request_BadRequest: The specified password is too short.'
                Mock Get-EntraSeededObject { throw 'HTTP 503 reading units' } -ParameterFilter {
                    $Type -eq 'AdministrativeUnits'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraUser -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count (1 + $Ids.Count)
                $received[0].Key | Should-Be 'zmueller'
                $errorIds = $received | Select-Object -Skip 1 |
                    ForEach-Object { ($_.FullyQualifiedErrorId -split ',')[0] }
                @($errorIds) | Should-BeCollection $Ids
                "$($received[1])" | Should-BeLikeString "Could not create user 'hkobayashi'*"
            }
        }

        It 'reports a user Graph refused for any other reason as an error' {
            InModuleScope TestEnvironment {
                $script:CreateRefusal = 'Request_BadRequest: The specified password does not comply with password complexity requirements.'

                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString "Could not create user 'hkobayashi'*complexity*"
            }
        }

        It 'goes through every phase when Graph refuses each <Method>, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Method = 'PATCH'; Preference = $preference; Id = 'EntraUserNotTagged'
                    Message = '2 user(s) could not be tagged.*First error: Authorization_RequestDenied'
                }
                @{
                    Method = 'PUT'; Preference = $preference; Id = 'EntraUserManagerNotSet'
                    Message = ('1 manager relationship(s) could not be set. ' +
                        'First error: Authorization_RequestDenied')
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{
                Refused = $Method; Id = $Id; Message = $Message; Preference = $Preference
            } {
                param($Refused, $Id, $Message, $Preference)
                Mock Get-EntraSeedData {
                    foreach ($row in @(@('zmueller', 'hkobayashi'), @('hkobayashi', ''))) {
                        [PSCustomObject]@{
                            Key = $row[0]; DisplayName = $row[0]; GivenName = ''; Surname = ''; Department = ''
                            JobTitle = ''; EmployeeId = ''; EmployeeType = ''; UsageLocation = 'US'
                            AccountEnabled = 'TRUE'; Manager = $row[1]; Tier = 'Core'
                        }
                    }
                }
                $refusedMethod = $Refused
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        $isRefused = $item.Method -eq $refusedMethod
                        $user = [PSCustomObject]@{ id = "id-$($item.Reference)" }
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = -not $isRefused
                            Status = if ($isRefused) { 403 } else { 201 }
                            Body = if ($isRefused) { $null } else { $user }
                            Error = if ($isRefused) { 'Authorization_RequestDenied' } else { $null }
                        }
                    }
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                @($received[0..1].Key) | Should-BeCollection @('zmueller', 'hkobayashi') -IgnoreOrder
                $received[2].FullyQualifiedErrorId | Should-BeLikeString "$Id,*"
                "$($received[2])" | Should-BeLikeString $Message
                # Created, tagged, managers set, and both in their unit.
                Should-Invoke Invoke-EntraBatch -Times 3 -Exactly
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter { @($ObjectId).Count -eq 2 }
            }
        }
    }
}


Describe 'New-EntraUser over the real batch function' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.microsoft.com' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com' }
            }
            Mock Write-TestProgress { }
            Mock Start-Sleep { }
            Mock Get-EntraSeedData {
                [PSCustomObject]@{
                    Key = 'zmueller'; DisplayName = 'zmueller'; GivenName = ''; Surname = ''; Department = ''
                    JobTitle = ''; EmployeeId = ''; EmployeeType = ''; UsageLocation = 'US'
                    AccountEnabled = 'TRUE'; Manager = ''; Tier = 'Core'
                }
            }
            Mock Get-EntraSeededObject { }
            $script:Sent = [System.Collections.Generic.List[string]]::new()
            # The create did its work and lost its answer to a server error, so the repeat meets its user.
            Mock Invoke-EntraRequest {
                $script:Sent.Add(@($Body.requests)[0].url)
                $answer = if ($script:Sent.Count -eq 1) {
                    @{ id = '0'; status = 503; body = @{ error = @{ code = 'Unavailable'; message = 'busy' } } }
                } else {
                    @{ id = '0'; status = 400; body = @{ error = @{
                                code = 'Request_BadRequest'
                                message = 'Another object with the same value for property userPrincipalName ' +
                                    'already exists.'
                            }
                        }
                    }
                }
                @{ responses = @($answer) } | ConvertTo-Json -Depth 6 | ConvertFrom-Json
            }
        }
    }

    Context 'Error Handling' {

        It 'names its own create as a holder of the UPN when a server error made it send the create again' {
            InModuleScope TestEnvironment {
                $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }

                $output = @(New-EntraUser @runArgs -ErrorAction Continue 2>&1)

                ($script:Sent -join ' ') | Should-Be '/users /users'
                $output | Should-BeCollection -Count 1
                $output[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraUserUpnTaken,*'
                "$($output[0])" | Should-BeLikeString '*does not list*this run or another has just created*'
            }
        }
    }
}
