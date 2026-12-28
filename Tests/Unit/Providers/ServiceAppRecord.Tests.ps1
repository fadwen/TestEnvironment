#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A bootstrap of a second account on a host where the credential record of the first one is.
    The record is named after the host alone, so without the check the first account kept working
    and the only copy of its credential was written over.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Answer', 'AppExists', 'Change', 'Changes', 'FirstAccount', 'LabConnection', 'RecordPath'
        )
    }
}

Describe 'The credential record of another account' -Tag 'Unit', 'Public', 'Safety' {

    BeforeDiscovery {
        $script:Providers = @(
            @{ Provider = 'Okta'; Text = '{"orgUrl":"https://lab.example.com","clientId":"first","appId":"first"}'
                Own = '{"orgUrl":"https://lab.example.com","clientId":"old","appId":"old"}'
            }
            @{ Provider = 'Authentik'; Text = '{"baseUrl":"https://lab.example.com","username":"first","userPk":7}'
                Own = '{"baseUrl":"https://lab.example.com","username":"zz-test-automation","userPk":8}'
            }
            @{ Provider = 'FreeIPA'; Text = '{"baseUrl":"https://lab.example.com","username":"first"}'
                Own = '{"baseUrl":"https://lab.example.com","username":"zz-test-automation"}'
            }
        )
    }

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:RecordPath = Join-Path -Path $TestDrive -ChildPath 'record.json'
            $script:FirstAccount = 'exists'
            $script:AppExists = $false
            $script:Changes = [System.Collections.Generic.List[string]]::new()
            $script:LabConnection = @{
                BaseUrl = 'https://lab.example.com'; OrgUrl = 'https://lab.example.com'; AuthType = 'ApiToken'
                Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; Identity = 'admin'
            }
            foreach ($name in 'Okta', 'Authentik', 'FreeIPA') {
                Mock -CommandName "Get-${name}Connection" -MockWith { $script:LabConnection }
                Mock -CommandName "Get-${name}CredentialPath" -MockWith { $script:RecordPath }
            }
            $script:Answer = {
                if ($script:FirstAccount -eq 'unknown') { throw 'HTTP 503' }
                if ($script:FirstAccount -eq 'exists') {
                    [PSCustomObject]@{ id = 'first'; label = 'First app'; pk = 7; username = 'first' }
                }
            }
            # The first change ends the command: what matters is whether it gets that far.
            $script:Change = { param($Name) $script:Changes.Add($Name); throw 'reached the change' }
            Mock Invoke-OktaRequest {
                if ($Method -ne 'GET') { & $script:Change "$Method $Path" }
                if ($Path -ne '/api/v1/apps') { return & $script:Answer }
                if ($script:AppExists) { [PSCustomObject]@{ id = 'old'; label = 'ZZ-TEST- Test Environment Automation' } }
            }
            Mock Invoke-AuthentikRequest {
                if ($Method -ne 'GET') { & $script:Change "$Method $Path" }
                if ($Path -ne '/core/users/') { return & $script:Answer }
                if ($script:AppExists) { [PSCustomObject]@{ pk = 8; username = 'zz-test-automation' } }
            }
            Mock Invoke-FreeIPARequest {
                if ($Method -ne 'user_show') { & $script:Change $Method }
                if ("$Arguments" -eq 'first') { return & $script:Answer }
                if ($script:AppExists) { [PSCustomObject]@{ result = [PSCustomObject]@{} } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'the <Provider> bootstrap goes on when <Case>' -ForEach @(
            foreach ($provider in $script:Providers) {
                @{ Provider = $provider.Provider; Case = 'the account in the record is gone'; Text = $provider.Text; First = 'gone'; Force = $false }
                @{ Provider = $provider.Provider; Case = 'it replaces the account in the record'; Text = $provider.Own; First = 'unknown'; Force = $true }
                @{ Provider = $provider.Provider; Case = '-Force meets a record that is not JSON'; Text = 'not json'; First = 'unknown'; Force = $true }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Provider = $Provider; Text = $Text; First = $First; Replace = $Force } {
                param($Provider, $Text, $First, $Replace)
                [System.IO.File]::WriteAllText($script:RecordPath, $Text)
                $script:FirstAccount = $First
                $script:AppExists = $Replace

                $bootstrap = "New-${Provider}ServiceApp"
                $appArgs = @{ Force = $Replace; Confirm = $false; WarningAction = 'SilentlyContinue' }
                { & $bootstrap @appArgs } |
                    Should-Throw -ExceptionMessage '*reached the change*'

                $script:Changes.Count | Should-BeGreaterThan 0
            }
        }
    }

    Context 'Error Handling' {

        It 'the <Provider> bootstrap changes nothing when <Case>' -ForEach @(
            foreach ($provider in $script:Providers) {
                foreach ($replace in $false, $true) {
                    $suffix = if ($replace) { ', also with -Force' } else { '' }
                    @{ Provider = $provider.Provider; Case = "the account in the record still exists$suffix"; Text = $provider.Text
                        First = 'exists'; Force = $replace; Id = 'TestCredentialRecordInUse,*'
                    }
                    @{ Provider = $provider.Provider; Case = "that account cannot be looked up$suffix"; Text = $provider.Text
                        First = 'unknown'; Force = $replace; Id = 'TestCredentialAccountUnknown,*'
                    }
                }
                @{ Provider = $provider.Provider; Case = 'the record is not JSON'; Text = 'not json'
                    First = 'unknown'; Force = $false; Id = 'TestCredentialRecordUnreadable,*'
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Provider = $Provider; Text = $Text; First = $First; Replace = $Force; Id = $Id } {
                param($Provider, $Text, $First, $Replace, $Id)
                [System.IO.File]::WriteAllText($script:RecordPath, $Text)
                $script:FirstAccount = $First
                $script:AppExists = $Replace

                $bootstrap = "New-${Provider}ServiceApp"
                $appArgs = @{ Force = $Replace; Confirm = $false }
                { & $bootstrap @appArgs } |
                    Should-Throw -FullyQualifiedErrorId $Id -ExceptionMessage '*-CredentialPath*'

                $script:Changes | Should-BeCollection -Count 0
                [System.IO.File]::ReadAllText($script:RecordPath) | Should-Be $Text
            }
        }

        It 'the Authentik bootstrap changes nothing when the number in the record belongs to another name' {
            InModuleScope TestEnvironment {
                $text = '{"baseUrl":"https://lab.example.com","username":"renamed","userPk":7}'
                [System.IO.File]::WriteAllText($script:RecordPath, $text)

                { New-AuthentikServiceApp -Confirm:$false } |
                    Should-Throw -FullyQualifiedErrorId 'TestCredentialAccountUnknown,*' -ExceptionMessage (
                        "*'renamed' with the number 7*'first' now*-CredentialPath*")

                $script:Changes | Should-BeCollection -Count 0
                [System.IO.File]::ReadAllText($script:RecordPath) | Should-Be $text
            }
        }
    }
}
