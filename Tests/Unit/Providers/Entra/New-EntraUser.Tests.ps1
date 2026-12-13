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
    }
}
