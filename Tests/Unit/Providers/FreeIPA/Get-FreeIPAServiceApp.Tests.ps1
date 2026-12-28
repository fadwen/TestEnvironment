#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The service-app status is the thing a person reads when a connect has failed. Pinned: the
    status never carries the password, while it proves the record's password by logging in
    with it.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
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
            'TestRecord'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Get-FreeIPAServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestRecord = Join-Path -Path $TestDrive -ChildPath 'ipa.example.com.freeipa.json'
            [System.IO.File]::WriteAllText($script:TestRecord, '{}')
            Mock Get-FreeIPACredentialPath { $script:TestRecord }
            Mock Import-FreeIPACredential {
                [PSCustomObject]@{ BaseUrl = 'https://ipa.example.com'; Username = 'zz-test-automation'; Password = 'RECORD-PASSWORD'; CaCertificate = '-----BEGIN CERTIFICATE-----'; Protection = 'DPAPI'; VaultName = $null; SecretName = $null; CreatedUtc = '2026-09-10T00:00:00Z'; Path = $Path }
            }
            $script:FreeIPAConnection = @{ BaseUrl = 'https://ipa.example.com'; Username = 'admin'; Password = 'ADMIN-PASSWORD'; AuthType = 'Credential'; Identity = 'admin'; CredentialPath = $null; Client = 'client' }
            Mock Invoke-FreeIPARequest { [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @('zz-test-automation') } } }
            Mock New-FreeIPAHttpClient {
                $client = [PSCustomObject]@{ Disposed = $false }
                $client | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed = $true }
                [PSCustomObject]@{ Client = $client; Cookies = $null }
            }
            Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $true; Reason = $null } }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { $script:FreeIPAConnection = $null }
    }

    Context 'Core Functionality' {

        It 'keeps the record path the connection was made with when -CredentialPath is only white space' {
            # A blank path once won over the connection's and the path was derived from the URL.
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection.CredentialPath = 'C:\custom.json'

                $null = Get-FreeIPAServiceApp -CredentialPath '   '

                Should-Invoke Get-FreeIPACredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq 'C:\custom.json'
                }
            }
        }

        It 'lets the path helper decide a padded -CredentialPath' {
            InModuleScope TestEnvironment {
                $null = Get-FreeIPAServiceApp -CredentialPath '  C:\x.json  '

                Should-Invoke Get-FreeIPACredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '  C:\x.json  '
                }
            }
        }

        It 'reports the record and whether the account exists, and never the password' {
            InModuleScope TestEnvironment {
                $s = Get-FreeIPAServiceApp
                $s.Username | Should-Be 'zz-test-automation'
                $s.AccountExists | Should-BeTrue
                $s.CredentialWorks | Should-BeNull
                $s.PinnedCa | Should-BeTrue
                $s.PSObject.Properties.Name | Should-NotContainCollection @('Password')
                ($s | ConvertTo-Json -Depth 3) | Should-NotMatchString 'RECORD-PASSWORD'
                Should-NotInvoke Connect-FreeIPASession
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ExclusiveFilter {
                    $Method -eq 'user_show' -and "$Arguments" -eq 'zz-test-automation' -and
                    $Connection.Username -eq 'admin'
                }
            }
        }

        It 'proves the stored password only under -TestCredential, with the record password and a client of its own' {
            InModuleScope TestEnvironment {
                $s = Get-FreeIPAServiceApp -TestCredential
                $s.CredentialWorks | Should-BeTrue
                Should-Invoke New-FreeIPAHttpClient -Times 1 -Exactly -ParameterFilter { $CaCertificate -like '-----BEGIN*' }
                Should-Invoke Connect-FreeIPASession -Times 1 -Exactly -ParameterFilter { $Connection.Username -eq 'zz-test-automation' -and $Connection.Password -eq 'RECORD-PASSWORD' }
            }
        }

        It 'says where the record would be when there is none' {
            InModuleScope TestEnvironment {
                Remove-Item $script:TestRecord -Force
                $s = Get-FreeIPAServiceApp -WarningVariable warnings -WarningAction SilentlyContinue
                $s | Should-BeNull
                @($warnings | Where-Object { $_ -like "*$($script:TestRecord)*New-TestServiceApp*" }).Count | Should-Be 1
            }
        }
    }

    Context 'Error Handling' {

        It 'says that the account is gone only when the realm says so' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    if ($IgnoreError -notcontains 'NotFound') { throw 'user not found' }
                }

                $output = @(Get-FreeIPAServiceApp 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].AccountExists | Should-Be $false
            }
        }

        It 'leaves AccountExists unknown, with a warning that says why, when the read was refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest { throw 'the service failed with HTTP 503' }

                $output = @(Get-FreeIPAServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                "$($output[0])" | Should-BeLikeString '*whether it exists is not known*HTTP 503'
                $output[1].Username | Should-Be 'zz-test-automation'
                $output[1].AccountExists | Should-BeNull
            }
        }

        It 'does not ask another realm than the one of the record, and says so' {
            InModuleScope TestEnvironment {
                $script:FreeIPAConnection.BaseUrl = 'https://other.example.com'

                $output = @(Get-FreeIPAServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                $text = '*https://ipa.example.com and*connected to https://other.example.com,*not known*'
                "$($output[0])" | Should-BeLikeString $text
                $output[1].AccountExists | Should-BeNull
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }

        It 'reports a password that no longer authenticates as not working, without throwing' {
            InModuleScope TestEnvironment {
                Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $false; Reason = 'invalid-password' } }
                $output = @(Get-FreeIPAServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].CredentialWorks | Should-BeFalse
            }
        }

        It 'leaves CredentialWorks unknown, with a warning that says why, when the realm did not decide' {
            InModuleScope TestEnvironment {
                Mock Connect-FreeIPASession { throw 'FreeIPA login answered HTTP 503' }

                $output = @(Get-FreeIPAServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                "$($output[0])" | Should-BeLikeString '*whether it works is not known*HTTP 503'
                $output[1].AccountExists | Should-BeTrue
                $output[1].CredentialWorks | Should-BeNull
            }
        }
    }
}
