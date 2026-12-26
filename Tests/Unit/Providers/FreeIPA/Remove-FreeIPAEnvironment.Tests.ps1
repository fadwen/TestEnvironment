#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Teardown is the destructive half of the module, and the property that matters most is
    that -WhatIf wins over -Force: -Force defeating -WhatIf was the worst defect an earlier
    module shipped, and it is pinned here first. After that, the order - hosts before host
    groups, users in every state before the groups that held them, leaf groups before their
    parents - the batching that keeps a run of four hundred hosts from being four hundred
    round trips while every object is still confirmed by name, that DNS is never updated by
    a host delete, that a failure the server reports inside a batch is recorded against its
    name, and the promise that the service account is left alone unless asked for, and
    removed last when it is.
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
            'Asked', 'ConfirmSeen', 'CredentialFile', 'Deleted', 'OwnPassword', 'RecordFile', 'Reply'
        )
    }
}


Describe 'Remove-FreeIPAEnvironment' -Tag 'Unit', 'Public', 'Destructive', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; AuthType = 'Credential'; CredentialPath = $null } }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }

            Mock Get-FreeIPASeededObject {
                # Nothing to delete until the reset has run, so a missing reset fails a count
                # instead of stopping at a per-object prompt in an attached terminal.
                if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                switch ($Type) {
                    'Users' {
                        $list = @([PSCustomObject]@{ uid = @('awhitfield') }, [PSCustomObject]@{ uid = @('talvarez') })
                        if ($IncludeServiceAccount) { $list += [PSCustomObject]@{ uid = @('zz-test-automation') } }
                        return $list
                    }
                    'PreservedUsers' { @([PSCustomObject]@{ uid = @('rokafor') }) }
                    'StagedUsers' { @([PSCustomObject]@{ uid = @('lchen') }) }
                    'Groups' {
                        @(
                            [PSCustomObject]@{ cn = @('zz-test-all-staff'); memberof_group = @() }
                            [PSCustomObject]@{ cn = @('zz-test-team-platform'); memberof_group = @('zz-test-dept-engineering') }
                            [PSCustomObject]@{ cn = @('zz-test-dept-engineering'); memberof_group = @('zz-test-all-staff') }
                        )
                    }
                    'Hostgroups' { @([PSCustomObject]@{ cn = @('zz-test-web-servers') }, [PSCustomObject]@{ cn = @('zz-test-all-servers') }) }
                    'Hosts' { @([PSCustomObject]@{ fqdn = @('zz-test-web01.zz-test-lab.ipa.example.com') }, [PSCustomObject]@{ fqdn = @('zz-test-db01.zz-test-lab.ipa.example.com') }) }
                }
            }

            $script:Deleted = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Deleted.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -eq 'idview_show') { return [PSCustomObject]@{ result = [PSCustomObject]@{ appliedtohosts = @('zz-test-legacy01.zz-test-lab.ipa.example.com') } } }
                [PSCustomObject]@{ result = [PSCustomObject]@{ failed = @() }; value = @($Arguments) }
            }
        }
    }

    Context 'Core Functionality' {

        It 'deletes nothing under -WhatIf, even with -Force' {
            InModuleScope TestEnvironment {
                $r = Remove-FreeIPAEnvironment -WhatIf -Force -PassThru
                $r | Should-HaveType 'FreeIPATeardownResult'
                Should-NotInvoke Invoke-FreeIPARequest
                (@('Hosts', 'Hostgroups', 'Users', 'Groups') | ForEach-Object { @($r.$_.Removed).Count } | Measure-Object -Sum).Sum | Should-Be 0
            }
        }

        It 'removes hosts, then host groups, then users in every state, then groups deepest first, in batches' {
            InModuleScope TestEnvironment {
                $r = Remove-FreeIPAEnvironment -Force -PassThru

                $methods = @($script:Deleted | ForEach-Object { $_.Method })
                $methods | Should-BeCollection @('host_del', 'hostgroup_del', 'user_del', 'user_del', 'stageuser_del', 'group_del')
                $script:Deleted[0].Arguments | Should-BeCollection @('zz-test-web01.zz-test-lab.ipa.example.com', 'zz-test-db01.zz-test-lab.ipa.example.com')
                $script:Deleted[0].Options.updatedns | Should-BeFalse
                $script:Deleted[0].Options.continue | Should-BeTrue
                $script:Deleted[2].Arguments | Should-BeCollection @('awhitfield', 'talvarez')
                $script:Deleted[3].Arguments | Should-BeCollection @('rokafor')
                $script:Deleted[4].Arguments | Should-BeCollection @('lchen')
                $script:Deleted[5].Arguments | Should-BeCollection @('zz-test-team-platform', 'zz-test-dept-engineering', 'zz-test-all-staff')
                @($r.Users.Removed).Count | Should-Be 4
                @($r.Groups.Removed).Count | Should-Be 3
            }
        }

        It 'removes the access layers before the directory, each in the reverse of the order it was built' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject {
                    # Nothing to delete until the reset has run, so a missing reset fails a count
                    # instead of stopping at a per-object prompt in an attached terminal.
                    if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                    switch ($Type) {
                        'ServiceDelegationRules' { @([PSCustomObject]@{ cn = @('zz-test-web-to-ldap') }) }
                        'Certificates' {
                            @(
                                [PSCustomObject]@{ serial_number = '253972597985551056350857119431271222294'; serial_number_hex = '0xBF1157D8C57BF71D8B261459DBB98C16'; status = 'VALID'; subject = 'CN=awhitfield,O=IPA.EXAMPLE.COM' }
                                [PSCustomObject]@{ serial_number = '8'; serial_number_hex = '0x8'; status = 'REVOKED'; subject = 'CN=zmueller,O=IPA.EXAMPLE.COM' }
                            )
                        }
                        'CaAcls' { @([PSCustomObject]@{ cn = @('zz-test-user-certs') }) }
                        'CertMapRules' { @([PSCustomObject]@{ cn = @('zz-test-lab-smartcard') }) }
                        'SelinuxUserMaps' { @([PSCustomObject]@{ cn = @('zz-test-contractors-guest') }) }
                        'AutomountLocations' { @([PSCustomObject]@{ cn = @('zz-test-lab') }) }
                        'AutomemberRules' { @(([PSCustomObject]@{ cn = @('zz-test-contractors') } | Add-Member -NotePropertyName automembertype -NotePropertyValue 'group' -PassThru), ([PSCustomObject]@{ cn = @('zz-test-workstations') } | Add-Member -NotePropertyName automembertype -NotePropertyValue 'hostgroup' -PassThru)) }
                        'OtpTokens' { @([PSCustomObject]@{ ipatokenuniqueid = @('zz-test-jnino-phone') }) }
                        'IdViews' { @([PSCustomObject]@{ cn = @('zz-test-legacy-view') }) }
                        'ServiceDelegationTargets' { @([PSCustomObject]@{ cn = @('zz-test-ldap-targets') }) }
                        'Services' { @([PSCustomObject]@{ krbcanonicalname = @('HTTP/zz-test-web01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM') }) }
                        'PasswordPolicies' { @([PSCustomObject]@{ cn = @('zz-test-dept-sales') }) }
                        'Roles' { @([PSCustomObject]@{ cn = @('zz-test-lab-helpdesk') }) }
                        'Privileges' { @([PSCustomObject]@{ cn = @('zz-test-lab-password-reset') }) }
                        'Permissions' { @([PSCustomObject]@{ cn = @('zz-test-reset-lab-passwords') }) }
                        'SudoRules' { @([PSCustomObject]@{ cn = @('zz-test-dba-postgres') }) }
                        'SudoCommandGroups' { @([PSCustomObject]@{ cn = @('zz-test-editors') }) }
                        'SudoCommands' { @([PSCustomObject]@{ sudocmd = @('/usr/bin/vim') }) }
                        'HbacRules' { @([PSCustomObject]@{ cn = @('zz-test-staff-bastion') }) }
                        'HbacServiceGroups' { @([PSCustomObject]@{ cn = @('zz-test-remote-access') }) }
                        'HbacServices' { @([PSCustomObject]@{ cn = @('zz-test-payroll') }) }
                        'Netgroups' { @([PSCustomObject]@{ cn = @('zz-test-eng-nfs') }) }
                        'Hosts' { @([PSCustomObject]@{ fqdn = @('zz-test-web01.zz-test-lab.ipa.example.com') }) }
                        'DnsZones' { @([PSCustomObject]@{ idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-lab.ipa.example.com.' }) }, [PSCustomObject]@{ idnsname = @([PSCustomObject]@{ __dns_name__ = '213.10.in-addr.arpa.' }) }) }
                        'RadiusProxies' { @([PSCustomObject]@{ cn = @('zz-test-legacy-radius') }) }
                        'IdentityProviders' { @([PSCustomObject]@{ cn = @('zz-test-github') }) }
                        default { @() }
                    }
                }

                $r = Remove-FreeIPAEnvironment -Force -PassThru

                $methods = @($script:Deleted | ForEach-Object { $_.Method })
                $methods | Should-BeCollection @('cert_revoke', 'caacl_del', 'certmaprule_del', 'selinuxusermap_del', 'automountlocation_del', 'automember_del', 'automember_del', 'otptoken_del', 'idview_show', 'idview_unapply', 'idview_del', 'servicedelegationrule_del', 'servicedelegationtarget_del', 'service_del', 'pwpolicy_del', 'role_del', 'privilege_del', 'permission_del', 'sudorule_del', 'sudocmdgroup_del', 'sudocmd_del', 'hbacrule_del', 'hbacsvcgroup_del', 'hbacsvc_del', 'netgroup_del', 'host_del', 'dnszone_del', 'radiusproxy_del', 'idp_del')
                @($r.IdentityProviders.Removed) | Should-BeCollection @('zz-test-legacy-radius', 'zz-test-github')
                # The two zones go after the hosts, whole, by their names as the server writes them.
                $zonesDeleted = $script:Deleted | Where-Object { $_.Method -eq 'dnszone_del' }
                $zonesDeleted.Arguments | Should-BeCollection @('zz-test-lab.ipa.example.com.', '213.10.in-addr.arpa.')
                @($r.Dns.Removed).Count | Should-Be 2
                # Only the valid certificate is revoked, by its hex serial, as ceased; the revoked
                # one is left as it is. The decimal serial is never sent: Windows PowerShell
                # cannot hold it exactly.
                $revoke = @($script:Deleted | Where-Object { $_.Method -eq 'cert_revoke' })
                $revoke.Count | Should-Be 1
                $revoke[0].Arguments | Should-BeCollection @('0xBF1157D8C57BF71D8B261459DBB98C16')
                $revoke[0].Options.revocation_reason | Should-Be 5
                $r.Certificates.Removed | Should-BeCollection @('0xBF1157D8C57BF71D8B261459DBB98C16')
                @($r.CaAcls.Removed).Count | Should-Be 1
                @($script:Deleted | Where-Object { $_.Method -eq 'automember_del' } | ForEach-Object { $_.Options.type }) | Should-BeCollection @('group', 'hostgroup')
                # automember_del refuses 'continue'; the null it is given is dropped before sending.
                @($script:Deleted | Where-Object { $_.Method -eq 'automember_del' } | ForEach-Object { $null -eq $_.Options.continue }) | Should-BeCollection @($true, $true)
                ($script:Deleted | Where-Object { $_.Method -eq 'idview_unapply' }).Options.host | Should-BeCollection @('zz-test-legacy01.zz-test-lab.ipa.example.com')
                @($r.IdViews.Removed).Count | Should-Be 1
                @($r.AutomemberRules.Removed).Count | Should-Be 2
                ($script:Deleted | Where-Object { $_.Method -eq 'service_del' }).Arguments | Should-BeCollection @('HTTP/zz-test-web01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM')
                ($script:Deleted | Where-Object { $_.Method -eq 'sudocmd_del' }).Arguments | Should-BeCollection @('/usr/bin/vim')
                @($r.Services.Removed).Count | Should-Be 3
                @($r.Roles.Removed).Count | Should-Be 3
                @($r.SudoRules.Removed).Count | Should-Be 3
                @($r.HbacRules.Removed).Count | Should-Be 3
            }
        }

        It 'never names the service account unless asked, and removes it last when asked' {
            InModuleScope TestEnvironment {
                $null = Remove-FreeIPAEnvironment -Force
                @($script:Deleted | ForEach-Object { $_.Arguments } | Where-Object { $_ -eq 'zz-test-automation' }).Count | Should-Be 0

                $script:Deleted.Clear()
                $r = Remove-FreeIPAEnvironment -Force -RemoveServiceAccount -PassThru
                $script:Deleted[-1].Method | Should-Be 'user_del'
                $script:Deleted[-1].Arguments | Should-BeCollection @('zz-test-automation')
                $r.ServiceAccount.Removed | Should-BeCollection @('zz-test-automation')
            }
        }

        It 'keeps what it is told to keep' {
            InModuleScope TestEnvironment {
                $null = Remove-FreeIPAEnvironment -Force -Keep Users, Groups
                $methods = @($script:Deleted | ForEach-Object { $_.Method })
                $methods | Should-BeCollection @('host_del', 'hostgroup_del')
            }
        }

        It 'confirms every object by name and sends the confirmed ones in batches of fifty' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject {
                    # Nothing to delete until the reset has run, so a missing reset fails a count
                    # instead of stopping at a per-object prompt in an attached terminal.
                    if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) { return @() }
                    if ($Type -eq 'Hosts') { return @(1..120 | ForEach-Object { [PSCustomObject]@{ fqdn = @("zz-test-h$_.ipa.example.com") } }) }
                    @()
                }
                $r = Remove-FreeIPAEnvironment -Force -Keep Users, Groups, Hostgroups -PassThru
                $batches = @($script:Deleted | Where-Object { $_.Method -eq 'host_del' })
                $batches.Count | Should-Be 3
                @($batches | ForEach-Object { $_.Arguments.Count }) | Should-BeCollection @(50, 50, 20)
                @($r.Hosts.Removed).Count | Should-Be 120
            }
        }

        It 'removes the credential record and its vault secret only under both switches, reading the pointer first' {
            InModuleScope TestEnvironment {
                $record = Join-Path -Path $TestDrive -ChildPath 'ipa.example.com.freeipa.json'
                [System.IO.File]::WriteAllText($record, '{"baseUrl":"https://ipa.example.com","username":"zz-test-automation","protection":"SecretStore","vaultName":"FreeIPAEnvironment","secretName":"FreeIPAEnvironment-ipa.example.com-zz-test-automation"}')
                Mock Get-FreeIPACredentialPath {
                    # No credential record until the reset has run, so a missing reset fails a check
                    # instead of stopping at a per-object prompt in an attached terminal.
                    if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                        return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                    }
                    $record
                }
                Mock Remove-TestVaultSecret { }

                $null = Remove-FreeIPAEnvironment -Force -RemoveServiceAccount
                Test-Path $record | Should-BeTrue
                Should-NotInvoke Remove-TestVaultSecret

                $r = Remove-FreeIPAEnvironment -Force -RemoveServiceAccount -RemoveCredentialFile -PassThru
                Test-Path $record | Should-BeFalse
                Should-Invoke Remove-TestVaultSecret -Times 1 -Exactly -ParameterFilter { $SecretName -eq 'FreeIPAEnvironment-ipa.example.com-zz-test-automation' }
                $r.ServiceAccount.Removed | Should-ContainCollection $record
            }
        }

        It 'keeps the record and the secret of an account that could not be deleted, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                # The record is the only copy of a credential that still works.
                $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath "account-left-$Preference.json"
                $pointer = '{"username":"zz-test-automation",' +
                '"protection":"SecretStore","vaultName":"Lab","secretName":"key"}'
                [System.IO.File]::WriteAllText($script:CredentialFile, $pointer)
                Mock Get-FreeIPACredentialPath {
                    if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                        return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                    }
                    $script:CredentialFile
                }
                Mock Remove-TestVaultSecret { $true }
                Mock Invoke-FreeIPARequest { throw 'user_del failed: Insufficient access' } -ParameterFilter {
                    $Method -eq 'user_del' -and $Arguments -contains 'zz-test-automation'
                }

                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                $teardownArgs = @{
                    Force = $true
                    RemoveServiceAccount = $true
                    RemoveCredentialFile = $true
                    PassThru = $true
                    ErrorAction = $Preference
                    WarningAction = 'SilentlyContinue'
                }
                try {
                    Remove-FreeIPAEnvironment @teardownArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                [System.IO.File]::Exists($script:CredentialFile) | Should-BeTrue
                Should-NotInvoke Remove-TestVaultSecret
                if ($Preference -eq 'Stop') {
                    $caught | Should-NotBeNull
                } else {
                    $caught | Should-BeNull
                    $errorType = [System.Management.Automation.ErrorRecord]
                    $result = @($received | Where-Object { $_ -isnot $errorType })
                    $result | Should-BeCollection -Count 1
                    @($result[0].ServiceAccount.Removed) | Should-NotContainCollection @($script:CredentialFile)
                    $result[0].ServiceAccount.Errors[-1] | Should-BeLikeString "*was kept*'zz-test-automation', which still exists*"
                    $accountErrors = @($received | Where-Object {
                            $_ -is $errorType -and
                            $_.FullyQualifiedErrorId -like 'TestCredentialAccountNotDeleted*'
                        })
                    $accountErrors | Should-BeCollection -Count 1
                }
            }
        }

        It 'removes the record of an account that is already gone' {
            InModuleScope TestEnvironment {
                $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath 'account-gone.json'
                [System.IO.File]::WriteAllText($script:CredentialFile, '{"username":"zz-test-automation"}')
                Mock Invoke-FreeIPARequest { } -ParameterFilter { $Method -eq 'user_show' }
                Mock Get-FreeIPACredentialPath { $script:CredentialFile }
                Mock Get-FreeIPASeededObject { @() }

                $teardownArgs = @{
                    Force = $true
                    RemoveServiceAccount = $true
                    RemoveCredentialFile = $true
                    PassThru = $true
                }
                $result = Remove-FreeIPAEnvironment @teardownArgs

                [System.IO.File]::Exists($script:CredentialFile) | Should-BeFalse
                @($result.ServiceAccount.Errors) | Should-BeCollection -Count 0
                @($result.ServiceAccount.Removed) | Should-BeCollection -Count 1
                $result.ServiceAccount.Removed[0] | Should-Be $script:CredentialFile
            }
        }

        It 'judges the record by the account in it: <Case>' -ForEach @(
            @{
                Case = 'another account that exists'
                Record = '{"username":"lab-automation"}'
                Reply = 'found'
                Expected = "*was kept*'lab-automation', which still exists*"
            }
            @{
                Case = 'another account that is gone'
                Record = '{"username":"lab-automation"}'
                Reply = 'gone'
                Expected = ''
            }
            @{
                Case = 'an account that cannot be looked up'
                Record = '{"username":"lab-automation"}'
                Reply = 'refused'
                Expected = '*was kept*not known*HTTP 502*'
            }
            @{
                Case = 'no account'
                Record = '{"protection":"DPAPI"}'
                Reply = 'gone'
                Expected = '*was kept*does not name its account*'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Record = $Record; Reply = $Reply; Expected = $Expected } {
                param($Record, $Reply, $Expected)
                $script:CredentialFile = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
                [System.IO.File]::WriteAllText($script:CredentialFile, $Record)
                $script:Reply = $Reply
                Mock Get-FreeIPACredentialPath { $script:CredentialFile }
                Mock Invoke-FreeIPARequest {
                    if ($script:Reply -eq 'refused') { throw 'HTTP 502' }
                    if ($script:Reply -eq 'found') { [PSCustomObject]@{ result = 'lab-automation' } }
                } -ParameterFilter {
                    $Method -eq 'user_show' -and $Arguments -contains 'lab-automation' -and $IgnoreError -eq 'NotFound'
                }

                $teardownArgs = @{
                    Force = $true
                    RemoveServiceAccount = $true
                    RemoveCredentialFile = $true
                    PassThru = $true
                    ErrorAction = 'SilentlyContinue'
                    WarningAction = 'SilentlyContinue'
                }
                $result = Remove-FreeIPAEnvironment @teardownArgs

                [System.IO.File]::Exists($script:CredentialFile) | Should-Be ([bool]$Expected)
                if ($Expected) {
                    $result.ServiceAccount.Errors[-1] | Should-BeLikeString $Expected
                } else {
                    @($result.ServiceAccount.Errors) | Should-BeCollection -Count 0
                }
            }
        }

        It 'hands -VaultPassword to the removal of the record' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $script:RecordFile = Join-Path -Path $TestDrive -ChildPath 'own-password.json'
                [System.IO.File]::WriteAllText($script:RecordFile, '{}')
                Mock Get-FreeIPACredentialPath { $script:RecordFile }
                Mock Remove-TestCredentialRecord { [PSCustomObject]@{ Removed = @($Path) } }

                $removeArgs = @{
                    Force = $true
                    RemoveServiceAccount = $true
                    RemoveCredentialFile = $true
                    VaultPassword = $script:OwnPassword
                }
                $null = Remove-FreeIPAEnvironment @removeArgs

                Should-Invoke Remove-TestCredentialRecord -Times 1 -Exactly -ParameterFilter {
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'keeps the credential record, and reports the error once, when its vault secret could not be removed' {
            InModuleScope TestEnvironment {
                # The record is the only pointer to the secret: deleted, it would leave the secret
                # in the shared store with nothing to find it by.
                $record = Join-Path -Path $TestDrive -ChildPath 'kept.freeipa.json'
                $pointer = '{"baseUrl":"https://ipa.example.com","username":"zz-test-automation",' +
                    '"protection":"SecretStore","vaultName":"FreeIPAEnvironment",' +
                    '"secretName":"FreeIPAEnvironment-ipa.example.com-zz-test-automation"}'
                [System.IO.File]::WriteAllText($record, $pointer)
                Mock Get-FreeIPACredentialPath {
                    if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                        return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                    }
                    $record
                }
                Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                $teardownArgs = @{
                    Force = $true
                    RemoveServiceAccount = $true
                    RemoveCredentialFile = $true
                    PassThru = $true
                    ErrorAction = 'Continue'
                    WarningAction = 'SilentlyContinue'
                }
                $output = @(Remove-FreeIPAEnvironment @teardownArgs 2>&1)
                $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

                Test-Path -LiteralPath $record | Should-BeTrue
                $result | Should-BeCollection -Count 1
                @($result[0].ServiceAccount.Errors) | Should-BeCollection -Count 1
                $result[0].ServiceAccount.Errors[0] | Should-BeLikeString '*was kept*could not be read*'
                @($result[0].ServiceAccount.Removed) | Should-NotContainCollection @($record)
                @($errors | Where-Object { $_.FullyQualifiedErrorId -like 'TestCredentialSecretNotRemoved*' }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'returns its result before the error when the vault secret could not be removed, under Stop' {
            InModuleScope TestEnvironment {
                # The record is the only pointer to the secret: deleted, it would leave the secret
                # in the shared store with nothing to find it by.
                $record = Join-Path -Path $TestDrive -ChildPath 'kept-stop.freeipa.json'
                $pointer = '{"baseUrl":"https://ipa.example.com","username":"zz-test-automation",' +
                    '"protection":"SecretStore","vaultName":"FreeIPAEnvironment",' +
                    '"secretName":"FreeIPAEnvironment-ipa.example.com-zz-test-automation"}'
                [System.IO.File]::WriteAllText($record, $pointer)
                Mock Get-FreeIPACredentialPath {
                    if ($ConfirmPreference -ne 'None' -and -not $WhatIfPreference) {
                        return (Join-Path -Path $TestDrive -ChildPath 'unconfirmed.json')
                    }
                    $record
                }
                Mock Remove-TestVaultSecret { throw 'The SecretStore vault could not be read.' }

                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    $teardownArgs = @{
                        Force = $true
                        RemoveServiceAccount = $true
                        RemoveCredentialFile = $true
                        PassThru = $true
                        ErrorAction = 'Stop'
                        WarningAction = 'SilentlyContinue'
                    }
                    Remove-FreeIPAEnvironment @teardownArgs | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.FullyQualifiedErrorId | Should-BeLikeString 'TestCredentialSecretNotRemoved*'
                Test-Path -LiteralPath $record | Should-BeTrue
                $received | Should-BeCollection -Count 1
                @($received[0].ServiceAccount.Errors) | Should-BeCollection -Count 1
                $received[0].ServiceAccount.Errors[0] | Should-BeLikeString '*was kept*could not be read*'
            }
        }

        Context 'One question' {

            BeforeEach {
                InModuleScope TestEnvironment {
                    # Only the users are found, and only once the preference has been reset. Without
                    # the reset there is nothing to delete, so the test fails on the missing delete
                    # rather than stopping at a ShouldProcess prompt that an attached console would
                    # wait on.
                    Mock Get-FreeIPASeededObject {
                        if ($Type -ne 'Users' -or $ConfirmPreference -ne 'None') { return @() }
                        @([PSCustomObject]@{ uid = @('awhitfield') }, [PSCustomObject]@{ uid = @('talvarez') })
                    }
                    $script:ConfirmSeen = [System.Collections.Generic.List[string]]::new()
                    Mock Invoke-FreeIPARequest {
                        $script:Deleted.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                        $script:ConfirmSeen.Add([string]$ConfirmPreference)
                        [PSCustomObject]@{ result = [PSCustomObject]@{ failed = @() }; value = @($Arguments) }
                    }
                }
            }

            It 'deletes without asking again about each object once the question is answered yes' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $true }

                    $r = Remove-FreeIPAEnvironment -PassThru

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'user_del' }
                    @($r.Users.Removed) | Should-BeCollection -Count 2
                    $script:ConfirmSeen | Should-All { $_ -eq 'None' }
                }
            }

            It 'deletes nothing when the question is answered no' {
                InModuleScope TestEnvironment {
                    Mock Confirm-TestTeardown { $false }

                    $null = Remove-FreeIPAEnvironment

                    Should-Invoke Confirm-TestTeardown -Times 1 -Exactly
                    Should-NotInvoke Get-FreeIPASeededObject
                    Should-NotInvoke Invoke-FreeIPARequest
                }
            }

            It 'names every type the run deletes in its one question, and none it keeps' {
                InModuleScope TestEnvironment {
                    $script:Asked = [System.Collections.Generic.List[string]]::new()
                    Mock Confirm-TestTeardown { $script:Asked.Add($Question); $false }
                    $types = $script:FreeIPATeardownType
                    $kept = @('Certificates', 'Groups')

                    $null = Remove-FreeIPAEnvironment -Keep $kept

                    $script:Asked | Should-BeCollection -Count 1
                    $wrong = @(foreach ($name in $types.Keys) {
                            if ($script:Asked[0].Contains($types[$name]) -eq ($kept -contains $name)) { $name }
                        })
                    ($wrong -join ', ') | Should-Be ''
                }
            }

            It 'describes exactly the types -Keep accepts' {
                InModuleScope TestEnvironment {
                    $keep = (Get-Command -Name Remove-FreeIPAEnvironment).Parameters['Keep']
                    $set = @($keep.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })
                    $set | Should-BeCollection -Count 1
                    (@($set[0].ValidValues | Sort-Object) -join ', ') |
                        Should-Be (@($script:FreeIPATeardownType.Keys | Sort-Object) -join ', ')
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'records a failure the server reports inside a batch against its name, and counts the rest as removed' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    [PSCustomObject]@{ result = [PSCustomObject]@{ failed = @('zz-test-db01.zz-test-lab.ipa.example.com: no such entry') }; value = @() }
                }
                $r = Remove-FreeIPAEnvironment -WarningAction SilentlyContinue -Force -Keep Users, Groups, Hostgroups -PassThru -ErrorAction SilentlyContinue
                $r.Hosts.Removed | Should-BeCollection @('zz-test-web01.zz-test-lab.ipa.example.com')
                @($r.Hosts.Errors).Count | Should-Be 1
                $r.Hosts.Errors[0] | Should-MatchString 'db01'
            }
        }
    }
}
