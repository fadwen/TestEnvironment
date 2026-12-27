#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What the status of the service app says about the tenant. A reader who is told that the application
    does not exist bootstraps another one, so that is said only when Graph says it.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path $PSScriptRoot -Parent
    foreach ($level in 1..3) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'TestRecord', 'TestAnswer'
    }
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Get-EntraServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestRecord = Join-Path -Path $TestDrive -ChildPath 'tenant-1.json'
            $record = @{
                tenantId = 'tenant-1'; tenantName = 'Contoso'; displayName = 'ZZ-TEST-Automation'
                clientId = 'client-1'; applicationObjectId = 'app-1'; servicePrincipalId = 'sp-1'
                certificateThumbprint = 'AA'; certificateExpires = $null; createdOn = $null
                grantedPermissions = @('User.ReadWrite.All')
            }
            [System.IO.File]::WriteAllText($script:TestRecord, ($record | ConvertTo-Json))
            $script:EntraConnection = @{ TenantId = 'tenant-1'; GraphBaseUri = 'https://graph.example.com' }

            Mock Get-TestCredentialPath { $script:TestRecord }
            Mock Get-EntraKeyProtection { 'CertificateStore' }
            Mock Get-TestCertificate { }
            Mock Get-EntraSeedData {
                [PSCustomObject]@{ AppRoleId = 'role-1'; Permission = 'User.ReadWrite.All' }
            }

            # One answer for the application and one for its consents: Found, or the status of a failure.
            $script:TestAnswer = @{ Application = 'Found'; Assignments = 'Found' }
            Mock Invoke-EntraRequest {
                $isApplication = $Path -eq '/applications/app-1'
                $answer = $script:TestAnswer[$(if ($isApplication) { 'Application' } else { 'Assignments' })]
                if ($answer -ne 'Found') {
                    $exception = [System.InvalidOperationException]::new("Graph failed with HTTP $answer")
                    $exception.Data['EntraStatusCode'] = $answer
                    throw $exception
                }
                if ($isApplication) { return [PSCustomObject]@{ id = 'app-1' } }
                [PSCustomObject]@{ appRoleId = 'role-1' }
                [PSCustomObject]@{ appRoleId = 'role-unknown' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'reports the application and what it is consented for now' {
            InModuleScope TestEnvironment {
                $output = @(Get-EntraServiceApp 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-HaveType 'EntraServiceAppStatus'
                $output[0].ApplicationExists | Should-Be $true
                $output[0].GrantedNow | Should-BeCollection @('role-unknown', 'User.ReadWrite.All')
            }
        }

        It 'does not know about the application <Case>, and asks nothing' -ForEach @(
            @{ Case = 'without a connection'; Tenant = $null }
            @{ Case = 'when connected to another tenant'; Tenant = 'tenant-2' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Tenant = $Tenant } {
                param($Tenant)
                $script:EntraConnection = if ($Tenant) { @{ TenantId = $Tenant } } else { $null }

                $status = Get-EntraServiceApp -TenantId 'tenant-1'

                $status.ClientId | Should-Be 'client-1'
                $status.ApplicationExists | Should-BeNull
                $null -eq $status.GrantedNow | Should-BeTrue
                Should-NotInvoke Invoke-EntraRequest
            }
        }
    }

    Context 'Error Handling' {

        It 'says that the application is gone when Graph answers 404, and that nothing is granted' {
            InModuleScope TestEnvironment {
                $script:TestAnswer.Application = 404

                $output = @(Get-EntraServiceApp 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].ApplicationExists | Should-Be $false
                $null -ne $output[0].GrantedNow | Should-BeTrue
                @($output[0].GrantedNow).Count | Should-Be 0
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly
            }
        }

        It 'leaves both unknown, with a warning that says why, when the application could not be read' {
            InModuleScope TestEnvironment {
                $script:TestAnswer.Application = 503

                $output = @(Get-EntraServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                "$($output[0])" | Should-BeLikeString '*whether it exists is not known*HTTP 503'
                $output[1].ApplicationExists | Should-BeNull
                $null -eq $output[1].GrantedNow | Should-BeTrue
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly
            }
        }

        It 'still says that the application exists when only its consents could not be read' {
            InModuleScope TestEnvironment {
                $script:TestAnswer.Assignments = 403

                $output = @(Get-EntraServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                "$($output[0])" | Should-BeLikeString '*consented for, so it is not known*HTTP 403'
                $output[1].ApplicationExists | Should-Be $true
                $null -eq $output[1].GrantedNow | Should-BeTrue
            }
        }

        It 'reports no consent for an application that lost its service principal' {
            InModuleScope TestEnvironment {
                $script:TestAnswer.Assignments = 404

                $output = @(Get-EntraServiceApp 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].ApplicationExists | Should-Be $true
                $null -ne $output[0].GrantedNow | Should-BeTrue
                @($output[0].GrantedNow).Count | Should-Be 0
            }
        }
    }
}
