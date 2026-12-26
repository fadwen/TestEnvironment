#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A token is a credential, and two things about the seed's handling of them are pinned: the
    secret is never read back or returned, and the three expiry states the CSV describes -
    never, in twenty minutes, a day ago - reach the API as the expiring flag and an absolute
    time rather than as a minute count. Minutes, because an instance caps an app password at
    its default token duration and refuses a month. The identifier carries the slug prefix, which with the seeded
    owner is what teardown proves ownership by.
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
            'TestCreated'
        )
    }
}


Describe 'New-AuthentikToken' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Users') {
                    return @(
                        [PSCustomObject]@{ pk = 1; username = 'awhitfield' }
                        [PSCustomObject]@{ pk = 6; username = 'talvarez' }
                        [PSCustomObject]@{ pk = 10; username = 'svc-reporting' }
                    )
                }
                @()
            }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST' -and $Path -eq '/core/tokens/') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ identifier = $Body.identifier; key = 'SECRET-THAT-MUST-NOT-LEAK' }
                }
                return [PSCustomObject]@{ identifier = $Body.identifier }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every token on its seeded user with the slug prefix on the identifier' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikToken -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikTokenResult'
                @($r.Tokens) | Should-All { $_ | Should-HaveType 'AuthentikToken' }

                $r.TotalTokens | Should-Be 3
                $r.CreatedTokens | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0
                # The identifier has to be a string, not a one-element array: the loop variable once
                # shared its name with the [string[]] parameter and the JSON carried an array.
                @($script:TestCreated | Where-Object { $_.identifier -isnot [string] }) | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { -not $_.identifier.StartsWith('zz-test-') }) | Should-BeCollection -Count 0
                ($script:TestCreated | Where-Object { $_.identifier -eq 'zz-test-reporting-service' }).user | Should-Be 10
            }
        }

        It 'sends the three expiry states as the API expects them' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikToken -PassThru -Confirm:$false

                $never = $script:TestCreated | Where-Object { $_.identifier -eq 'zz-test-reporting-service' }
                $never.expiring | Should-BeFalse
                $never.ContainsKey('expires') | Should-BeFalse

                $soon = $script:TestCreated | Where-Object { $_.identifier -eq 'zz-test-ada-cli' }
                $soon.expiring | Should-BeTrue
                ([DateTimeOffset]::Parse($soon.expires)) | Should-BeGreaterThan ([DateTimeOffset]::UtcNow.AddMinutes(15))
                ([DateTimeOffset]::Parse($soon.expires)) | Should-BeLessThan ([DateTimeOffset]::UtcNow.AddMinutes(30))

                $stale = $script:TestCreated | Where-Object { $_.identifier -eq 'zz-test-tomas-stale' }
                ([DateTimeOffset]::Parse($stale.expires)) | Should-BeLessThan ([DateTimeOffset]::UtcNow)
                # An API token's expiry is server-assigned, so only an app password can be seeded expired.
                $stale.intent | Should-Be 'app_password'
                ($r.Tokens | Where-Object -Property Key -EQ -Value 'tomas-stale').Expired | Should-BeTrue
                ($r.Tokens | Where-Object -Property Key -EQ -Value 'ada-cli').Expired | Should-BeFalse
            }
        }

        It 'never returns or requests the secret' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikToken -PassThru -Confirm:$false

                ($r | ConvertTo-Json -Depth 5) | Should-NotMatchString 'SECRET-THAT-MUST-NOT-LEAK'
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Path -like '*view_key*' }
            }
        }

        It 'updates a token that already exists by its identifier' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Users') { return @([PSCustomObject]@{ pk = 1; username = 'awhitfield' }) }
                    if ($Type -eq 'Tokens') { return @([PSCustomObject]@{ identifier = 'zz-test-ada-cli' }) }
                    @()
                }

                $r = New-AuthentikToken -Identifier ada-cli -PassThru -Confirm:$false

                $r.UpdatedTokens | Should-Be 1
                # A PATCH that omits the owner reassigns the token to the caller, verified live, so
                # the update always carries it.
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Path -eq '/core/tokens/zz-test-ada-cli/' -and $Body.user -eq 1 }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikToken -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }

    Context 'Error Handling' {

        It 'skips a token whose user does not exist and reports it' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @() }

                $r = New-AuthentikToken -Identifier ada-cli -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedTokens | Should-Be 0
                @($r.Errors).Count | Should-Be 1
            }
        }
    }
}
