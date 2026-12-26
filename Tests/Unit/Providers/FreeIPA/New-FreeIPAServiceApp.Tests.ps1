#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The bootstrap creates the one credential every later session runs on, and what it has to
    get right is FreeIPA's password behaviour: the random password the server hands back is
    expired on arrival, so it is changed as the user before it is stored; the realm's policy
    would expire the new one, so the expiry is pushed out; the record is written only after
    the vault is proven; and the account is proven by logging in with it. Pinned too: an
    existing account is refused without -Force, the tag rides in userclass, the account is
    added to admins, and the password never reaches the output.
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
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Calls', 'ExistingAccount', 'OwnPassword'
        )
    }
}


Describe 'New-FreeIPAServiceApp' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; CaCertificate = '-----BEGIN CERTIFICATE-----'; ApiVersion = '2.257'; Client = 'client' } }
            Mock Write-TestInformation { }
            Mock Get-FreeIPACredentialPath { Join-Path -Path $TestDrive -ChildPath 'record.json' }
            Mock Set-FreeIPAPassword { }
            Mock Export-FreeIPACredential { [PSCustomObject]@{ Path = $Path; Protection = 'DPAPI'; VaultName = $null; SecretName = $null } }
            Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
            Mock New-FreeIPAHttpClient {
                $client = [PSCustomObject]@{ Disposed = $false }
                $client | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed = $true }
                [PSCustomObject]@{ Client = $client; Cookies = $null }
            }
            Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $true; Reason = $null } }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            $script:ExistingAccount = $null
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                switch ($Method) {
                    'user_show' { return $script:ExistingAccount }
                    'user_add' { return [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @('zz-test-automation'); randompassword = 'RANDOM-FROM-SERVER' } } }
                    'group_add_member' { return [PSCustomObject]@{ completed = 1; failed = $null } }
                    'whoami' { return [PSCustomObject]@{ arguments = @('zz-test-automation') } }
                }
                [PSCustomObject]@{ result = [PSCustomObject]@{} }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the account with the tag and no shell, makes its password current, extends the expiry and adds it to admins' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAServiceApp -PassThru -Confirm:$false

                $add = ($script:Calls | Where-Object { $_.Method -eq 'user_add' })
                $add.Arguments | Should-BeCollection @('zz-test-automation')
                $add.Options.userclass | Should-BeCollection @('ZZ-TEST-seed')
                $add.Options.loginshell | Should-Be '/sbin/nologin'
                $add.Options.random | Should-BeTrue
                Should-Invoke Set-FreeIPAPassword -Times 1 -Exactly -ParameterFilter {
                    $Username -eq 'zz-test-automation' -and
                        (ConvertFrom-TestSecureString -SecureString $OldPassword) -eq 'RANDOM-FROM-SERVER' -and
                        (ConvertFrom-TestSecureString -SecureString $NewPassword) -ne 'RANDOM-FROM-SERVER'
                }
                $mod = ($script:Calls | Where-Object { $_.Method -eq 'user_mod' })
                (ConvertFrom-FreeIPADateTime -Value $mod.Options.krbpasswordexpiration) | Should-BeGreaterThan ([DateTimeOffset]::UtcNow.AddYears(9))
                $membership = ($script:Calls | Where-Object { $_.Method -eq 'group_add_member' })
                $membership.Arguments | Should-BeCollection @('admins')
                $membership.Options.user | Should-BeCollection @('zz-test-automation')
                $r.HandoverVerified | Should-BeTrue
                $r.Warnings | Should-BeCollection -Count 0
            }
        }

        It 'writes the record with the rotated password and the pinned CA, and never puts the password in the output' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAServiceApp -PassThru -Confirm:$false
                Should-Invoke Export-FreeIPACredential -Times 1 -Exactly -ParameterFilter { $Username -eq 'zz-test-automation' -and
                        (ConvertFrom-TestSecureString -SecureString $Password) -ne 'RANDOM-FROM-SERVER' -and $CaCertificate -like '-----BEGIN*' -and $Path -like '*record.json' }
                ($r | ConvertTo-Json -Depth 3) | Should-NotMatchString 'RANDOM-FROM-SERVER'
                $r.PSObject.Properties.Name | Should-NotContainCollection @('Password')
            }
        }

        It 'hands the vault and its password to the record writer' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $vaultArgs = @{
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    VaultPassword = $script:OwnPassword
                }

                $null = New-FreeIPAServiceApp @vaultArgs -Confirm:$false

                Should-Invoke Export-FreeIPACredential -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and $VaultName -eq 'LabVault' -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'hands on the vault password without -UseSecretStore, for the password of the previous record' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                $null = New-FreeIPAServiceApp -VaultPassword $script:OwnPassword -Confirm:$false

                Should-Invoke Export-FreeIPACredential -Times 1 -Exactly -ParameterFilter {
                    -not $UseSecretStore -and [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'replaces an existing account with -Force' {
            InModuleScope TestEnvironment {
                $script:ExistingAccount = [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @('zz-test-automation') } }

                $null = New-FreeIPAServiceApp -Force -Confirm:$false
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'user_del' -and $Arguments[0] -eq 'zz-test-automation' }
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'user_add' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAServiceApp -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -ne 'user_show' }
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses an existing account without -Force' {
            InModuleScope TestEnvironment {
                $script:ExistingAccount = [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @('zz-test-automation') } }

                { New-FreeIPAServiceApp -Confirm:$false } | Should-Throw -ExceptionMessage '*already exists*-Force*'
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'user_del' }
            }
        }

        It 'proves the vault before creating anything' {
            InModuleScope TestEnvironment {
                Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }
                { New-FreeIPAServiceApp -UseSecretStore -Confirm:$false } | Should-Throw -ExceptionMessage '*not usable*'
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'user_add' }
            }
        }

        It 'reports a handover that did not authenticate as a warning rather than a success' {
            InModuleScope TestEnvironment {
                Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $false; Reason = 'invalid-password' } }
                $r = New-FreeIPAServiceApp -PassThru -Confirm:$false -WarningAction SilentlyContinue
                $r.HandoverVerified | Should-BeFalse
                @($r.Warnings | Where-Object { $_ -like '*did not authenticate*' }).Count | Should-Be 1
            }
        }
    }
}
