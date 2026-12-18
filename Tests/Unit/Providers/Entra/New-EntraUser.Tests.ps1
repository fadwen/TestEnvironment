#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    A user Graph refuses is an error the seed counts as a failed step. A user that already
    exists is a re-run over a seeded tenant, and is not.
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
            'CreateRefusal'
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
            Mock Get-EntraSeededObject { @([PSCustomObject]@{ id = 'au-users'; displayName = 'ZZ-TEST-Users' }) }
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

        It 'takes a user that already exists as there, and writes no error for it' {
            InModuleScope TestEnvironment {
                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $created = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $created | Should-BeCollection -Count 1
            }
        }

        It 'warns, and writes no error, when the Users administrative unit does not exist' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeededObject { }

                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Key | Should-Be 'zmueller'
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString 'No ZZ-TEST-Users administrative unit exists*'
                Should-Invoke -CommandName Add-EntraUnitMember -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'reports a user Graph refused for any other reason as an error' {
            InModuleScope TestEnvironment {
                $script:CreateRefusal = 'Request_BadRequest: The specified password does not comply with password complexity requirements.'

                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString "Could not create user 'hkobayashi'*complexity*"
            }
        }

        It 'reports users that were created and could not be tagged as one error' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        $refused = $item.Method -eq 'PATCH'
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = -not $refused
                            Status = if ($refused) { 403 } else { 201 }
                            Body = if ($refused) { $null } else { [PSCustomObject]@{ id = "id-$($item.Reference)" } }
                            Error = if ($refused) { 'Authorization_RequestDenied' } else { $null }
                        }
                    }
                }

                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString '2 user(s) were created but could not be tagged.*'
                @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) | Should-BeCollection -Count 2
            }
        }

        It 'reports manager relationships Graph refused as one error naming the first refusal' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeedData {
                    foreach ($row in @{ Key = 'zmueller'; Manager = 'hkobayashi' }, @{ Key = 'hkobayashi'; Manager = '' }) {
                        [PSCustomObject]@{
                            Key = $row.Key; DisplayName = $row.Key; GivenName = ''; Surname = ''; Department = ''
                            JobTitle = ''; EmployeeId = ''; EmployeeType = ''; UsageLocation = 'US'
                            AccountEnabled = 'TRUE'; Manager = $row.Manager; Tier = 'Core'
                        }
                    }
                }
                Mock Invoke-EntraBatch {
                    foreach ($item in $Request) {
                        $refused = $item.Method -eq 'PUT'
                        [PSCustomObject]@{
                            PSTypeName = 'EntraBatchResult'
                            Reference = $item.Reference
                            Success = -not $refused
                            Status = if ($refused) { 403 } else { 201 }
                            Body = if ($refused) { $null } else { [PSCustomObject]@{ id = "id-$($item.Reference)" } }
                            Error = if ($refused) { 'Authorization_RequestDenied' } else { $null }
                        }
                    }
                }

                $output = @(New-EntraUser -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" |
                    Should-Be '1 manager relationship(s) could not be set. First error: Authorization_RequestDenied'
                @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) | Should-BeCollection -Count 2
            }
        }
    }
}
