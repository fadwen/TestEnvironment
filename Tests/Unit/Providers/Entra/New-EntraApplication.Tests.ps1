#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    An application whose service principal or assignment Graph refuses is an error the seed
    counts as a failed step, and so is an assignee nobody seeded, which is written after the
    result. An assignment that is already there is a re-run, and an application that exists gets
    the service principal and the assignments that it lacks.

    The service principal is asked for moments after its application is created, and Graph
    answers that race in three wordings. The retry matches the message, so a change to any of
    them here turns the retry off with nothing else failing; the first test pins all three.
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
            'TestAssignmentRefusal', 'TestPrincipalRequests', 'TestUnseeded',
            'TestFoundPrincipal'
        )
    }
}

Describe 'New-EntraApplication' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.microsoft.com' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{
                    Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; UpnSuffix = 'lab.example.com'
                    Description = '[ZZ-TEST-seed]'
                }
            }
            Mock Write-TestProgress { }
            Mock Get-EntraSeedData {
                [PSCustomObject]@{
                    Key = 'app-assigned'; DisplayName = 'Expense Portal'; SignInAudience = 'AzureADMyOrg'
                    CreateServicePrincipal = 'TRUE'; Tags = ''; AppRoleAssignments = 'dept-finance;praghunathan'
                    WebRedirectUris = 'https://example.com/entralab/expense/callback'; SpaRedirectUris = ''
                    Purpose = 'x'
                }
            }
            Mock Get-EntraSeededObject {
                if ($Type -eq 'AdministrativeUnits') {
                    [PSCustomObject]@{ id = 'au-apps'; displayName = 'ZZ-TEST-Applications' }
                }
            }
            Mock Add-EntraUnitMember { @($ObjectId).Count }

            # Keys nobody seeded resolve to nothing, as either kind.
            $script:TestUnseeded = @()
            Mock Resolve-EntraSeededId {
                if ($script:TestUnseeded -contains $Key) { return $null }
                "id-$Key"
            }

            $script:TestAssignmentRefusal = $null
            $script:TestPrincipalRequests = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-EntraRequest {
                if ($Path -eq '/applications') {
                    return [PSCustomObject]@{ id = 'app-1'; appId = '11111111-2222-3333-4444-555555555555' }
                }
                if ($Path -eq '/servicePrincipals') {
                    $script:TestPrincipalRequests.Add([PSCustomObject]@{
                            RetryOnErrorMatch = $RetryOnErrorMatch
                            RetryOnNotFound = [bool]$RetryOnNotFound
                        })
                    return [PSCustomObject]@{ id = 'sp-1' }
                }
                if ($Path -like '*/appRoleAssignedTo' -and $script:TestAssignmentRefusal) {
                    throw $script:TestAssignmentRefusal
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'retries the service principal on every wording Graph gives the replication race' {
            InModuleScope TestEnvironment {
                $null = New-EntraApplication -PassThru -ErrorAction Continue

                $script:TestPrincipalRequests | Should-BeCollection -Count 1
                $pattern = $script:TestPrincipalRequests[0].RetryOnErrorMatch
                $script:TestPrincipalRequests[0].RetryOnNotFound | Should-BeTrue

                # The 400, and the 403 in Graph's own words: it says "must in", not "must be in".
                $badRequest = 'Request_BadRequest: The appId does not reference a valid application object.'
                $forbidden = 'backing application of the service principal being created must in the local tenant'
                $badRequest | Should-MatchString $pattern
                $forbidden | Should-MatchString $pattern
                $notOwner = ('Authorization_RequestDenied: Insufficient privileges to complete the operation. ' +
                    'Request principal is not the owner.')
                $notOwner | Should-MatchString $pattern

                # A refusal that is not the race is not retried.
                $denied = 'Authorization_RequestDenied: Insufficient privileges to complete the operation.'
                $denied | Should-NotMatchString $pattern
            }
        }

        It 'creates the application, its service principal and its assignments without an error' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraApplication -PassThru -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-HaveType 'EntraApplication'
                $output[0].ServicePrincipalId | Should-Be 'sp-1'
                $output[0].Assignments | Should-BeCollection @('dept-finance', 'praghunathan')
                Should-Invoke -CommandName Invoke-EntraRequest -Times 2 -Exactly -ParameterFilter {
                    $Path -eq '/servicePrincipals/sp-1/appRoleAssignedTo'
                }
            }
        }

        It 'takes an assignment that already exists as there, and writes no error for it' {
            InModuleScope TestEnvironment {
                $script:TestAssignmentRefusal = 'Request_BadRequest: Permission being assigned already exists on the object'

                $output = @(New-EntraApplication -PassThru -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-HaveType 'EntraApplication'
                $output[0].Assignments | Should-BeCollection @('dept-finance', 'praghunathan')
            }
        }

        It 'names no assignment in the result under -SkipAssignment' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraApplication -SkipAssignment -PassThru -ErrorAction Stop)

                $output | Should-BeCollection -Count 1
                @($output[0].Assignments) | Should-BeCollection -Count 0
            }
        }

        It 'returns the application, then an error for an assignee not seeded, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $script:TestUnseeded = @('praghunathan')

                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-EntraApplication -PassThru -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 2
                $received[0] | Should-HaveType 'EntraApplication'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraAssigneeNotFound,*'
                "$($received[1])" | Should-BeLikeString "*assigns 'praghunathan', which matches no seeded user*"
                $received[0].Assignments | Should-BeCollection @('dept-finance')
            }
        }

        It 'assigns to an application that exists with <Principal>, and creates no second one' -ForEach @(
            @{ Principal = 'its service principal'; Found = 'sp-9'; Creates = 0; Expected = 'sp-9' }
            @{ Principal = 'no service principal'; Found = $null; Creates = 1; Expected = 'sp-1' }
        ) {
            $case = @{ Found = $Found; Creates = $Creates; Expected = $Expected }
            InModuleScope TestEnvironment -Parameters $case {
                param($Found, $Creates, $Expected)
                $script:TestFoundPrincipal = $Found
                Mock Get-EntraSeededObject {
                    [PSCustomObject]@{
                        id = 'app-9'; appId = 'appid-9'; displayName = 'ZZ-TEST-Expense Portal'
                        tags = @('ZZ-TEST-seed')
                    }
                } -ParameterFilter { $Type -eq 'Applications' }
                Mock Invoke-EntraRequest {
                    if ($script:TestFoundPrincipal) { [PSCustomObject]@{ id = $script:TestFoundPrincipal } }
                } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/servicePrincipals' }

                $output = @(New-EntraApplication -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Id | Should-Be 'app-9'
                $output[0].ServicePrincipalId | Should-Be $Expected
                Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Path -eq '/applications' }
                Should-Invoke Invoke-EntraRequest -Times $Creates -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/servicePrincipals' -and $Body.appId -eq 'appid-9'
                }
                foreach ($assignee in 'id-dept-finance', 'id-praghunathan') {
                    Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                        $Path -eq "/servicePrincipals/$Expected/appRoleAssignedTo" -and
                        $Body.principalId -eq $assignee
                    }
                }
            }
        }

        It 'sends nothing for an application that exists under -WhatIf, and returns it' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeededObject {
                    [PSCustomObject]@{
                        id = 'app-9'; appId = 'appid-9'; displayName = 'ZZ-TEST-Expense Portal'; tags = @()
                    }
                } -ParameterFilter { $Type -eq 'Applications' }
                Mock Invoke-EntraRequest { } -ParameterFilter { $Method -eq 'GET' }

                $output = @(New-EntraApplication -PassThru -WhatIf -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }

        It 'sends nothing and writes no error under -WhatIf' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraApplication -PassThru -WhatIf -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 0
                Should-Invoke -CommandName Invoke-EntraRequest -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'returns an application that exists when its principal cannot be read, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeededObject {
                    [PSCustomObject]@{
                        id = 'app-9'; appId = 'appid-9'; displayName = 'ZZ-TEST-Expense Portal'
                        tags = @('ZZ-TEST-seed')
                    }
                } -ParameterFilter { $Type -eq 'Applications' }
                Mock Invoke-EntraRequest { throw 'HTTP 503 from Graph' } -ParameterFilter {
                    $Method -eq 'GET' -and $Path -eq '/servicePrincipals'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].Id | Should-Be 'app-9'
                $received[0].ServicePrincipalId | Should-BeNull
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraApplicationPrincipalLookupFailed,*'
                "$($received[1])" | Should-BeLikeString "*'ZZ-TEST-Expense Portal'*HTTP 503 from Graph"
                # Nothing is known of the principal, so none is made and nothing is assigned.
                Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Method -eq 'POST' }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    $ObjectId -contains 'app-9'
                }
            }
        }

        It 'assigns the group when the user cannot be looked up, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Resolve-EntraSeededId { } -ParameterFilter {
                    $Key -eq 'praghunathan' -and $Kind -eq 'Group'
                }
                Mock Resolve-EntraSeededId { throw 'HTTP 503 reading users' } -ParameterFilter {
                    $Key -eq 'praghunathan' -and $Kind -eq 'User'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].ServicePrincipalId | Should-Be 'sp-1'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraAssigneeLookupFailed,*'
                "$($received[1])" | Should-BeLikeString "*'praghunathan'*not assigned*HTTP 503 reading users"
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -like '*/appRoleAssignedTo' -and $Body.principalId -eq 'id-dept-finance'
                }
            }
        }

        It 'returns the application when one assignee cannot be looked up, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Resolve-EntraSeededId { throw 'HTTP 503 reading groups' } -ParameterFilter {
                    $Key -eq 'dept-finance'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].ServicePrincipalId | Should-Be 'sp-1'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraAssigneeLookupFailed,*'
                "$($received[1])" | Should-BeLikeString "*'dept-finance'*not assigned*HTTP 503 reading groups"
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -like '*/appRoleAssignedTo' -and $Body.principalId -eq 'id-praghunathan'
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    $ObjectId -contains 'app-1'
                }
            }
        }

        It 'returns the application when Graph refuses its assignments, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                $script:TestAssignmentRefusal = 'Authorization_RequestDenied'
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                # Under Stop the first of the two errors ends the command.
                $errorCount = if ($Preference -eq 'Stop') { 1 } else { 2 }
                $received | Should-BeCollection -Count (1 + $errorCount)
                $received[0] | Should-HaveType 'EntraApplication'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraApplicationNotAssigned,*'
                Should-Invoke Invoke-EntraRequest -Times 2 -Exactly -ParameterFilter {
                    $Path -like '*/appRoleAssignedTo'
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ParameterFilter {
                    $ObjectId -contains 'app-1'
                }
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
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                @($received[0] | ForEach-Object { $_.PSObject.TypeNames[0] }) |
                    Should-All { $_ -eq 'EntraApplication' }
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraContainmentFailed,*'
                "$($received[1])" | Should-BeLikeString '*were not placed in*HTTP 503 reading units*'
            }
        }

        It 'creates the other application when Graph refuses one, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeedData {
                    foreach ($key in 'refused', 'sound') {
                        [PSCustomObject]@{
                            Key = $key; DisplayName = $key; SignInAudience = 'AzureADMyOrg'
                            CreateServicePrincipal = 'TRUE'; Tags = ''; AppRoleAssignments = 'dept-finance'
                            WebRedirectUris = ''; SpaRedirectUris = ''; Purpose = 'x'
                        }
                    }
                }
                Mock Invoke-EntraRequest {
                    [PSCustomObject]@{ id = $Body.displayName; appId = $Body.displayName }
                } -ParameterFilter { $Path -eq '/applications' }
                Mock Invoke-EntraRequest { throw 'Request_BadRequest' } -ParameterFilter {
                    $Path -eq '/applications' -and $Body.displayName -eq 'ZZ-TEST-refused'
                }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'sound'
                $received[0].ServicePrincipalId | Should-Be 'sp-1'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraApplicationNotCreated,*'
                "$($received[1])" |
                    Should-Be "Failed to create application 'ZZ-TEST-refused': Request_BadRequest"
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -like '*/appRoleAssignedTo'
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ExclusiveFilter {
                    "$ObjectId" -eq 'ZZ-TEST-sound'
                }
            }
        }

        It 'returns both applications when one gets no service principal, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeedData {
                    foreach ($key in 'refused', 'sound') {
                        [PSCustomObject]@{
                            Key = $key; DisplayName = $key; SignInAudience = 'AzureADMyOrg'
                            CreateServicePrincipal = 'TRUE'; Tags = ''; AppRoleAssignments = 'dept-finance'
                            WebRedirectUris = ''; SpaRedirectUris = ''; Purpose = 'x'
                        }
                    }
                }
                Mock Invoke-EntraRequest {
                    [PSCustomObject]@{ id = $Body.displayName; appId = $Body.displayName }
                } -ParameterFilter { $Path -eq '/applications' }
                Mock Invoke-EntraRequest {
                    throw 'Authorization_RequestDenied: Insufficient privileges'
                } -ParameterFilter { $Path -eq '/servicePrincipals' -and $Body.appId -eq 'ZZ-TEST-refused' }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraApplication @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 3
                @($received[0..1].Key) | Should-BeCollection @('refused', 'sound')
                $received[0].ServicePrincipalId | Should-BeNull
                $received[1].ServicePrincipalId | Should-Be 'sp-1'
                $received[2].FullyQualifiedErrorId |
                    Should-BeLikeString 'EntraApplicationPrincipalNotCreated,*'
                "$($received[2])" | Should-BeLikeString ("The service principal of application " +
                    "'ZZ-TEST-refused' could not be created: *Authorization_RequestDenied*" +
                    'Nothing can be assigned to it*')
                # Only the other application has something to assign to, and both are in the unit.
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -like '*/appRoleAssignedTo'
                }
                Should-Invoke Add-EntraUnitMember -Times 1 -Exactly -ExclusiveFilter {
                    "$ObjectId" -eq 'ZZ-TEST-refused ZZ-TEST-sound'
                }
            }
        }

        It 'reports each assignment Graph refused as an error' {
            InModuleScope TestEnvironment {
                $script:TestAssignmentRefusal = 'Authorization_RequestDenied'

                $output = @(New-EntraApplication -PassThru -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 2
                $seeded = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $seeded | Should-BeCollection -Count 1
                @($seeded[0].Assignments) | Should-BeCollection -Count 0
                "$($errors[0])" |
                    Should-Be "Could not assign 'dept-finance' to 'ZZ-TEST-Expense Portal': Authorization_RequestDenied"
                "$($errors[1])" |
                    Should-Be "Could not assign 'praghunathan' to 'ZZ-TEST-Expense Portal': Authorization_RequestDenied"
            }
        }
    }
}
