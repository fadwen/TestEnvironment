#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Every Okta call is mocked, so this suite touches no tenant and burns none of the ten user
    slots it exists to protect.

    What it pins is the handful of decisions in New-OktaUser that are silent when wrong:
    the seed tag that teardown depends on, the activate flag that decides whether Okta emails
    a real address, and the fact that a password is always sent.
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
    # The variable a test writes into the module's scope, which every test file shares.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @('SentPasswords')
    }
}


Describe 'New-OktaUser' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-123456.okta.com'
                    AuthorizationHeader = 'SSWS test'
                    AuthType = 'ApiToken'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    ActiveUserLimit = 10
                    SeedMarker = '[OKTALAB-seed]'
                    SeedTag = 'OKTALAB-seed'
                }
            }

            Mock Invoke-OktaRequest {
                # The seeded contractors belong to a second user type, so the type list has to
                # resolve or their creation fails by design.
                if ($Method -eq 'GET' -and $Path -eq '/api/v1/meta/types/user') {
                    return @(
                        [PSCustomObject]@{ id = 'oty0'; name = 'user'; default = $true }
                        [PSCustomObject]@{ id = 'otyContractor'; name = 'oktalabContractor'; default = $false
                            description = 'A second user type. [OKTALAB-seed]'
                        }
                    )
                }
                # A GET for a specific login is the existence probe. A 404 is the state a first run
                # is in, and the request function gives nothing for one that its caller expects.
                if ($Method -eq 'GET' -and $Path -match '^/api/v1/users/.+') {
                    if ($IgnoreStatus -contains 404) { return $null }
                    throw 'Okta GET failed (HTTP 404): Not found'
                }
                if ($Method -eq 'POST' -and $Path -eq '/api/v1/users') {
                    return [PSCustomObject]@{ id = "id-$([Guid]::NewGuid())"; status = 'ACTIVE' }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every user of a run with one generated password, and another in the next run' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                $script:SentPasswords = [System.Collections.Generic.List[string]]::new()
                Mock Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/api/v1/users' } -MockWith {
                    $script:SentPasswords.Add($Body.credentials.password.value)
                    [PSCustomObject]@{ id = 'created'; status = 'ACTIVE' }
                }

                $first = New-OktaUser -UserCount 2 -PassThru -Confirm:$false
                $null = New-OktaUser -UserCount 2 -PassThru -Confirm:$false

                $script:SentPasswords | Should-BeCollection -Count 4
                $script:SentPasswords[1] | Should-Be $script:SentPasswords[0]
                $script:SentPasswords[2] | Should-NotBe $script:SentPasswords[0]
                $script:SentPasswords[0].Length | Should-Be 16
                ConvertFrom-TestSecureString -SecureString $first.GeneratedPassword | Should-Be $script:SentPasswords[0]
            }
        }

        It 'generates a password that holds no part of a login or a name' {
            InModuleScope TestEnvironment {
                Mock New-TestPassword { 'Generated-Value-1' }

                $null = New-OktaUser -UserCount 1 -PassThru -Confirm:$false

                Should-Invoke New-TestPassword -Times 1 -Exactly -ExclusiveFilter {
                    $NotContaining -contains 'awhitfield' -and $NotContaining -contains 'Whitfield'
                }
            }
        }

        It 'uses the password it was given, and neither returns nor writes it' {
            InModuleScope TestEnvironment {
                Mock New-TestPassword { throw 'no password should be generated' }
                Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }
                $own = ConvertTo-TestSecureString -PlainText 'chosen-value'

                $r = New-OktaUser -UserCount 1 -AccountPassword $own -ExportPasswordFile -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/api/v1/users' -and $Body.credentials.password.value -ceq 'chosen-value'
                }
                $r.GeneratedPassword | Should-BeNull
                Should-NotInvoke Export-TestPasswordDocumentation
            }
        }

        It 'writes the generated password to a file only under -ExportPasswordFile' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }

                $without = New-OktaUser -UserCount 1 -PassThru -Confirm:$false
                Should-NotInvoke Export-TestPasswordDocumentation
                $with = New-OktaUser -UserCount 1 -ExportPasswordFile -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $without.PasswordFile | Should-BeNull
                $with.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
            }
        }

        It 'creates every seeded user' {
            InModuleScope TestEnvironment {
                $result = New-OktaUser -PassThru -Confirm:$false
                $result | Should-HaveType 'OktaUserResult'
                @($result.Users)[0] | Should-HaveType 'OktaUser'
                $result.CreatedUsers | Should-Be 8
            }
        }

        It 'honours -UserCount so the licence ceiling can be respected' {
            InModuleScope TestEnvironment {
                $result = New-OktaUser -UserCount 3 -PassThru -Confirm:$false
                $result.CreatedUsers | Should-Be 3
            }
        }

        It 'creates only the tier asked for, which for Okta is everyone or nobody' {
            InModuleScope TestEnvironment {
                (New-OktaUser -Tier Core -PassThru -Confirm:$false).CreatedUsers | Should-Be 8
                (New-OktaUser -Tier Bulk -PassThru -Confirm:$false).CreatedUsers | Should-Be 0
                (New-OktaUser -Tier Core, Bulk -UserCount 2 -PassThru -Confirm:$false).CreatedUsers | Should-Be 2
            }
        }

        It 'stamps every user with the seed tag teardown identifies them by' {
            # Without this, Remove-OktaEnvironment falls back to the email domain alone, and a
            # user moved to another domain survives teardown silently.
            InModuleScope TestEnvironment {
                $null = New-OktaUser -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 8 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and
                    $Body.profile.labSeedTag -eq 'OKTALAB-seed'
                }
            }
        }

        It 'always sends a password, so Okta never emails the seeded address' -Tag 'Safety' {
            # Creating a user without credentials and activate=true makes Okta send a real
            # activation email. The addresses are under example.com, so nobody receives it, but
            # the tenant still records eight bounced activations.
            InModuleScope TestEnvironment {
                $null = New-OktaUser -PassThru -Confirm:$false

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and
                    -not $Body.credentials.password.value
                }
            }
        }

        It 'creates the staged user with activate=false' {
            InModuleScope TestEnvironment {
                $null = New-OktaUser -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and $Query.activate -eq 'false'
                }
            }
        }

        It 'suspends the user the CSV marks as suspended' {
            InModuleScope TestEnvironment {
                $null = New-OktaUser -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -match '/lifecycle/suspend$'
                }
            }
        }

        It 'creates everyone active when -SkipLifecycleStates is passed' {
            InModuleScope TestEnvironment {
                $null = New-OktaUser -SkipLifecycleStates -PassThru -Confirm:$false

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and $Query.activate -eq 'false'
                }
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -match '/lifecycle/suspend$'
                }
            }
        }

        It 'builds logins from the connection email domain rather than the CSV' {
            InModuleScope TestEnvironment {
                $null = New-OktaUser -UserCount 1 -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and
                    $Body.profile.login -eq 'awhitfield@oktalab.example.com'
                }
            }
        }

        It 'sends the non-ASCII display name unchanged' {
            # The seeded names carry accents specifically to expose encoding loss. If they are
            # normalised away on the request path, the test data stops testing anything.
            InModuleScope TestEnvironment {
                $null = New-OktaUser -UserCount 2 -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and
                    $Body.profile.displayName -eq ([string][char]0x4A + 'os' + [string][char]0xE9 + ' Ni' +
                        [string][char]0xF1 + 'o')
                }
            }
        }

        It 'puts the contractors on the second user type and nobody else' {
            # profile.userType is a free-text string; the type object is a real reference with its
            # own schema. Okta named them almost identically and they are unrelated, so this pins
            # which one is being set.
            InModuleScope TestEnvironment {
                $null = New-OktaUser -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 2 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and
                    $Body.type.id -eq 'otyContractor'
                }
                Should-Invoke Invoke-OktaRequest -Times 6 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and -not $Body.type
                }
            }
        }

        It 'sends the contractor-only attributes only to contractors' {
            # labAgencyName lives on the Contractor schema alone. Sending it to a default user is a
            # 400, so it has to follow the type rather than being set unconditionally.
            InModuleScope TestEnvironment {
                $null = New-OktaUser -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 2 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and
                    $Body.profile.labAgencyName
                }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-OktaUser -WhatIf

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users'
                }
            }
        }

        It 'updates rather than duplicates a user that already exists' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET' -and $Path -match '^/api/v1/users/.+') {
                        return [PSCustomObject]@{ id = 'existing'; status = 'ACTIVE' }
                    }
                    return [PSCustomObject]@{ id = 'existing'; status = 'ACTIVE' }
                }

                $result = New-OktaUser -UserCount 2 -PassThru -Confirm:$false

                $result.CreatedUsers | Should-Be 0
                $result.UpdatedUsers | Should-Be 2
                # Nobody has the password this run generated.
                $result.GeneratedPassword | Should-BeNull
            }
        }
    }

    Context 'Error Handling' {

        BeforeEach {
            InModuleScope TestEnvironment {
                Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }
                Mock Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/users' -and $Body.profile.login -like 'awhitfield@*'
                } -MockWith { throw 'Okta refused the user.' }
            }
        }

        It 'goes on past a refused user and keeps the password for a caller that lets it' {
            InModuleScope TestEnvironment {
                $output = New-OktaUser -UserCount 3 -ExportPasswordFile -PassThru -Confirm:$false -ErrorAction Continue -WarningAction SilentlyContinue 2>&1
                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $results = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                $errors | Should-BeCollection -Count 1
                $results | Should-BeCollection -Count 1
                $results[0].CreatedUsers | Should-Be 2
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
            }
        }

        It 'leaves out a user it could not look up, for a caller that <Preference>' -Tag 'Safety' -ForEach @(
            @{ Preference = 'lets it go on'; Action = 'Continue' }
            @{ Preference = 'asked to stop'; Action = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Action = $Action } {
                param($Action)
                Mock Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'GET' -and $Path -like '/api/v1/users/awhitfield*'
                } -MockWith { throw 'Okta GET failed (HTTP 503).' }

                $received = [System.Collections.Generic.List[object]]::new()
                $raised = $null
                try {
                    New-OktaUser -UserCount 3 -PassThru -Confirm:$false -ErrorAction $Action 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $raised = $_
                }

                $isError = { $_ -is [System.Management.Automation.ErrorRecord] }
                $errors = @(@($received | Where-Object -FilterScript $isError) + @($raised) | Where-Object { $_ })
                $errors | Should-BeCollection -Count 1
                "$($errors[0])" | Should-BeLikeString 'Failed to create awhitfield@*(HTTP 503).'
                $results = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                $results | Should-BeCollection -Count 1
                $results[0].CreatedUsers | Should-Be 2
                Should-NotInvoke Invoke-OktaRequest -ParameterFilter {
                    $Method -eq 'POST' -and $Body.profile.login -like 'awhitfield@*'
                }
            }
        }

        It 'keeps the password when every creation failed, because one of them may have made its user' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/api/v1/users' } -MockWith {
                    throw 'Okta POST /api/v1/users failed: The connection was closed.'
                }

                $output = @(New-OktaUser -UserCount 1 -PassThru -Confirm:$false -ErrorAction Continue 2>&1)
                $results = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                $results | Should-BeCollection -Count 1
                $results[0].CreatedUsers | Should-Be 0
                $results[0].GeneratedPassword | Should-HaveType ([System.Security.SecureString])
            }
        }

        It 'does the same work for a caller that asked to stop, and ends on the error after the result' {
            InModuleScope TestEnvironment {
                $received = [System.Collections.Generic.List[object]]::new()
                {
                    New-OktaUser -UserCount 3 -ExportPasswordFile -PassThru -Confirm:$false -ErrorAction Stop -WarningAction SilentlyContinue |
                        ForEach-Object { $received.Add($_) }
                } | Should-Throw -ExceptionMessage '*Okta refused the user*'

                $received | Should-BeCollection -Count 1
                $received[0].CreatedUsers | Should-Be 2
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
            }
        }
    }
}
