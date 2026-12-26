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
            'TestAnswer', 'TestAnswersBeforeWrite', 'TestExisting', 'TestExtensionsPresent', 'TestKept',
            'TestKeepPerRound', 'TestPending', 'TestPrincipalPattern', 'TestWrites'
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
                    'Users' { [PSCustomObject]@{ id = 'u1' } }
                    'Groups' { [PSCustomObject]@{ id = 'g1' } }
                    'Devices' { [PSCustomObject]@{ id = 'd1'; operatingSystem = 'Windows' } }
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

        It 'asks for the service principal with the retry that covers both wordings of the replication race' {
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
                'Authorization_RequestDenied: Insufficient privileges' | Should-NotMatchString $script:TestPrincipalPattern
            }
        }

        It 'creates again what the directory did not keep, until every extension exists' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 4

                $output = @(New-EntraDirectoryExtension -PassThru -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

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

                $output = @(New-EntraDirectoryExtension -PassThru -SkipValues -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 10
                $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                @($output | Where-Object { $_.Name -eq 'labBadgeId' }).Id | Should-BeLikeString 'id-extension_*_labBadgeId'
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
                    $available = @(Get-EntraSeedData -Name 'EntraDirectoryExtensions' | Select-Object -Skip $skip |
                            ForEach-Object { [PSCustomObject]@{ name = 'extension_{0}_{1}' -f $compact, $_.Name } })
                    [PSCustomObject]@{ value = $available }
                } -ParameterFilter { $Path -eq '/directoryObjects/getAvailableExtensionProperties' }
                Mock Invoke-EntraBatch {
                    $script:TestAnswersBeforeWrite = $script:TestAnswer
                }

                $output = @(New-EntraDirectoryExtension -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue)

                $script:TestAnswersBeforeWrite | Should-Be 6
                $output | Should-BeCollection -Count 10
                $warnings | Should-BeCollection -Count 0
            }
        }

        It 'warns, and writes no error, for an extension that is not yet available to write to' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    $compact = '11111111222233334444555555555555'
                    $available = @(Get-EntraSeedData -Name 'EntraDirectoryExtensions' | Select-Object -Skip 1 |
                            ForEach-Object { [PSCustomObject]@{ name = 'extension_{0}_{1}' -f $compact, $_.Name } })
                    [PSCustomObject]@{ value = $available }
                } -ParameterFilter { $Path -eq '/directoryObjects/getAvailableExtensionProperties' }

                $output = @(New-EntraDirectoryExtension -PassThru -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" |
                    Should-BeLikeString '1 extension attribute(s) exist but are not yet available to write to: labSeedTag.*'
            }
        }
    }

    Context 'Error Handling' {
        It 'names an extension that no round kept in one error, and does the rest, for a caller that lets it go on' {
            InModuleScope TestEnvironment {
                Set-TestLossyDirectory -KeepPerRound 0

                $output = @(New-EntraDirectoryExtension -ExtensionKey seedtag, badgeid -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].FullyQualifiedErrorId | Should-Be 'EntraExtensionNotKept,New-EntraDirectoryExtension'
                "$($output[0])" | Should-BeLikeString '2 extension attribute(s) do not exist, *: labSeedTag, labBadgeId. Run *'
                @($script:TestWrites | Where-Object { $_ -like 'PATCH *' }) | Should-BeCollection -Count 0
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
                } -ParameterFilter { $Method -eq 'POST' -and $Path -like '*/extensionProperties' -and $Body.name -eq 'labSeedTag' }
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

                $errors = @(@($received) + @($caught) | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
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

                $output = @(New-EntraDirectoryExtension -PassThru -SkipValues -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue)

                $output | Should-BeCollection -Count 10
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-Be 'Could not confirm which extension properties exist: HTTP 503'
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
