#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Users carry the two pieces of evidence teardown needs - the seed path and the tag - and
    the memberships that give the groups their shape. A user created outside the path, or
    without the tag, survives a teardown that reports success; a membership that fails to
    resolve produces an empty group and a report that looks wrong for the wrong reason. Both
    are pinned, along with the password being set only when one is supplied, and only on a user
    that the run creates.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'A placeholder password typed into a test.')]
param()

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:GroupKeys = @((Import-Csv -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Authentik\Data\AuthentikGroups.csv') -Encoding UTF8).Name)
    $script:UserRows = @(Import-Csv -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Authentik\Data\AuthentikUsers.csv') -Encoding UTF8)
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'SeededGroupKeys', 'TestCreated'
        )
    }
}


Describe 'New-AuthentikUser' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ groupKeys = $script:GroupKeys } {
            param($groupKeys)
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            # Every seeded group exists, as it would after the groups step has run. The keys
            # are parked in module scope because a mock body runs there, not here.
            $script:SeededGroupKeys = $groupKeys
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Groups') {
                    return @($script:SeededGroupKeys | ForEach-Object {
                            [PSCustomObject]@{ pk = "pk-$_"; name = "ZZ-TEST-$_"; attributes = [PSCustomObject]@{ labKey = $_ } }
                        })
                }
                @()
            }

            # Pester's mocks live in this runspace and reach no worker, so the pool is replaced by a
            # body that runs the block inline, where the request mock above still applies.
            Mock Invoke-TestParallel {
                $i = 0
                foreach ($item in @($InputObject)) {
                    $output = @()
                    $failure = $null
                    try { $output = @(& $ScriptBlock $item $Parameter) } catch { $failure = $_.Exception.Message }
                    [PSCustomObject]@{ Index = $i; Input = $item; Output = $output; Error = $failure; Warnings = @(); Success = ($null -eq $failure) }
                    $i++
                }
            }
            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST' -and $Path -eq '/core/users/') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ pk = $script:TestCreated.Count; username = $Body.username }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every user under the seed path with the tag, and no prefix on the username' {
            InModuleScope TestEnvironment -Parameters @{ expected = $script:UserRows.Count } {
                param($expected)
                $r = New-AuthentikUser -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikUserResult'
                @($r.Users) | Should-All { $_ | Should-HaveType 'AuthentikUser' }

                $r.TotalUsers | Should-Be $expected
                $r.CreatedUsers | Should-Be $expected
                $r.Errors | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { $_.path -ne 'zz-test' }) | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { $_.attributes.labSeedTag -ne 'ZZ-TEST-seed' }) | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { $_.username -like 'ZZ-TEST*' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates only the designed rows under -Tier Core, and only the volume under -Tier Bulk' {
            InModuleScope TestEnvironment -Parameters @{ bulk = @($script:UserRows | Where-Object -Property Tier -EQ -Value 'Bulk').Count } {
                param($bulk)
                $core = New-AuthentikUser -Tier Core -PassThru -Confirm:$false
                $core.TotalUsers | Should-Be 19
                @($script:TestCreated | ForEach-Object { $_.username }) | Should-ContainCollection @('awhitfield', 'svc-reporting')

                $script:TestCreated.Clear()
                $rest = New-AuthentikUser -Tier Bulk -PassThru -Confirm:$false
                $rest.TotalUsers | Should-Be $bulk
                @($script:TestCreated | Where-Object { $_.username -eq 'awhitfield' }) | Should-BeCollection -Count 0
            }
        }

        It 'places a bulk user in every group the CSV lists, by pk' {
            InModuleScope TestEnvironment -Parameters @{ row = ($script:UserRows | Where-Object -Property Username -EQ -Value 'adamb') } {
                param($row)
                $null = New-AuthentikUser -UserName adamb -Confirm:$false
                $script:TestCreated[0].groups | Should-BeCollection @($row.Groups -split ';' | ForEach-Object { "pk-$_" })
                $script:TestCreated[0].attributes.labIsContractor | Should-BeFalse
            }
        }

        It 'resolves memberships to the group pks' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikUser -UserName zmueller -Confirm:$false
                $script:TestCreated[0].groups | Should-BeCollection @('pk-All-Staff', 'pk-Dept-Engineering', 'pk-Team-Platform', 'pk-Site-Zurich')
            }
        }

        It 'keeps the disabled user disabled and the contractor flagged' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikUser -UserName talvarez, hkobayashi -Confirm:$false

                ($script:TestCreated | Where-Object -Property username -EQ -Value 'talvarez').is_active |
                    Should-BeFalse
                ($script:TestCreated | Where-Object -Property username -EQ -Value 'hkobayashi').attributes.labIsContractor | Should-BeTrue
                ($script:TestCreated | Where-Object -Property username -EQ -Value 'hkobayashi').type |
                    Should-Be 'external'
            }
        }

        It 'reports progress once per user and clears it, only when asked' {
            InModuleScope TestEnvironment {
                Mock Write-TestProgress { }

                $null = New-AuthentikUser -Tier Core -Confirm:$false
                Should-Invoke Write-TestProgress -Times 19 -Exactly -ParameterFilter { -not $Completed -and -not $ShowProgress }

                $null = New-AuthentikUser -Tier Core -ShowProgress -Confirm:$false
                Should-Invoke Write-TestProgress -Times 19 -Exactly -ParameterFilter { $ShowProgress -and -not $Completed }
                Should-Invoke Write-TestProgress -Times 1 -Exactly -ParameterFilter { $ShowProgress -and $Completed }
            }
        }

        It 'sets a password only when one is supplied' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikUser -UserName awhitfield -Confirm:$false
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Path -like '*/set_password/' }

                $password = ConvertTo-SecureString -String 'Lab-Pass-1' -AsPlainText -Force
                $r = New-AuthentikUser -UserName awhitfield -AccountPassword $password -PassThru -Confirm:$false

                $r.PasswordsSet | Should-Be 1
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Path -like '*/set_password/' -and $Body.password -eq 'Lab-Pass-1' }
            }
        }

        It 'leaves the password of a user that exists alone, and sets it on the one it creates' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Users') { [PSCustomObject]@{ pk = 42; username = 'mbell' } }
                }
                Mock Invoke-AuthentikRequest {
                    [PSCustomObject]@{ pk = $(if ($Path -eq '/core/users/42/') { 42 } else { 43 }) }
                }
                $runArgs = @{
                    UserName = 'mbell', 'awhitfield'; SkipGroups = $true; PassThru = $true; Confirm = $false
                    AccountPassword = ConvertTo-SecureString -String 'Lab-Pass-1' -AsPlainText -Force
                }

                $result = New-AuthentikUser @runArgs -ErrorAction Stop

                $result.UpdatedUsers | Should-Be 1
                $result.CreatedUsers | Should-Be 1
                $result.PasswordsSet | Should-Be 1
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -like '*/set_password/'
                }
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/core/users/43/set_password/'
                }
            }
        }

        It 'updates an existing user in place' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Users') { return @([PSCustomObject]@{ pk = 42; username = 'mbell' }) }
                    @()
                }
                Mock Invoke-AuthentikRequest { [PSCustomObject]@{ pk = 42; username = 'mbell' } }

                $r = New-AuthentikUser -UserName mbell -SkipGroups -PassThru -Confirm:$false

                $r.UpdatedUsers | Should-Be 1
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Path -eq '/core/users/42/' }
            }
        }

        It 'carries the accented names through unmangled' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikUser -UserName jnino, zmueller -PassThru -Confirm:$false
                $r.Users.Name | Should-BeCollection @(('Jos' + [string][char]0xE9 + ' Ni' + [string][char]0xF1 + 'o'), ('Zo' + [string][char]0xEB + ' M' + [string][char]0xFC + 'ller'))
            }
        }
    }

    Context 'Error Handling' {

        It 'counts a user whose password was refused as created, and says that no later run sets it' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest { throw "HTTP 400: This password is too common.`r`n" } -ParameterFilter {
                    $Path -like '*/set_password/'
                }
                $runArgs = @{
                    UserName = 'awhitfield'; SkipGroups = $true; PassThru = $true; Confirm = $false
                    AccountPassword = ConvertTo-SecureString -String 'Lab-Pass-1' -AsPlainText -Force
                }

                $output = @(New-AuthentikUser @runArgs -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                "$($output[1])" | Should-Be ("User 'awhitfield' was created without the password: " +
                    'HTTP 400: This password is too common. A later run leaves a user that exists alone, so set it in Authentik.')
                $output[1].FullyQualifiedErrorId | Should-Be 'AuthentikUserPasswordNotSet,New-AuthentikUser'
                $output[0].CreatedUsers | Should-Be 1
                $output[0].PasswordsSet | Should-Be 0
                $output[0].Errors | Should-BeCollection -Count 1
            }
        }

        It 'gives its result and one error when the workers cannot be started' {
            InModuleScope TestEnvironment {
                Mock Invoke-TestParallel { throw 'no runspace' }
                $runArgs = @{
                    UserName = 'awhitfield'; SkipGroups = $true; PassThru = $true; Confirm = $false
                }

                $output = @(New-AuthentikUser @runArgs -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                $output[0].CreatedUsers | Should-Be 0
                $output[0].Errors | Should-BeCollection -Count 1
                $output[0].Errors[0] |
                    Should-BeLikeString 'The workers that create the users ended early: no runspace. *'
                $output[1].FullyQualifiedErrorId | Should-Be 'AuthentikUserWorkersFailed,New-AuthentikUser'
            }
        }

        It 'names the users that were made before the workers ended, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-TestParallel {
                    foreach ($item in @($InputObject)[0..1]) {
                        [PSCustomObject]@{
                            Input = $item; Output = @(& $ScriptBlock $item $Parameter); Error = $null
                            Success = $true
                        }
                    }
                    throw 'pool broke'
                }
                $runArgs = @{
                    UserName = 'awhitfield', 'jnino', 'praghunathan'; SkipGroups = $true; PassThru = $true
                    Confirm = $false; ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-AuthentikUser @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 2
                $received[0].CreatedUsers | Should-Be 2
                $received[0].Users | Should-BeCollection -Count 2
                $received[0].Errors | Should-BeCollection -Count 1
                $received[1].FullyQualifiedErrorId | Should-Be 'AuthentikUserWorkersFailed,New-AuthentikUser'
                "$($received[1])" | Should-BeLikeString '*ended early: pool broke. Users may have been created*'
            }
        }

        It 'reports a missing group and still creates the user' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @() }

                $r = New-AuthentikUser -UserName jnino -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedUsers | Should-Be 1
                @($r.Errors).Count | Should-Be 3
                $script:TestCreated[0].groups | Should-BeCollection -Count 0
                @($r.Users[0].Groups) | Should-BeCollection -Count 0
            }
        }

        It 'names in the result the groups that exist and not the one that does not' {
            InModuleScope TestEnvironment {
                $script:SeededGroupKeys = @('All-Staff', 'Team-Platform')

                $r = New-AuthentikUser -UserName jnino -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $script:TestCreated[0].groups | Should-BeCollection @('pk-All-Staff', 'pk-Team-Platform')
                $r.Users[0].Groups | Should-BeCollection @('All-Staff', 'Team-Platform')
                $r.Errors | Should-BeCollection -Count 1
            }
        }

        It 'sends the groups of a user who exists, and none of them under -SkipGroups' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject -ParameterFilter { $Type -eq 'Users' } {
                    [PSCustomObject]@{ pk = 42; username = 'jnino' }
                }
                $script:TestCreated = [System.Collections.Generic.List[object]]::new()
                Mock Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'PATCH' } {
                    $script:TestCreated.Add($Body)
                    [PSCustomObject]@{ pk = 42 }
                }

                $null = New-AuthentikUser -UserName jnino -Confirm:$false
                $null = New-AuthentikUser -UserName jnino -SkipGroups -Confirm:$false

                $script:TestCreated | Should-BeCollection -Count 2
                @($script:TestCreated[0].groups).Count | Should-BeGreaterThan 0
                # An empty list would take the user out of every group.
                $script:TestCreated[1].ContainsKey('groups') | Should-BeFalse
            }
        }

        It 'names no group of a user in the result under -SkipGroups' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikUser -UserName jnino -SkipGroups -PassThru -Confirm:$false

                $r.Users | Should-BeCollection -Count 1
                @($r.Users[0].Groups) | Should-BeCollection -Count 0
            }
        }
    }
}
