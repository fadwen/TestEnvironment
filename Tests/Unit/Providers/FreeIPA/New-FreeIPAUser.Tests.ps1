#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The users step is where FreeIPA's lifecycle states and password rules meet the seed
    data, and each one is pinned: a staged user goes to the staging container and joins no
    group, a preserved user is created, placed and then preserved so the preservation strips
    something, a disabled user is disabled after creation and keeps its memberships, a
    manager exists before the person who reports to them, the tag and the class ride in
    userclass, a MustChange password is set as an administrator and a Current one is changed
    as the user afterwards, no password is set without -AccountPassword, the user with no
    private group takes the GID of a seeded group, and membership is one call per group.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'A test password typed into a test file.')]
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
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Calls', 'TestPassword'
        )
    }
}


Describe 'New-FreeIPAUser' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            Mock Set-FreeIPAPassword { }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                switch ($Method) {
                    'group_show' { return [PSCustomObject]@{ result = [PSCustomObject]@{ gidnumber = @('737200042') } } }
                    'group_add_member' { return [PSCustomObject]@{ completed = @($Options.user).Count; failed = $null } }
                    'group_add_member_manager' { return [PSCustomObject]@{ completed = @($Options.user).Count; failed = $null } }
                }
                [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @($Arguments[0]) } }
            }
            # The batch carries what were single calls; the shim records each command as one so
            # the assertions below stay about the commands, and answers each with its own entry.
            Mock Invoke-FreeIPABatch {
                foreach ($c in @($Command)) {
                    $script:Calls.Add(@{ Method = $c.Method; Arguments = @($c.Arguments); Options = $c.Options; IgnoreError = @($c.IgnoreError) })
                    [PSCustomObject]@{ Command = $c; Success = $true; Ignored = $false; Result = [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @($c.Arguments[0]) } }; ErrorName = $null; ErrorMessage = $null }
                }
            }
            $script:TestPassword = ConvertTo-SecureString -String 'Lab-Password-2026!xyzQ' -AsPlainText -Force
        }
    }

    Context 'Core Functionality' {

        It 'creates a manager before the person who reports to them, with the tag and class in userclass' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAUser -UserName zmueller, jnino, awhitfield -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAUserResult'

                $r.CreatedUsers | Should-Be 3
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'user_add' })
                $adds.Arguments | Should-BeCollection @('awhitfield', 'jnino', 'zmueller')
                $jose = ($adds | Where-Object { $_.Arguments[0] -eq 'jnino' }).Options
                $jose.userclass | Should-BeCollection @('ZZ-TEST-seed', 'employee')
                $jose.manager | Should-Be 'awhitfield'
                $jose.givenname | Should-Be 'José'
                $jose.ipauserauthtype | Should-BeCollection @('otp')
                $jose.ipasshpubkey.Count | Should-Be 1
                ($adds | Where-Object { $_.Arguments[0] -eq 'zmueller' }).Options.ipasshpubkey.Count | Should-Be 2
                ($adds | Where-Object { $_.Arguments[0] -eq 'zmueller' }).Options.homedirectory | Should-Be '/home/zurich/zmueller'
            }
        }

        It 'stages the hire, preserves the leaver after placing her, and disables the disabled account after creating it' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAUser -UserName lchen, rokafor, talvarez -PassThru -Confirm:$false

                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                @($script:Calls | Where-Object { $_.Method -eq 'stageuser_add' -and $_.Arguments[0] -eq 'lchen' }).Count | Should-Be 1
                @($script:Calls | Where-Object { $_.Method -eq 'user_disable' -and $_.Arguments[0] -eq 'talvarez' -and $_.IgnoreError -contains 'AlreadyInactive' }).Count | Should-Be 1
                @($script:Calls | Where-Object { $_.Method -eq 'user_del' -and $_.Arguments[0] -eq 'rokafor' -and $_.Options.preserve -eq $true }).Count | Should-Be 1

                # The staged user joins nothing; the preserved and disabled ones are placed, and the
                # preserving delete comes after the placement it strips.
                $memberships = @($script:Calls | Where-Object { $_.Method -eq 'group_add_member' })
                @($memberships | ForEach-Object { $_.Options.user } | Where-Object { $_ -eq 'lchen' }).Count | Should-Be 0
                @($memberships | ForEach-Object { $_.Options.user } | Where-Object { $_ -eq 'rokafor' }).Count | Should-BeGreaterThan 0
                @($memberships | ForEach-Object { $_.Options.user } | Where-Object { $_ -eq 'talvarez' }).Count | Should-BeGreaterThan 0
                [array]::LastIndexOf($methods, 'group_add_member') | Should-BeLessThan ([array]::IndexOf($methods, 'user_del'))
                $r.StagedUsers | Should-Be 1
                $r.PreservedUsers | Should-Be 1
                $r.DisabledUsers | Should-Be 1
            }
        }

        It 'sets no password without -AccountPassword, and with one sets MustChange as an admin and Current as the user' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAUser -UserName awhitfield, jnino -PassThru -Confirm:$false
                $r.PasswordsSet | Should-Be 0
                @($script:Calls | Where-Object { $_.Method -eq 'user_add' -and $_.Options.ContainsKey('userpassword') }).Count | Should-Be 0
                Should-NotInvoke Set-FreeIPAPassword

                $script:Calls.Clear()
                $r = New-FreeIPAUser -UserName awhitfield, jnino, nsorensen -AccountPassword $script:TestPassword -PassThru -Confirm:$false
                $r.PasswordsSet | Should-Be 2
                # MustChange: the password itself, set by the administrator and therefore expired.
                ($script:Calls | Where-Object { $_.Method -eq 'user_add' -and $_.Arguments[0] -eq 'jnino' }).Options.userpassword | Should-Be 'Lab-Password-2026!xyzQ'
                # Current: a temporary one, then changed as the user to the real one.
                $ada = ($script:Calls | Where-Object { $_.Method -eq 'user_add' -and $_.Arguments[0] -eq 'awhitfield' }).Options
                $ada.userpassword | Should-NotBe 'Lab-Password-2026!xyzQ'
                Should-Invoke Set-FreeIPAPassword -Times 1 -Exactly -ParameterFilter {
                    $Username -eq 'awhitfield' -and
                        (ConvertFrom-TestSecureString -SecureString $OldPassword) -eq $ada.userpassword -and
                        (ConvertFrom-TestSecureString -SecureString $NewPassword) -eq 'Lab-Password-2026!xyzQ'
                }
                # None: nothing.
                ($script:Calls | Where-Object { $_.Method -eq 'user_add' -and $_.Arguments[0] -eq 'nsorensen' }).Options.ContainsKey('userpassword') | Should-BeFalse
            }
        }

        It 'gives the user with no private group the GID of her seeded primary group, and an expired principal a past date' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAUser -UserName ofitzgerald -Confirm:$false

                $add = ($script:Calls | Where-Object { $_.Method -eq 'user_add' }).Options
                $add.noprivate | Should-BeTrue
                $add.gidnumber | Should-Be 737200042
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'group_show' -and $Arguments[0] -eq 'zz-test-contractors' }
                $expiry = ConvertFrom-FreeIPADateTime -Value $add.krbprincipalexpiration
                $expiry | Should-BeLessThan ([DateTimeOffset]::UtcNow)
            }
        }

        It 'links a radius user to the seeded proxy and an idp user to the seeded provider, by realm name, with their login there' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAUser -Username praghunathan, ofitzgerald -SkipGroups -Confirm:$false
                $priya = ($script:Calls | Where-Object { $_.Method -eq 'user_add' -and $_.Arguments[0] -eq 'praghunathan' }).Options
                $priya.ipauserauthtype | Should-BeCollection @('radius')
                $priya.ipatokenradiusconfiglink | Should-Be 'zz-test-legacy-radius'
                $priya.ipatokenradiususername | Should-Be 'praghu'
                $priya.ContainsKey('ipaidpconfiglink') | Should-BeFalse
                $orla = ($script:Calls | Where-Object { $_.Method -eq 'user_add' -and $_.Arguments[0] -eq 'ofitzgerald' }).Options
                $orla.ipauserauthtype | Should-BeCollection @('idp')
                $orla.ipaidpconfiglink | Should-Be 'zz-test-github'
                $orla.ipaidpsub | Should-Be 'ofitzgerald-gh'
                $orla.ContainsKey('ipatokenradiusconfiglink') | Should-BeFalse
            }
        }

        It 'adds the users the groups file names as member managers, once they exist, and only those in the run' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAUser -Username awhitfield, jnino, hkobayashi -PassThru -Confirm:$false
                $r.ManagersApplied | Should-Be 2
                $managers = @($script:Calls | Where-Object { $_.Method -eq 'group_add_member_manager' })
                @($managers | ForEach-Object { $_.Arguments[0] }) | Should-BeCollection @('zz-test-dept-engineering', 'zz-test-team-platform')
                ($managers | Where-Object { $_.Arguments[0] -eq 'zz-test-dept-engineering' }).Options.user | Should-BeCollection @('awhitfield')
                ($managers | Where-Object { $_.Arguments[0] -eq 'zz-test-team-platform' }).Options.user | Should-BeCollection @('jnino')
                # After the last user_add, never before.
                $methods = [string[]]@($script:Calls | ForEach-Object { $_.Method })
                [array]::LastIndexOf($methods, 'user_add') | Should-BeLessThan ([array]::IndexOf($methods, 'group_add_member_manager'))
            }
        }

        It 'names no member manager when none of the users in the run is one' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAUser -Username hkobayashi -Confirm:$false
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'group_add_member_manager' }
            }
        }

        It 'adds certificate mapping data to the one user who carries it' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAUser -UserName awhitfield -Confirm:$false
                @($script:Calls | Where-Object { $_.Method -eq 'user_add_certmapdata' -and $_.Arguments[0] -eq 'awhitfield' -and $_.Options.issuer -like 'CN=Lab Issuing CA*' -and $_.Options.subject -like 'CN=Ada Whitfield*' }).Count | Should-Be 1
            }
        }

        It 'applies membership one call per group, naming the prefixed group' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAUser -UserName jnino, zmueller -Confirm:$false
                $memberships = @($script:Calls | Where-Object { $_.Method -eq 'group_add_member' })
                @($memberships.Arguments | Sort-Object) | Should-BeCollection @('zz-test-all-staff', 'zz-test-dept-engineering', 'zz-test-site-zurich', 'zz-test-team-platform')
                ($memberships | Where-Object { $_.Arguments[0] -eq 'zz-test-team-platform' }).Options.user | Should-BeCollection @('jnino', 'zmueller')
            }
        }

        It 'names in the result the groups a user was put in, and none under -SkipGroups' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAUser -UserName jnino, lchen, rokafor -PassThru -Confirm:$false
                $groupsOf = @{}
                foreach ($user in $r.Users) { $groupsOf[$user.Username] = @($user.Groups) }
                $groupsOf['jnino'] |
                    Should-BeCollection @('all-staff', 'dept-engineering', 'team-platform') -IgnoreOrder
                # The staged user joins none, and preserving strips every one.
                $groupsOf['lchen'] | Should-BeCollection -Count 0
                $groupsOf['rokafor'] | Should-BeCollection -Count 0

                $r = New-FreeIPAUser -UserName jnino -SkipGroups -PassThru -Confirm:$false
                $r.Users | Should-BeCollection -Count 1
                @($r.Users[0].Groups) | Should-BeCollection -Count 0
            }
        }

        It 'names no group in the result that refused the user, or whose request failed' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    switch ($Arguments[0]) {
                        'zz-test-all-staff' {
                            $pairs = @(, @('jnino', 'no such entry'))
                            return [PSCustomObject]@{
                                completed = 1
                                failed = [PSCustomObject]@{ member = [PSCustomObject]@{ user = $pairs } }
                            }
                        }
                        'zz-test-team-platform' { throw 'HTTP 503' }
                    }
                    [PSCustomObject]@{ completed = 1; failed = $null }
                }

                $runArgs = @{ UserName = 'jnino', 'zmueller'; PassThru = $true; Confirm = $false }
                $output = @(New-FreeIPAUser @runArgs -ErrorAction Continue 2>&1)
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                # The third is the member manager of the group whose requests fail.
                $r.Errors | Should-BeCollection -Count 3
                $jose = @($r.Users | Where-Object { $_.Username -eq 'jnino' })
                $jose.Groups | Should-BeCollection @('dept-engineering')
                $zoe = @($r.Users | Where-Object { $_.Username -eq 'zmueller' })
                $zoe.Groups | Should-BeCollection @('all-staff', 'dept-engineering', 'site-zurich') -IgnoreOrder
            }
        }

        It 'modifies a user who exists and leaves a preserved one preserved' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject {
                    switch ($Type) {
                        'Users' { @([PSCustomObject]@{ uid = @('jnino') }) }
                        'PreservedUsers' { @([PSCustomObject]@{ uid = @('rokafor') }) }
                        default { @() }
                    }
                }
                $r = New-FreeIPAUser -UserName jnino, rokafor -PassThru -Confirm:$false
                $r.CreatedUsers | Should-Be 0
                $r.UpdatedUsers | Should-Be 2
                @($script:Calls | Where-Object { $_.Method -eq 'user_mod' -and $_.Arguments[0] -eq 'jnino' -and $_.IgnoreError -contains 'EmptyModlist' }).Count | Should-Be 1
                @($script:Calls | Where-Object { $_.Method -in 'user_del', 'user_add' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAUser -Tier Core -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
                Should-NotInvoke Invoke-FreeIPABatch
            }
        }
    }

    Context 'Error Handling' {

        It 'records a failed row as an error and carries on with the rest' {
            InModuleScope TestEnvironment {
                # The realm refuses one command of the batch; the other stands, as the batch answers them apart.
                Mock Invoke-FreeIPABatch {
                    foreach ($c in @($Command)) {
                        if ($c.Method -eq 'user_add' -and $c.Arguments[0] -eq 'jnino') {
                            [PSCustomObject]@{ Command = $c; Success = $false; Ignored = $false; Result = $null; ErrorName = 'ValidationError'; ErrorMessage = 'FreeIPA user_add failed (ValidationError 3009): invalid something' }
                        } else { [PSCustomObject]@{ Command = $c; Success = $true; Ignored = $false; Result = $null; ErrorName = $null; ErrorMessage = $null } }
                    }
                }
                Mock Invoke-FreeIPARequest {
                    if ($Method -eq 'group_add_member') { return [PSCustomObject]@{ completed = 1; failed = $null } }
                    [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @($Arguments[0]) } }
                }
                $r = New-FreeIPAUser -UserName awhitfield, jnino -PassThru -Confirm:$false -ErrorAction SilentlyContinue
                $r.CreatedUsers | Should-Be 1
                @($r.Errors).Count | Should-Be 1
                $r.Errors[0] | Should-MatchString "user 'jnino'"
            }
        }
    }
}
