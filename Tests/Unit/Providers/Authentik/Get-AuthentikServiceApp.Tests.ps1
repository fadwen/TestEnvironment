#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The status of the module's own service account. It never carries the token, proves the stored
    credential only when asked, and says where the record would be when there is none.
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
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestRecord'
        )
    }
}


Describe 'Get-AuthentikServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestRecord = Join-Path -Path $TestDrive -ChildPath 'auth.example.com.serviceaccount.json'
            [System.IO.File]::WriteAllText($script:TestRecord, '{}')
            Mock Get-AuthentikCredentialPath { $script:TestRecord }
            Mock Import-AuthentikCredential {
                [PSCustomObject]@{ BaseUrl = 'https://auth.example.com'; Username = 'zz-test-automation'; UserPk = 42; Token = 'RECORD-TOKEN'; Protection = 'DPAPI'; VaultName = $null; SecretName = $null; CreatedUtc = '2026-09-10T00:00:00Z'; Path = $Path }
            }
            Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer SESSION-TOKEN'; AuthType = 'ApiToken'; Identity = 'akadmin'; CredentialPath = $null } }
            Mock Invoke-AuthentikRequest {
                if ($Path -eq '/core/users/me/') { return [PSCustomObject]@{ user = [PSCustomObject]@{ username = 'zz-test-automation' } } }
                [PSCustomObject]@{ pk = 42 }
            }
        }
    }

    Context 'Core Functionality' {

        It 'keeps the record path the connection was made with when -CredentialPath is only white space' {
            # A blank path once won over the connection's and the path was derived from the URL.
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer SESSION-TOKEN'; AuthType = 'ServiceAccount'; Identity = 'zz-test-automation'; CredentialPath = 'C:\custom.json' } }

                $null = Get-AuthentikServiceApp -CredentialPath '   '

                Should-Invoke Get-AuthentikCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq 'C:\custom.json'
                }
            }
        }

        It 'lets the path helper decide a padded -CredentialPath' {
            InModuleScope TestEnvironment {
                $null = Get-AuthentikServiceApp -CredentialPath '  C:\x.json  '

                Should-Invoke Get-AuthentikCredentialPath -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '  C:\x.json  '
                }
            }
        }

        It 'reports the record and whether the account exists, and never the token' {
            InModuleScope TestEnvironment {
                $s = Get-AuthentikServiceApp
                $s.Username | Should-Be 'zz-test-automation'
                $s.AccountExists | Should-BeTrue
                $s.CredentialWorks | Should-BeNull
                $s.PSObject.Properties.Name | Should-NotContainCollection @('Token')
                ($s | ConvertTo-Json -Depth 3) | Should-NotMatchString 'RECORD-TOKEN'
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Path -eq '/core/users/me/' }
            }
        }

        It 'proves the stored credential only under -TestCredential, with the record token and not the session one' {
            InModuleScope TestEnvironment {
                $s = Get-AuthentikServiceApp -TestCredential
                $s.CredentialWorks | Should-BeTrue
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Path -eq '/core/users/me/' -and $Connection.AuthorizationHeader -eq 'Bearer RECORD-TOKEN' }
            }
        }

        It 'says where the record would be when there is none' {
            InModuleScope TestEnvironment {
                Remove-Item $script:TestRecord -Force
                $s = Get-AuthentikServiceApp -WarningVariable warnings -WarningAction SilentlyContinue
                $s | Should-BeNull
                @($warnings | Where-Object { $_ -like "*$($script:TestRecord)*New-TestServiceApp*" }).Count | Should-Be 1
            }
        }
    }

    Context 'Error Handling' {

        It 'says that the account is gone only when the instance says so' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($IgnoreStatus -notcontains 404) { throw 'Authentik GET failed with HTTP 404' }
                }

                $output = @(Get-AuthentikServiceApp 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0].AccountExists | Should-Be $false
            }
        }

        It 'leaves AccountExists unknown, with a warning that says why, when the read was refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest { throw 'the service failed with HTTP 503' }

                $output = @(Get-AuthentikServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                "$($output[0])" | Should-BeLikeString '*whether it exists is not known*HTTP 503'
                $output[1].Username | Should-Be 'zz-test-automation'
                $output[1].AccountExists | Should-BeNull
            }
        }

        It 'does not ask another instance than the one of the record' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikConnection { @{ BaseUrl = 'https://other.example.com'; CredentialPath = $null } }

                (Get-AuthentikServiceApp).AccountExists | Should-BeNull

                Should-NotInvoke Invoke-AuthentikRequest
            }
        }

        It 'reports a credential that no longer authenticates as not working, without throwing' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Path -eq '/core/users/me/') { throw 'Authentik GET /core/users/me/ failed with HTTP 403: Token invalid/expired' }
                    [PSCustomObject]@{ pk = 42 }
                }
                (Get-AuthentikServiceApp -TestCredential).CredentialWorks | Should-BeFalse
            }
        }
    }
}
