#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    What the status of the service app says about the tenant. A reader who is told that the application
    does not exist bootstraps another one, so that is said only when Graph says it. The same holds for a
    credential, which is called refused only when Entra refused it, and for a key in a vault that could not
    be read, which is not called missing.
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
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestRecord', 'TestAnswer', 'TestStatus', 'TestKey'
        )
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
                $isApplication = $Path -eq "/applications(appId='client-1')"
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

        It 'asks the tenant of the record, whatever the case of its id' {
            InModuleScope TestEnvironment {
                $script:EntraConnection.TenantId = 'TENANT-1'

                (Get-EntraServiceApp).ApplicationExists | Should-Be $true
            }
        }

        It 'does not know about the application <Case>, and asks nothing' -ForEach @(
            @{ Case = 'without a connection'; Tenant = $null }
            @{ Case = 'when connected to another tenant, and says so'; Tenant = 'tenant-2' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Tenant = $Tenant } {
                param($Tenant)
                $script:EntraConnection = if ($Tenant) { @{ TenantId = $Tenant } } else { $null }

                $output = @(Get-EntraServiceApp -TenantId 'tenant-1' 3>&1)

                if ($Tenant) {
                    $output | Should-BeCollection -Count 2
                    "$($output[0])" | Should-BeLikeString '*tenant tenant-1 and*to tenant tenant-2,*not known*'
                } else {
                    $output | Should-BeCollection -Count 1
                }
                $status = $output[-1]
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

        It 'answers <Expected> for a credential that the token endpoint meets with <Case>' -ForEach @(
            @{ Case = 'HTTP 200'; Status = 200; Expected = 'true' }
            @{ Case = 'HTTP 400'; Status = 400; Expected = 'false' }
            @{ Case = 'HTTP 401'; Status = 401; Expected = 'false' }
            @{ Case = 'HTTP 408'; Status = 408; Expected = 'unknown' }
            @{ Case = 'HTTP 429'; Status = 429; Expected = 'unknown' }
            @{ Case = 'HTTP 503'; Status = 503; Expected = 'unknown' }
            @{ Case = 'no answer'; Status = 0; Expected = 'unknown' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Status = $Status; Expected = $Expected } {
                param($Status, $Expected)
                $script:TestStatus = $Status
                Mock Get-TestCertificate { 'the key' }
                Mock New-EntraClientAssertion { 'signed' } -RemoveParameterType 'Certificate'
                Mock Get-EntraTokenRole { 'User.ReadWrite.All' }
                Mock Invoke-TestWebRequest {
                    if ($script:TestStatus -eq 200) {
                        return [PSCustomObject]@{ Content = '{"access_token":"t","expires_in":3600}' }
                    }
                    if ($script:TestStatus -eq 0) { throw 'the connection was closed' }
                    throw (New-TestWebRequestError -Method POST -Uri $Uri -StatusCode $script:TestStatus)
                }

                $output = @(Get-EntraServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count $(if ($Expected -eq 'unknown') { 2 } else { 1 })
                $answer = $output[-1].CredentialWorks
                $(if ($null -eq $answer) { 'unknown' } else { "$answer".ToLowerInvariant() }) | Should-Be $Expected
                if ($Expected -eq 'unknown') {
                    "$($output[0])" | Should-BeLikeString '*whether it works is not known*Token request failed*'
                }
                $output[-1].CertificatePresent | Should-Be $true
                Should-Invoke Invoke-TestWebRequest -Times 1 -Exactly
            }
        }

        It 'answers <Expected> for a key that is <Case>' -ForEach @(
            @{ Case = 'not in the certificate store'; Protection = 'CertificateStore'; Expected = 'false' }
            @{ Case = 'in a vault that could not be read'; Protection = 'SecretStore'; Expected = 'unknown' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Protection = $Protection; Expected = $Expected } {
                param($Protection, $Expected)
                $script:TestKey = $Protection
                Mock Get-EntraKeyProtection { $script:TestKey }
                Mock Get-TestCertificate { throw 'No certificate with that thumbprint' }
                Mock Get-EntraStoredCredential { throw 'The SecretStore could not be opened' }
                Mock Get-EntraAccessToken { }

                $output = @(Get-EntraServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count $(if ($Expected -eq 'unknown') { 2 } else { 1 })
                foreach ($answer in $output[-1].CertificatePresent, $output[-1].CredentialWorks) {
                    $(if ($null -eq $answer) { 'unknown' } else { "$answer".ToLowerInvariant() }) |
                        Should-Be $Expected
                }
                if ($Expected -eq 'unknown') {
                    "$($output[0])" | Should-BeLikeString '*whether it is there is not known*could not be opened'
                }
                Should-NotInvoke Get-EntraAccessToken
            }
        }
    }
}
