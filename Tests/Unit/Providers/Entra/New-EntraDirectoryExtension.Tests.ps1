#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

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
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestExtensionsPresent', 'TestPrincipalPattern', 'TestWrites'
        )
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

        It 'warns, and writes no error, for an extension the directory has not listed yet' {
            InModuleScope TestEnvironment {
                # The listing leaves out the first seeded extension every time it is read.
                Mock Invoke-EntraRequest {
                    $compact = '11111111222233334444555555555555'
                    Get-EntraSeedData -Name 'EntraDirectoryExtensions' | Select-Object -Skip 1 | ForEach-Object {
                        $name = 'extension_{0}_{1}' -f $compact, $_.Name
                        [PSCustomObject]@{ id = "id-$name"; name = $name }
                    }
                } -ParameterFilter { $Method -eq 'GET' -and $Path -like '*/extensionProperties' }

                $output = @(New-EntraDirectoryExtension -PassThru -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                $output | Should-All { $_ -isnot [System.Management.Automation.ErrorRecord] }
                $unconfirmed = @($warnings | Where-Object { "$_" -like '*could not be confirmed*' })
                $unconfirmed | Should-BeCollection -Count 1
                "$($unconfirmed[0])" |
                    Should-Be '1 extension attribute(s) could not be confirmed and are excluded: labSeedTag'
                @($output | Where-Object { $_.Name -eq 'labSeedTag' }) | Should-BeCollection -Count 0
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
