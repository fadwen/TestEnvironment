#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    -WhatIf on a re-run over an existing lab once wrote extension values to every seeded user,
    group and device. An extension found already on the schema application went into the working
    set without a question, and the values phase then sent its PATCH requests unasked: the guards
    around the verify and wait phases read $WhatIfPreference, and nothing guarded the write.

    These tests give the command a schema application and record every request that would change
    the tenant. Under -WhatIf there must be none, whether the extensions already exist or not;
    without it, the same run must write, so a recorder that saw nothing cannot pass.
#>

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection

    InModuleScope TestEnvironment {
        # A directory that answers every creation with success and keeps only some: a listing after a
        # round of creations settles which, as two copies do when one overwrites the other.
        function script:Set-TestLossyDirectory {
            param([int]$KeepPerRound, [string]$ExistingName)

            $script:TestKeepPerRound = $KeepPerRound
            $script:TestExisting = $ExistingName
            $script:TestKept = [System.Collections.Generic.List[string]]::new()
            $script:TestPending = [System.Collections.Generic.List[string]]::new()

            Mock Invoke-EntraRequest {
                $fullName = 'extension_11111111222233334444555555555555_{0}' -f $Body.name
                $script:TestWrites.Add("POST $($Body.name)")
                $script:TestPending.Add($fullName)
                if ($Body.name -eq $script:TestExisting) {
                    $exception = [System.InvalidOperationException]::new('HTTP 409')
                    $exception.Data['EntraStatusCode'] = 409
                    throw $exception
                }
                [PSCustomObject]@{ id = "first-$fullName"; name = $fullName }
            } -ParameterFilter { $Method -eq 'POST' -and $Path -like '*/extensionProperties' }

            Mock Invoke-EntraRequest {
                foreach ($name in @($script:TestPending | Select-Object -First $script:TestKeepPerRound)) {
                    $script:TestKept.Add($name)
                }
                $script:TestPending.Clear()
                foreach ($name in $script:TestKept) { [PSCustomObject]@{ id = "id-$name"; name = $name } }
            } -ParameterFilter { $Method -eq 'GET' -and $Path -like '*/extensionProperties' }
        }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestAnswer', 'TestAnswersBeforeWrite', 'TestBodies', 'TestExisting', 'TestExtensionsPresent',
            'TestKept', 'TestKeepPerRound', 'TestLastPosts', 'TestListing', 'TestPending',
            'TestPrincipalPattern', 'TestPropertyPatterns', 'TestStatus', 'TestWhy', 'TestWrites'
        )
        Remove-Item -LiteralPath 'function:Set-TestLossyDirectory' -ErrorAction SilentlyContinue
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraDirectoryExtension' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }
            $script:TestWrites = [System.Collections.Generic.List[string]]::new()
            # Whether the schema application's listing returns every seeded extension.
            $script:TestExtensionsPresent = $true

            Mock Write-Verbose { }
            Mock Write-TestProgress { }
            Mock Start-Sleep { }

            Mock Get-EntraSeededObject {
                switch ($Type) {
                    'Applications' {
                        [PSCustomObject]@{
                            id = 'schema-app'
                            appId = '11111111-2222-3333-4444-555555555555'
                            displayName = 'ENTRALAB-Schema'
                        }
                    }
                    'Users' { [PSCustomObject]@{ id = 'u1'; userPrincipalName = 'one@contoso.onmicrosoft.com' } }
                    'Groups' { [PSCustomObject]@{ id = 'g1'; displayName = 'One' } }
                    'Devices' { [PSCustomObject]@{ id = 'd1'; displayName = 'One'; operatingSystem = 'Windows' } }
                }
            }

            Mock Invoke-EntraRequest {
                $compact = '11111111222233334444555555555555'
                $names = @(Get-EntraSeedData -Name 'EntraDirectoryExtensions' |
                        ForEach-Object { 'extension_{0}_{1}' -f $compact, $_.Name })

                # Asking which extensions are available is a POST that reads, so it is answered
                # rather than recorded as a write.
                if ($Path -eq '/directoryObjects/getAvailableExtensionProperties') {
                    $available = @($names | ForEach-Object { [PSCustomObject]@{ name = $_ } })
                    return [PSCustomObject]@{ value = $available }
                }
                if ($Method -ne 'GET') {
                    $script:TestWrites.Add("$Method $Path")
                    return [PSCustomObject]@{ id = 'new-extension'; name = $names[0] }
                }
                if ($Path -like '/servicePrincipals*') { return [PSCustomObject]@{ id = 'sp-1' } }
                if ($Path -like '*/extensionProperties' -and $script:TestExtensionsPresent) {
                    foreach ($name in $names) { [PSCustomObject]@{ id = "id-$name"; name = $name } }
                }
            }

            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    if ($item.Method -ne 'GET') { $script:TestWrites.Add("$($item.Method) $($item.Url)") }
                    [PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $item.Reference
                        Success = $true
                        Status = 204
                        Body = $null
                        Error = $null
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {
        It 'writes no extension value under -WhatIf when every extension already exists' {
            InModuleScope TestEnvironment {
                $null = New-EntraDirectoryExtension -WhatIf -WarningAction SilentlyContinue

                $script:TestWrites | Should-BeCollection -Count 0
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
            }
        }

        It 'creates nothing and writes nothing under -WhatIf when no extension exists yet' {
            InModuleScope TestEnvironment {
                $script:TestExtensionsPresent = $false

                $null = New-EntraDirectoryExtension -WhatIf -WarningAction SilentlyContinue

                $script:TestWrites | Should-BeCollection -Count 0
            }
        }

        It 'writes the values to the seeded objects when it is not declined' {
            InModuleScope TestEnvironment {
                $null = New-EntraDirectoryExtension -Confirm:$false -WarningAction SilentlyContinue

                $script:TestWrites | Should-BeCollection -Count 3
                $script:TestWrites[0] | Should-Be 'PATCH /users/u1'
                $script:TestWrites[1] | Should-Be 'PATCH /groups/g1'
                $script:TestWrites[2] | Should-Be 'PATCH /devices/d1'
            }
        }

        It 'asks for the service principal with the retry that covers every wording of the replication race' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest { } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/servicePrincipals' }
                $script:TestPrincipalPattern = $null
                Mock Invoke-EntraRequest {
                    $script:TestPrincipalPattern = $RetryOnErrorMatch
                    [PSCustomObject]@{ id = 'sp-new' }
                } -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/servicePrincipals' }

                $null = New-EntraDirectoryExtension -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue

                # The 400, and the 403 in Graph's own words: it says "must in", not "must be in".
                $badRequest = 'Request_BadRequest: The appId does not reference a valid application object.'
                $forbidden = 'backing application of the service principal being created must in the local tenant'
                $badRequest | Should-MatchString $script:TestPrincipalPattern
                $forbidden | Should-MatchString $script:TestPrincipalPattern
                $notOwner = ('Authorization_RequestDenied: Insufficient privileges to complete the operation. ' +
                    'Request principal is not the owner.')
                $notOwner | Should-MatchString $script:TestPrincipalPattern
                'Authorization_RequestDenied: Insufficient privileges' | Should-NotMatchString $script:TestPrincipalPattern
            }
        }

        It 'asks for an extension with the retry for an owner that Graph does not know yet, and for nothing else' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 10
                $script:TestPropertyPatterns = [System.Collections.Generic.List[string]]::new()
                Mock Invoke-EntraRequest {
                    $script:TestPropertyPatterns.Add($RetryOnErrorMatch)
                    $fullName = 'extension_11111111222233334444555555555555_{0}' -f $Body.name
                    $script:TestPending.Add($fullName)
                    [PSCustomObject]@{ id = "first-$fullName"; name = $fullName }
                } -ParameterFilter { $Method -eq 'POST' -and $Path -like '*/extensionProperties' }

                $null = New-EntraDirectoryExtension -SkipValues -Confirm:$false -ErrorAction Stop

                $script:TestPropertyPatterns | Should-BeCollection -Count 10
                $denied = 'Authorization_RequestDenied: Insufficient privileges to complete the operation.'
                $script:TestPropertyPatterns | Should-All {
                    "$denied Request principal is not the owner." -match $_ -and $denied -notmatch $_
                }
            }
        }

        It 'waits for the owner once, and again only after an extension was accepted' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 10
                $script:TestPropertyPatterns = [System.Collections.Generic.List[string]]::new()
                Mock Invoke-EntraRequest {
                    $script:TestPropertyPatterns.Add([string]$RetryOnErrorMatch)
                    # Refused, refused, a fault that says nothing about the owner, accepted, refused.
                    $status = @{ 1 = 403; 2 = 403; 3 = 503; 5 = 403; 6 = 403 }[$script:TestPropertyPatterns.Count]
                    if ($status) {
                        $why = if ($status -eq 403) { 'Request principal is not the owner.' } else { 'Busy.' }
                        $exception = [System.InvalidOperationException]::new("HTTP ${status}: $why")
                        $exception.Data['EntraStatusCode'] = $status
                        throw $exception
                    }
                    $fullName = 'extension_11111111222233334444555555555555_{0}' -f $Body.name
                    $script:TestPending.Add($fullName)
                    [PSCustomObject]@{ id = "first-$fullName"; name = $fullName }
                } -ParameterFilter { $Method -eq 'POST' -and $Path -like '*/extensionProperties' }

                $output = @(New-EntraDirectoryExtension -SkipValues -Confirm:$false -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 5
                $hasPattern = @($script:TestPropertyPatterns | ForEach-Object { [bool]$_ })
                $hasPattern -join ' ' | Should-Be 'True False False False True False False True True True'
            }
        }

        It 'creates again what the directory did not keep, until every extension exists' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 4

                $runArgs = @{
                    PassThru = $true; Confirm = $false; ErrorAction = 'Continue'
                    WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $output = @(New-EntraDirectoryExtension @runArgs 2>&1)

                $output | Should-BeCollection -Count 10
                $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                $warnings | Should-BeCollection -Count 0
                # Ten, then the six and the two that the rounds before had lost.
                @($script:TestWrites | Where-Object { $_ -like 'POST *' }) | Should-BeCollection -Count 18
                # The id is that of the property that lasted, not of the one that was lost.
                $output | Should-All { $_.Id -eq "id-$($_.PropertyName)" }
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count 3
            }
        }

        It 'takes an extension that Graph says exists as created' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 10 -ExistingName 'labBadgeId'

                $runArgs = @{ PassThru = $true; SkipValues = $true; Confirm = $false; ErrorAction = 'Continue' }
                $output = @(New-EntraDirectoryExtension @runArgs 2>&1)

                $output | Should-BeCollection -Count 10
                $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                $existing = @($output | Where-Object { $_.Name -eq 'labBadgeId' })
                $existing.Id | Should-BeLikeString 'id-extension_*_labBadgeId'
            }
        }

        It 'writes no value for an extension until three answers in a row name it as available' {
            InModuleScope TestEnvironment {
                $script:TestAnswer = 0
                $script:TestAnswersBeforeWrite = $null
                Mock Invoke-EntraRequest {
                    $script:TestAnswer++
                    $compact = '11111111222233334444555555555555'
                    # The third answer comes from a copy of the directory that is behind.
                    $skip = if ($script:TestAnswer -eq 3) { 1 } else { 0 }
                    $rows = @(Get-EntraSeedData -Name 'EntraDirectoryExtensions' | Select-Object -Skip $skip)
                    $available = @($rows | ForEach-Object {
                            [PSCustomObject]@{ name = 'extension_{0}_{1}' -f $compact, $_.Name }
                        })
                    [PSCustomObject]@{ value = $available }
                } -ParameterFilter { $Path -eq '/directoryObjects/getAvailableExtensionProperties' }
                Mock Invoke-EntraBatch {
                    $script:TestAnswersBeforeWrite = $script:TestAnswer
                }

                $runArgs = @{
                    PassThru = $true; Confirm = $false; ErrorAction = 'Stop'
                    WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $output = @(New-EntraDirectoryExtension @runArgs)

                $script:TestAnswersBeforeWrite | Should-Be 6
                $output | Should-BeCollection -Count 10
                $warnings | Should-BeCollection -Count 0
            }
        }

        It 'gives an object the values of its row, whatever the order of the listing and whoever is missing' {
            InModuleScope TestEnvironment {
                $script:TestListing = @{
                    Users = @(
                        foreach ($row in Get-EntraSeedData -Name EntraUsers | Select-Object -First 12) {
                            [PSCustomObject]@{ id = "u-$($row.Key)"; userPrincipalName = "ENTRALAB-$($row.Key)@x" }
                        }
                        # The first guest was invited, and Entra made the UPN. The last one was created.
                        [PSCustomObject]@{
                            id = 'u-gpending'; userPrincipalName = 'entralab-gpending_example.com#EXT#@x'
                        }
                        [PSCustomObject]@{ id = 'u-glocal'; userPrincipalName = 'ENTRALAB-glocal@x' }
                    )
                    Groups = @(
                        foreach ($row in Get-EntraSeedData -Name EntraGroups | Select-Object -First 5) {
                            [PSCustomObject]@{ id = "g-$($row.Key)"; displayName = "ENTRALAB-$($row.DisplayName)" }
                        }
                    )
                    Devices = @(
                        foreach ($row in Get-EntraSeedData -Name EntraDevices | Select-Object -First 5) {
                            [PSCustomObject]@{
                                id = "d-$($row.Key)"; displayName = "ENTRALAB-$($row.DisplayName)"
                                operatingSystem = 'Windows'
                            }
                        }
                    )
                }
                Mock Get-EntraSeededObject { $script:TestListing["$Type"] } -ParameterFilter {
                    $Type -in 'Users', 'Groups', 'Devices'
                }
                Mock Invoke-EntraBatch {
                    $script:TestBodies = @($Request | ForEach-Object {
                            $values = $_.Body
                            $text = $values.Keys | Sort-Object | ForEach-Object { "$_=$($values[$_])" }
                            "$($_.Url) $($text -join ';')"
                        } | Sort-Object)
                }

                New-EntraDirectoryExtension -Confirm:$false -ErrorAction Stop
                $first = $script:TestBodies
                foreach ($type in 'Users', 'Groups', 'Devices') { [array]::Reverse($script:TestListing[$type]) }
                New-EntraDirectoryExtension -Confirm:$false -ErrorAction Stop
                $reversed = $script:TestBodies
                $script:TestListing.Users = @($script:TestListing.Users | Where-Object {
                        $_.id -notin 'u-gpending', 'u-jnino'
                    })
                New-EntraDirectoryExtension -Confirm:$false -ErrorAction Stop

                $first | Should-BeCollection -Count 24
                $reversed | Should-BeCollection $first
                $script:TestBodies | Should-BeCollection @($first | Where-Object {
                        $_ -notlike '/users/u-gpending *' -and $_ -notlike '/users/u-jnino *'
                    })
                $guestNumber = @(Get-EntraSeedData -Name EntraUsers).Count + 1
                @($first | Where-Object { $_ -like '/users/u-awhitfield *labBadgeId=BADGE-1;*' }) |
                    Should-BeCollection -Count 1
                @($first | Where-Object { $_ -like "/users/u-gpending *labBadgeId=BADGE-$guestNumber;*" }) |
                    Should-BeCollection -Count 1
                @($first | Where-Object { $_ -like '/groups/g-all-staff *=CC-1' }) | Should-BeCollection -Count 1
                @($first | Where-Object { $_ -like '/devices/d-win-compliant *=ASSET-1' }) |
                    Should-BeCollection -Count 1
                # Nine users have the attributes that only the first rows get.
                @($first | Where-Object { $_ -like '*labClearanceLevel=*' }) | Should-BeCollection -Count 9
            }
        }

        It 'numbers an object that the data does not know after every row' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraBatch { $script:TestBodies = @($Request) }

                New-EntraDirectoryExtension -ExtensionKey badgeid -Confirm:$false -ErrorAction Stop

                $userCount = @(Get-EntraSeedData -Name EntraUsers).Count
                $guestCount = @(Get-EntraSeedData -Name EntraGuestUsers).Count
                $script:TestBodies | Should-BeCollection -Count 1
                @($script:TestBodies[0].Body.Values) |
                    Should-BeCollection @("BADGE-$($userCount + $guestCount + 1)")
            }
        }

        It 'asks once whether to create a lost extension again, and takes No for the rest of the run' {
            $manifest = (Get-Module -Name TestEnvironment).Path -replace '\.psm1$', '.psd1'
            . (Join-Path -Path (Split-Path -Path $manifest -Parent) -ChildPath 'Tests/Helpers/AnsweringHost.ps1')

            # The first question is about the creation, the second about creating it again.
            $run = Invoke-WithAnswer -Answer 'Yes', 'No', 'Yes', 'Yes' -Argument @(, $manifest) -ScriptBlock {
                param($Manifest)
                Import-Module -Name $Manifest
                & (Get-Module -Name TestEnvironment) {
                    $script:EntraConnection = @{
                        TenantId = 'tenant-1'; TenantName = 'Contoso'; UpnSuffix = 'x'
                        GraphBaseUri = 'https://graph.example.com'; Prefix = 'ZZ-TEST-'
                    }
                    $script:Sent = [System.Collections.Generic.List[string]]::new()
                    function script:Start-Sleep { }
                    function script:Get-EntraSeededObject {
                        [PSCustomObject]@{ id = 'schema'; appId = 'app'; displayName = 'ZZ-TEST-Schema' }
                    }
                    function script:Invoke-EntraRequest {
                        param($Method, $Path)
                        $script:Sent.Add("$Method $Path")
                        if ($Path -eq '/servicePrincipals') { [PSCustomObject]@{ id = 'principal' } }
                        if ($Method -eq 'POST') { [PSCustomObject]@{ id = 'property' } }
                    }
                    $runArgs = @{ ExtensionKey = 'seedtag'; SkipValues = $true; PassThru = $true; Confirm = $true }
                    New-EntraDirectoryExtension @runArgs -ErrorAction Stop 3>&1 | ForEach-Object { "OUT $_" }
                    $script:Sent
                }
            }

            $run.Question | Should-BeCollection -Count 2
            $run.Question[1] | Should-BeLikeString '*extension on User again*'
            @($run.Output | Where-Object { $_ -like 'POST *' }) | Should-BeCollection -Count 1
            $written = @($run.Output | Where-Object { $_ -like 'OUT *' })
            $written | Should-BeCollection -Count 1
            $written[0] | Should-BeLikeString '*do not exist*creating them again was declined: labSeedTag.'
        }
    }

    Context 'Error Handling' {
        It 'creates the extensions when the schema application is not contained, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Get-EntraSeededObject { } -ParameterFilter { $Type -eq 'Applications' }
                Mock Get-EntraSeededObject { throw 'HTTP 503 reading units' } -ParameterFilter {
                    $Type -eq 'AdministrativeUnits'
                }
                Mock Invoke-EntraRequest {
                    [PSCustomObject]@{ id = 'schema-app'; appId = '11111111-2222-3333-4444-555555555555' }
                } -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/applications' }
                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = $Preference }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraDirectoryExtension @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 11
                @($received[0..9] | ForEach-Object { $_.PSObject.TypeNames[0] }) |
                    Should-All { $_ -eq 'EntraDirectoryExtension' }
                $received[10].FullyQualifiedErrorId | Should-BeLikeString 'EntraContainmentFailed,*'
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count 3
            }
        }

        It 'warns that the schema application is not contained when there is no unit for it' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeededObject { } -ParameterFilter { $Type -in 'Applications', 'AdministrativeUnits' }
                Mock Invoke-EntraRequest {
                    [PSCustomObject]@{ id = 'schema-app'; appId = '11111111-2222-3333-4444-555555555555' }
                } -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/applications' }
                $runArgs = @{
                    PassThru = $true; Confirm = $false; ErrorAction = 'Stop'
                    WarningVariable = 'warned'; WarningAction = 'SilentlyContinue'
                }

                $result = @(New-EntraDirectoryExtension @runArgs)

                $result | Should-BeCollection -Count 10
                @($warned) | Should-BeCollection -Count 1
                "$($warned[0])" | Should-BeLikeString ('No ENTRALAB-Applications administrative unit exists, so ' +
                    'the seeded applications are not contained.*')
            }
        }

        It 'leaves out what was declined, and says so, when the listing after the answer fails' {
            $manifest = (Get-Module -Name TestEnvironment).Path -replace '\.psm1$', '.psd1'
            . (Join-Path -Path (Split-Path -Path $manifest -Parent) -ChildPath 'Tests/Helpers/AnsweringHost.ps1')

            # Two creations, then the same two again: No to the first, and Yes to the second, after
            # which there is another listing.
            $run = Invoke-WithAnswer -Answer 'Yes', 'Yes', 'No', 'Yes' -Argument @(, $manifest) -ScriptBlock {
                param($Manifest)
                Import-Module -Name $Manifest
                & (Get-Module -Name TestEnvironment) {
                    $script:EntraConnection = @{
                        TenantId = 'tenant-1'; TenantName = 'Contoso'; UpnSuffix = 'x'
                        GraphBaseUri = 'https://graph.example.com'; Prefix = 'ZZ-TEST-'
                    }
                    $script:Created = 0
                    function script:Get-EntraSeededObject {
                        [PSCustomObject]@{ id = 'schema'; appId = 'app'; displayName = 'ZZ-TEST-Schema' }
                    }
                    function script:Get-EntraExtensionProperty {
                        if ($script:Created -gt 2) { throw 'HTTP 503' }
                    }
                    function script:Invoke-EntraRequest {
                        param($Method, $Path)
                        if ($Path -eq '/servicePrincipals') { return [PSCustomObject]@{ id = 'principal' } }
                        if ($Method -eq 'POST') { $script:Created++; [PSCustomObject]@{ id = 'property' } }
                    }
                    $runArgs = @{
                        ExtensionKey = 'seedtag', 'badgeid'; SkipValues = $true; PassThru = $true; Confirm = $true
                    }
                    New-EntraDirectoryExtension @runArgs -ErrorAction Stop 3>&1 |
                        ForEach-Object { if ($_.PSObject.Properties['Name']) { $_.Name } else { "$_" } }
                }
            }

            $run.Question | Should-BeCollection -Count 4
            $run.Output | Should-BeCollection -Count 3
            $run.Output[0] | Should-BeLikeString 'Could not confirm which extension properties exist: *503*'
            $run.Output[1] | Should-BeLikeString '1 extension attribute(s) do not exist, *declined: labSeedTag.'
            $run.Output[2] | Should-Be 'labBadgeId'
        }

        It 'names the extensions that no round kept in one error' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 0

                $runArgs = @{ ExtensionKey = 'seedtag', 'badgeid'; PassThru = $true; Confirm = $false }
                $output = @(New-EntraDirectoryExtension @runArgs -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].FullyQualifiedErrorId | Should-Be 'EntraExtensionNotKept,New-EntraDirectoryExtension'
                "$($output[0])" |
                    Should-BeLikeString '2 extension attribute(s) do not exist, *: labSeedTag, labBadgeId. Run *'
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count 0
            }
        }

        It 'reports why a lost extension was not created again: HTTP <Status>, <Why>, sent <Asked> time(s)' -ForEach @(
            # A missing right stays missing. A 503 can pass, and so can an owner that Graph does not
            # know yet, so those are asked for in every round.
            @{ Status = 401; Why = 'Insufficient privileges'; Asked = 1 }
            @{ Status = 403; Why = 'Insufficient privileges'; Asked = 1 }
            @{ Status = 403; Why = 'Request principal is not the owner'; Asked = 10 }
            @{ Status = 503; Why = 'refused'; Asked = 10 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Status = $Status; Why = $Why; Asked = $Asked } {
                param($Status, $Why, $Asked)
                Set-TestLossyDirectory -KeepPerRound 9
                $script:TestStatus = $Status
                $script:TestWhy = $Why
                $script:TestLastPosts = 0
                Mock Invoke-EntraRequest {
                    $script:TestLastPosts++
                    if ($script:TestLastPosts -eq 1) { return [PSCustomObject]@{ id = 'lost' } }
                    $text = "HTTP $($script:TestStatus), $($script:TestWhy)"
                    $exception = [System.InvalidOperationException]::new($text)
                    $exception.Data['EntraStatusCode'] = $script:TestStatus
                    throw $exception
                } -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/extensionProperties' -and $Body.name -eq 'labAssetTag'
                }

                $runArgs = @{ PassThru = $true; Confirm = $false; ErrorAction = 'Continue' }
                $output = @(New-EntraDirectoryExtension @runArgs 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                $errors[0].FullyQualifiedErrorId | Should-Be 'EntraExtensionNotCreated,New-EntraDirectoryExtension'
                "$($errors[0])" | Should-Be ("The directory did not keep extension 'labAssetTag', and it " +
                    "could not be created again: HTTP $Status, $Why")
                $output | Should-BeCollection -Count 10
                $script:TestLastPosts | Should-Be (1 + $Asked)
            }
        }

        It 'reports the refusal, and leaves the extension out, when the listing after it fails <Case>' -ForEach @(
            @{ Case = 'with values'; SkipValues = $false; Patches = 2 }
            @{ Case = 'under -SkipValues'; SkipValues = $true; Patches = 0 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ SkipValues = $SkipValues; Patches = $Patches } {
                param($SkipValues, $Patches)
                Set-TestLossyDirectory -KeepPerRound 9
                $script:TestLastPosts = 0
                Mock Invoke-EntraRequest {
                    $script:TestLastPosts++
                    if ($script:TestLastPosts -eq 1) { return [PSCustomObject]@{ id = 'lost' } }
                    $exception = [System.InvalidOperationException]::new('HTTP 503, no creation')
                    $exception.Data['EntraStatusCode'] = 503
                    throw $exception
                } -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/extensionProperties' -and $Body.name -eq 'labAssetTag'
                }
                # The outage that refuses the second creation refuses the listing after it too. A device has
                # no other extension, so only the user and the group get values.
                Mock Invoke-EntraRequest {
                    throw 'HTTP 503, no listing'
                } -ParameterFilter {
                    $Method -eq 'GET' -and $Path -like '*/extensionProperties' -and $script:TestLastPosts -ge 2
                }

                $runArgs = @{
                    PassThru = $true; SkipValues = $SkipValues; Confirm = $false; ErrorAction = 'Continue'
                    WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $output = @(New-EntraDirectoryExtension @runArgs 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                $errors[0].FullyQualifiedErrorId | Should-Be 'EntraExtensionNotCreated,New-EntraDirectoryExtension'
                "$($errors[0])" | Should-Be ("The directory did not keep extension 'labAssetTag', and it " +
                    'could not be created again: HTTP 503, no creation')
                $results = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $results | Should-BeCollection -Count 9
                $results | Should-All { $_.Name -ne 'labAssetTag' }
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString 'Could not confirm which extension properties exist: *'
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count $Patches
            }
        }

        It 'keeps an extension that was refused, then listed, when a later listing fails' {
            InModuleScope TestEnvironment {
                # Both are lost at first. Creating one again is refused although it took effect, which the
                # next listing shows. The other is lost once more, so there is a listing after that one.
                $script:TestListing = 0
                $script:TestLastPosts = 0
                Mock Invoke-EntraRequest {
                    $script:TestLastPosts++
                    if ($script:TestLastPosts -eq 3) {
                        $exception = [System.InvalidOperationException]::new('HTTP 503, but it was made')
                        $exception.Data['EntraStatusCode'] = 503
                        throw $exception
                    }
                    [PSCustomObject]@{ id = 'property' }
                } -ParameterFilter { $Method -eq 'POST' -and $Path -like '*/extensionProperties' }
                Mock Get-EntraExtensionProperty {
                    $script:TestListing++
                    $compact = '11111111222233334444555555555555'
                    switch ($script:TestListing) {
                        { $_ -le 2 } { return }
                        3 { return [PSCustomObject]@{ id = 'kept'; name = "extension_${compact}_labSeedTag" } }
                        default { throw 'HTTP 503, no listing' }
                    }
                }

                $runArgs = @{
                    ExtensionKey = 'seedtag', 'badgeid'; PassThru = $true; SkipValues = $true; Confirm = $false
                    ErrorAction = 'Continue'; WarningAction = 'SilentlyContinue'
                }
                $output = @(New-EntraDirectoryExtension @runArgs 2>&1)

                $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                $output.Name | Should-BeCollection @('labSeedTag', 'labBadgeId')
                $script:TestListing | Should-Be 4
            }
        }

        It 'reports an extension that is not yet available to write to as an error, and writes the others' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    $compact = '11111111222233334444555555555555'
                    $rows = @(Get-EntraSeedData -Name 'EntraDirectoryExtensions' | Select-Object -Skip 1)
                    $available = @($rows | ForEach-Object {
                            [PSCustomObject]@{ name = 'extension_{0}_{1}' -f $compact, $_.Name }
                        })
                    [PSCustomObject]@{ value = $available }
                } -ParameterFilter { $Path -eq '/directoryObjects/getAvailableExtensionProperties' }

                $output = @(New-EntraDirectoryExtension -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                $errors[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraExtensionNotAvailable,*'
                "$($errors[0])" | Should-BeLikeString '1 extension attribute(s) * not yet available*: labSeedTag.*'
                $output | Should-BeCollection -Count 10
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count 3
            }
        }

        It 'still writes the result, the other values and every error when <Case> under <Preference>' -ForEach @(
            @{ Case = 'the users cannot be listed'; Preference = 'Continue'; Patches = 2
                Text = 'No seeded user received extension values: HTTP 503'
            }
            @{ Case = 'the users cannot be listed'; Preference = 'Stop'; Patches = 2
                Text = 'No seeded user received extension values: HTTP 503'
            }
            @{ Case = 'the batch fails'; Preference = 'Continue'; Patches = 0
                Text = 'The extension values could not be written: HTTP 503'
            }
            @{ Case = 'the batch fails'; Preference = 'Stop'; Patches = 0
                Text = 'The extension values could not be written: HTTP 503'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{
                Case = $Case; Preference = $Preference; Patches = $Patches; Text = $Text
            } {
                param($Case, $Preference, $Patches, $Text)
                # One extension is refused first, so that an error is waiting when the later request fails.
                $script:TestExtensionsPresent = $false
                Mock Invoke-EntraRequest { throw 'refused' } -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/extensionProperties' -and $Body.name -eq 'labSeedTag'
                }
                Mock Get-EntraExtensionProperty {
                    if ($Settled) {
                        $compact = '11111111222233334444555555555555'
                        Get-EntraSeedData -Name 'EntraDirectoryExtensions' | ForEach-Object {
                            [PSCustomObject]@{ id = 'x'; name = 'extension_{0}_{1}' -f $compact, $_.Name }
                        }
                    }
                }
                if ($Case -eq 'the batch fails') {
                    Mock Invoke-EntraBatch { throw 'HTTP 503' }
                } else {
                    Mock Get-EntraSeededObject { throw 'HTTP 503' } -ParameterFilter { $Type -eq 'Users' }
                }

                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    New-EntraDirectoryExtension -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 9
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count $Patches
                if ($Preference -eq 'Stop') {
                    "$caught" | Should-Be "Failed to create extension 'labSeedTag': refused"
                } else {
                    $errors = @($received |
                            Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                    $errors | Should-BeCollection -Count 2
                    "$($errors[0])" | Should-Be "Failed to create extension 'labSeedTag': refused"
                    "$($errors[1])" | Should-Be $Text
                }
            }
        }

        It 'does the same for the others before the error under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraRequest {
                    throw 'Request_BadRequest'
                } -ParameterFilter {
                    $Method -eq 'POST' -and $Path -like '*/extensionProperties' -and $Body.name -eq 'labSeedTag'
                }
                Mock Invoke-EntraRequest {
                    $compact = '11111111222233334444555555555555'
                    Get-EntraSeedData -Name 'EntraDirectoryExtensions' | Select-Object -Skip 1 | ForEach-Object {
                        $name = 'extension_{0}_{1}' -f $compact, $_.Name
                        [PSCustomObject]@{ id = "id-$name"; name = $name }
                    }
                } -ParameterFilter { $Method -eq 'GET' -and $Path -like '*/extensionProperties' }

                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    New-EntraDirectoryExtension -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $errors = @(@($received) + @($caught) |
                        Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-Be "Failed to create extension 'labSeedTag': Request_BadRequest"
                ($null -ne $caught) | Should-Be ($Preference -eq 'Stop')
                @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 9
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count 3
            }
        }

        It 'warns, and leaves nothing out, when it cannot list what it created' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    throw 'HTTP 503'
                } -ParameterFilter { $Method -eq 'GET' -and $Path -like '*/extensionProperties' }

                $runArgs = @{
                    PassThru = $true; SkipValues = $true; Confirm = $false
                    WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $output = @(New-EntraDirectoryExtension @runArgs)

                $output | Should-BeCollection -Count 10
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-Be 'Could not confirm which extension properties exist: HTTP 503'
            }
        }

        It 'creates no service principal when the look for one was refused, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraRequest { throw 'Graph is not available: HTTP 503' } -ParameterFilter {
                    $Method -eq 'GET' -and $Path -eq '/servicePrincipals'
                }

                $output = [System.Collections.Generic.List[object]]::new()
                $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
                $thrown = $null
                try {
                    New-EntraDirectoryExtension @runArgs -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $output.Add($_) }
                } catch {
                    $thrown = $_
                }

                $errors = @(@($output) + $thrown |
                        Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                $errors[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraExtensionPrincipalLookupFailed*'
                "$($errors[0])" | Should-BeLikeString '*so none was created: Graph is not available: HTTP 503.*'
                "$($errors[0].CategoryInfo.Category)" | Should-Be 'ReadError'
                @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 10
                Should-Invoke Invoke-EntraRequest -Times 0 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/servicePrincipals'
                }
            }
        }

        It 'reports a service principal Graph refused as an error' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest { } -ParameterFilter { $Method -eq 'GET' -and $Path -eq '/servicePrincipals' }
                Mock Invoke-EntraRequest {
                    throw 'Authorization_RequestDenied'
                } -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/servicePrincipals' }

                $output = @(New-EntraDirectoryExtension -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                "$($output[0])" | Should-BeLikeString ("Could not create the schema application's service principal: " +
                    '*Authorization_RequestDenied*Extension attributes cannot be written to until one exists.')
            }
        }

        It 'reports objects that did not receive their values as one error naming the first refusal' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = $false
                            Status = 400
                            Body = $null
                            Error = 'Request_BadRequest'
                        }
                    }
                }

                $output = @(New-EntraDirectoryExtension -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-HaveType ([System.Management.Automation.ErrorRecord])
                "$($output[0])" |
                    Should-Be '3 object(s) did not receive their extension values. First error: Request_BadRequest'
            }
        }
    }
}
