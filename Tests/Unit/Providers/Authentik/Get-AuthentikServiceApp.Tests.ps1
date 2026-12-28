#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The status of the module's own service account. It never carries the token, proves the stored
    credential only when asked, and says where the record would be when there is none. It calls the account
    gone and the token refused only when the instance has said so, because a reader acts on both.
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
            'TestRecord', 'TestUrl', 'TestStatus', 'TestAnswer'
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
                [PSCustomObject]@{ pk = 42; username = 'zz-test-automation' }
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
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ExclusiveFilter {
                    $Path -eq '/core/users/42/' -and $Connection.AuthorizationHeader -eq 'Bearer SESSION-TOKEN'
                }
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

        It 'does not ask another instance than the one of the record, and says so: <Url>' -ForEach @(
            @{ Url = 'https://other.example.com' }
            @{ Url = 'https://auth.example.com:9443' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Url = $Url } {
                param($Url)
                $script:TestUrl = $Url
                Mock Get-AuthentikConnection { @{ BaseUrl = $script:TestUrl; CredentialPath = $null } }

                $output = @(Get-AuthentikServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                $output[0] | Should-HaveType ([System.Management.Automation.WarningRecord])
                "$($output[0])" | Should-BeLikeString "*https://auth.example.com and*connected to $Url,*not known*"
                $output[1].AccountExists | Should-BeNull
                Should-NotInvoke Invoke-AuthentikRequest
            }
        }

        It 'does not take another account with the number of the record for the account' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest { [PSCustomObject]@{ pk = 42; username = 'someone-else' } }

                $output = @(Get-AuthentikServiceApp 3>&1)

                $output | Should-BeCollection -Count 2
                "$($output[0])" | Should-BeLikeString "*not known*'zz-test-automation'*42*'someone-else' now*"
                $output[1].AccountExists | Should-BeNull
            }
        }

        It 'says that a token works under another name, because the account was renamed' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    $account = [PSCustomObject]@{ pk = 42; username = 'renamed-automation' }
                    if ($Path -eq '/core/users/me/') { [PSCustomObject]@{ user = $account } } else { $account }
                }

                $output = @(Get-AuthentikServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count 3
                "$($output[0])" | Should-BeLikeString '*whether it exists is not known*'
                "$($output[1])" |
                    Should-BeLikeString "*signs in as 'renamed-automation'*'zz-test-automation'*renamed.*"
                $output[2].CredentialWorks | Should-BeTrue
                $output[2].AccountExists | Should-BeNull
            }
        }

        It 'does not know whether a token works when the answer names no user: <Case>' -ForEach @(
            @{ Case = 'an empty answer'; Json = '' }
            @{ Case = 'no user'; Json = '{ "detail": "hello" }' }
            @{ Case = 'a user without a name'; Json = '{ "user": { "pk": 42 } }' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Json = $Json } {
                param($Json)
                $script:TestAnswer = if ($Json) { $Json | ConvertFrom-Json }
                Mock Invoke-AuthentikRequest {
                    if ($Path -eq '/core/users/me/') { return $script:TestAnswer }
                    [PSCustomObject]@{ pk = 42; username = 'zz-test-automation' }
                }

                $output = @(Get-AuthentikServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count 2
                "$($output[0])" | Should-BeLikeString '*whether it works is not known*names no user*'
                $output[1].CredentialWorks | Should-BeNull
            }
        }

        It 'answers <Expected> for a token that the instance meets with HTTP <Status>' -ForEach @(
            @{ Status = 401; Expected = 'false'; Warnings = 0 }
            @{ Status = 403; Expected = 'false'; Warnings = 0 }
            @{ Status = 503; Expected = 'unknown'; Warnings = 1 }
        ) {
            $case = @{ Status = $Status; Expected = $Expected; Warnings = $Warnings }
            InModuleScope TestEnvironment -Parameters $case {
                param($Status, $Expected, $Warnings)
                $script:TestStatus = $Status
                Mock Invoke-AuthentikRequest {
                    if ($Path -ne '/core/users/me/') {
                        return [PSCustomObject]@{ pk = 42; username = 'zz-test-automation' }
                    }
                    # As the real function raises it: the reply is on the inner exception.
                    $reply = New-TestWebRequestError -Method GET -Uri $Path -StatusCode $script:TestStatus
                    $message = "Authentik GET $Path failed with HTTP $script:TestStatus"
                    throw [System.Exception]::new($message, $reply.Exception)
                }

                $output = @(Get-AuthentikServiceApp -TestCredential 3>&1)

                $output | Should-BeCollection -Count (1 + $Warnings)
                $answer = $output[-1].CredentialWorks
                $(if ($null -eq $answer) { 'unknown' } else { "$answer".ToLowerInvariant() }) | Should-Be $Expected
                if ($Warnings) { "$($output[0])" | Should-BeLikeString '*whether it works is not known*HTTP 503' }
                $output[-1].AccountExists | Should-BeTrue
            }
        }
    }
}
