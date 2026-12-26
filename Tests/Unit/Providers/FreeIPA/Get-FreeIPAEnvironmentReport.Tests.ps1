#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The report is what a person reads to know what the seed built, and its promises are
    pinned: every section present in the one shared order, users from all three containers
    folded into one list with their lifecycle named, the class shown without the tag, the
    marker stripped from descriptions, memberships limited to seeded groups, a preserved user
    called preserved and a locked one disabled, enrolment read from has_keytab, and every file
    format written as UTF-8 so the accented names survive.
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


Describe 'Get-FreeIPAEnvironmentReport' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; AuthType = 'ServiceAccount' } }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Invoke-FreeIPARequest {
                switch ($Method) {
                    'idview_show' { [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @('zz-test-legacy-view'); appliedtohosts = @('zz-test-legacy01.zz-test-lab.ipa.example.com') } } }
                    'idoverrideuser_find' { @([PSCustomObject]@{ ipaoriginaluid = @('zmueller'); uid = @('zmueller-legacy'); uidnumber = @(5001); loginshell = @('/bin/bash'); homedirectory = @('/export/home/zmueller') }) }
                    'idoverridegroup_find' { @([PSCustomObject]@{ ipaanchoruuid = @('zz-test-dept-engineering'); cn = @('engineering-legacy'); gidnumber = @(5100) }) }
                    'automountmap_find' { @([PSCustomObject]@{ automountmapname = @('auto.home') }) }
                    'automountkey_find' { @([PSCustomObject]@{ automountkey = @('*'); automountinformation = @('-fstype=nfs4,rw zz-test-nfs01.zz-test-lab.ipa.example.com:/export/home/&') }) }
                    default { @() }
                }
            }
            Mock Get-FreeIPASeededObject {
                switch ($Type) {
                    'Users' {
                        @(
                            [PSCustomObject]@{ uid = @('praghunathan'); cn = @('Priya Raghunathan'); userclass = @('ZZ-TEST-seed', 'employee'); memberof_group = @('zz-test-dept-finance'); ipauserauthtype = @('radius'); ipatokenradiusconfiglink = @('cn=zz-test-legacy-radius,cn=radiusproxy,dc=ipa,dc=example,dc=com'); nsaccountlock = $false }
                            [PSCustomObject]@{ uid = @('jnino'); cn = @('José Niño'); userclass = @('ZZ-TEST-seed', 'employee'); title = @('Platform Engineer'); ou = @('Engineering'); manager = @('awhitfield'); memberof_group = @('zz-test-all-staff', 'ipausers'); ipauserauthtype = @('otp'); krbpasswordexpiration = @([PSCustomObject]@{ __datetime__ = '20261210024734Z' }); ipasshpubkey = @('ssh-ed25519 AAAA'); nsaccountlock = $false }
                            [PSCustomObject]@{ uid = @('talvarez'); cn = @('Tomás Álvarez'); userclass = @('ZZ-TEST-seed', 'employee'); memberof_group = @('zz-test-dept-sales'); nsaccountlock = $true }
                        )
                    }
                    'PreservedUsers' { @([PSCustomObject]@{ uid = @('rokafor'); cn = @('Rita Okafor'); userclass = @('ZZ-TEST-seed', 'employee') }) }
                    'StagedUsers' { @([PSCustomObject]@{ uid = @('lchen'); cn = @('Lin Chen'); userclass = @('ZZ-TEST-seed', 'employee') }) }
                    'Groups' { @([PSCustomObject]@{ cn = @('zz-test-team-platform'); description = @('Platform engineering team [ZZ-TEST-seed]'); objectclass = @('top', 'groupofnames', 'ipausergroup'); member_user = @('jnino', 'zmueller'); memberof_group = @('zz-test-dept-engineering'); membermanager_user = @('jnino'); membermanager_group = @('zz-test-lab-admins') }, [PSCustomObject]@{ cn = @('zz-test-ext-partners'); description = @('x [ZZ-TEST-seed]'); objectclass = @('ipaexternalgroup', 'posixgroup') }) }
                    'Hostgroups' { @([PSCustomObject]@{ cn = @('zz-test-web-servers'); description = @('Web front ends [ZZ-TEST-seed]'); member_host = @('zz-test-web01.zz-test-lab.ipa.example.com'); memberof_hostgroup = @('zz-test-all-servers') }) }
                    'Hosts' { @([PSCustomObject]@{ fqdn = @('zz-test-db01.zz-test-lab.ipa.example.com'); description = @('Primary database [ZZ-TEST-seed]'); nsosversion = @('RHEL 9.4'); userclass = @('ZZ-TEST-seed', 'server'); memberof_hostgroup = @('zz-test-db-servers'); managedby_host = @('zz-test-db01.zz-test-lab.ipa.example.com', 'zz-test-web01.zz-test-lab.ipa.example.com'); has_keytab = $false }) }
                    'HbacRules' {
                        @(
                            [PSCustomObject]@{ cn = @('zz-test-legacy-open-door'); description = @('Anyone [ZZ-TEST-seed]'); ipaenabledflag = @($false); usercategory = @('all'); hostcategory = @('all'); servicecategory = @('all') }
                            [PSCustomObject]@{ cn = @('zz-test-finance-payroll'); description = @('Finance [ZZ-TEST-seed]'); ipaenabledflag = @($true); memberuser_user = @('praghunathan'); memberuser_group = @('zz-test-dept-finance'); memberhost_host = @('zz-test-db01.zz-test-lab.ipa.example.com'); memberservice_hbacsvcgroup = @('zz-test-finance-apps') }
                        )
                    }
                    'SudoRules' { @([PSCustomObject]@{ cn = @('zz-test-dba-postgres'); ipaenabledflag = @($true); sudoorder = @(20); memberuser_user = @('jnino'); memberhost_host = @('zz-test-db01.zz-test-lab.ipa.example.com'); memberallowcmd_sudocmd = @('/usr/bin/psql'); ipasudorunasextuser = @('postgres'); ipasudoopt = @('!authenticate') }) }
                    'Roles' { @([PSCustomObject]@{ cn = @('zz-test-lab-helpdesk'); description = @('Lab helpdesk [ZZ-TEST-seed]'); memberof_privilege = @('zz-test-lab-password-reset', 'Password Policy Readers'); member_group = @('zz-test-lab-admins') }) }
                    'PasswordPolicies' { @([PSCustomObject]@{ cn = @('zz-test-dept-sales'); cospriority = @(200); krbmaxpwdlife = @(0); krbpwdminlength = @(8); passwordgracelimit = @(-1) }) }
                    'Services' { @([PSCustomObject]@{ krbcanonicalname = @('postgres/zz-test-db01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM'); managedby_host = @('zz-test-db01.zz-test-lab.ipa.example.com', 'zz-test-web01.zz-test-lab.ipa.example.com'); has_keytab = $false }) }
                    'ServiceDelegationRules' { @([PSCustomObject]@{ cn = @('zz-test-web-to-ldap'); memberprincipal = @('HTTP/zz-test-web01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM'); ipaallowedtarget_servicedelegationtarget = @('zz-test-ldap-targets') }) }
                    'ServiceDelegationTargets' { @([PSCustomObject]@{ cn = @('zz-test-ldap-targets'); memberprincipal = @('ldap/zz-test-legacy01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM') }) }
                    'IdViews' { @([PSCustomObject]@{ cn = @('zz-test-legacy-view'); description = @('Legacy [ZZ-TEST-seed]') }) }
                    'OtpTokens' { @([PSCustomObject]@{ ipatokenuniqueid = @('zz-test-mbell-expired'); ipatokenowner = @('mbell'); type = @('totp'); ipatokendisabled = $false; ipatokennotafter = @([PSCustomObject]@{ __datetime__ = '20200101000000Z' }); ipatokenotpdigits = @(8) }) }
                    'AutomemberRules' { @(([PSCustomObject]@{ cn = @('zz-test-empty-hold'); automemberexclusiveregex = @('uid=.*'); description = @('Never [ZZ-TEST-seed]') } | Add-Member -NotePropertyName automembertype -NotePropertyValue 'group' -PassThru)) }
                    'AutomountLocations' { @([PSCustomObject]@{ cn = @('zz-test-lab') }) }
                    'SelinuxUserMaps' { @([PSCustomObject]@{ cn = @('zz-test-engineering-staff'); ipaselinuxuser = @('staff_u:s0-s0:c0.c1023'); ipaenabledflag = @($true); seealso = @('zz-test-engineering-ssh') }) }
                    'CertMapRules' { @([PSCustomObject]@{ cn = @('zz-test-legacy-email-match'); ipaenabledflag = @($false); ipacertmappriority = @(20); ipacertmapmatchrule = @('<SAN:rfc822Name>.*@ipa\.example\.com'); ipacertmapmaprule = @('(mail={subject_rfc822_name})') }) }
                    'CaAcls' { @([PSCustomObject]@{ cn = @('zz-test-empty-acl'); ipaenabledflag = @($true); ipacertprofilecategory = @('all'); ipacacategory = @('all') }, [PSCustomObject]@{ cn = @('zz-test-user-certs'); ipaenabledflag = @($true); memberuser_user = @('mbell'); memberuser_group = @('zz-test-lab-admins'); ipamembercertprofile_certprofile = @('IECUserRoles'); ipamemberca_ca = @('ipa') }) }
                    'Certificates' {
                        @(
                            ([PSCustomObject]@{ serial_number = '12'; subject = 'CN=zmueller,O=IPA.EXAMPLE.COM'; status = 'REVOKED'; revocation_reason = 1; valid_not_after = 'Mon Sep 11 22:16:42 2028 UTC'; owner_user = @('zmueller') } | Add-Member -NotePropertyName ownerkind -NotePropertyValue 'user' -PassThru)
                            ([PSCustomObject]@{ serial_number = '13'; subject = 'CN=zz-test-nfs01.zz-test-lab.ipa.example.com,O=IPA.EXAMPLE.COM'; status = 'VALID'; valid_not_after = 'Sat Sep  5 20:59:01 2020 UTC'; owner_host = @('zz-test-nfs01.zz-test-lab.ipa.example.com') } | Add-Member -NotePropertyName ownerkind -NotePropertyValue 'host' -PassThru)
                        )
                    }
                    'RadiusProxies' { @([PSCustomObject]@{ cn = @('zz-test-legacy-radius'); ipatokenradiusserver = @('zz-test-legacy01.zz-test-lab.ipa.example.com:1812'); ipatokenradiussecret = @([PSCustomObject]@{ __base64__ = 'c2VjcmV0' }) }) }
                    'IdentityProviders' { @([PSCustomObject]@{ cn = @('zz-test-github'); ipaidpauthendpoint = @('https://github.com/login/oauth/authorize'); ipaidpclientid = @('zz-test-lab-client'); ipaidpscope = @('user:email'); ipaidpclientsecret = @([PSCustomObject]@{ __base64__ = 'c2VjcmV0' }) }) }
                    'DnsZones' { @(([PSCustomObject]@{ idnsname = @([PSCustomObject]@{ __dns_name__ = 'zz-test-lab.ipa.example.com.' }); idnszoneactive = @($true); idnsallowdynupdate = @($false); idnssoarname = @([PSCustomObject]@{ __dns_name__ = 'hostmaster.zz-test-lab.ipa.example.com.' }) } | Add-Member -NotePropertyName zonekind -NotePropertyValue 'Forward' -PassThru)) }
                    'DnsRecords' {
                        @(
                            ([PSCustomObject]@{ idnsname = @([PSCustomObject]@{ __dns_name__ = '@' }); nsrecord = @('ipa.example.com.'); mxrecord = @('10 zz-test-legacy01.zz-test-lab.ipa.example.com.') } | Add-Member -NotePropertyName zonename -NotePropertyValue 'zz-test-lab.ipa.example.com.' -PassThru)
                            ([PSCustomObject]@{ idnsname = @([PSCustomObject]@{ __dns_name__ = 'lb' }); arecord = @('10.213.0.10', '10.213.0.11') } | Add-Member -NotePropertyName zonename -NotePropertyValue 'zz-test-lab.ipa.example.com.' -PassThru)
                        )
                    }
                    default { @() }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'folds every container into one users list with the lifecycle named and the tag stripped from the class' {
            InModuleScope TestEnvironment {
                $r = Get-FreeIPAEnvironmentReport -PassThru
                $r | Should-HaveType 'FreeIPAEnvironmentReport'
                @($r.Users.Login) | Should-BeCollection @('jnino', 'lchen', 'praghunathan', 'rokafor', 'talvarez')
                ($r.Users | Where-Object -Property Login -EQ -Value 'praghunathan').AuthLink |
                    Should-Be 'zz-test-legacy-radius'
                ($r.Users | Where-Object -Property Login -EQ -Value 'jnino').AuthLink | Should-Be ''
                ($r.Users | Where-Object -Property Login -EQ -Value 'jnino').Lifecycle | Should-Be 'Active'
                ($r.Users | Where-Object -Property Login -EQ -Value 'talvarez').Lifecycle | Should-Be 'Disabled'
                ($r.Users | Where-Object -Property Login -EQ -Value 'rokafor').Lifecycle | Should-Be 'Preserved'
                ($r.Users | Where-Object -Property Login -EQ -Value 'lchen').Lifecycle | Should-Be 'Staged'
                $jose = $r.Users | Where-Object -Property Login -EQ -Value 'jnino'
                $jose.Class | Should-Be 'employee'
                $jose.Groups | Should-Be 'zz-test-all-staff'
                $jose.AuthType | Should-Be 'otp'
                $jose.PublicKeys | Should-Be 1
                $jose.PasswordExpires | Should-Be ([DateTime]::new(2026, 12, 10, 2, 47, 34, [DateTimeKind]::Utc))
                $jose.Name | Should-Be 'José Niño'
            }
        }

        It 'types the groups, strips the marker, counts members and reads enrolment from has_keytab' {
            InModuleScope TestEnvironment {
                $r = Get-FreeIPAEnvironmentReport -PassThru
                $team = $r.Groups | Where-Object -Property Name -EQ -Value 'zz-test-team-platform'
                $team.Type | Should-Be 'nonposix'
                $team.Description | Should-Be 'Platform engineering team'
                $team.MemberUsers | Should-Be 2
                $team.MemberOf | Should-Be 'zz-test-dept-engineering'
                $team.Managers | Should-Be 'jnino; zz-test-lab-admins'
                ($r.Groups | Where-Object -Property Name -EQ -Value 'zz-test-ext-partners').Type |
                    Should-Be 'external'
                $r.Hostgroups[0].MemberHosts | Should-Be 1
                $db = $r.Hosts[0]
                $db.Enrolled | Should-BeFalse
                $db.Class | Should-Be 'server'
                $db.ManagedBy | Should-Be 'zz-test-web01.zz-test-lab.ipa.example.com'
                $db.Description | Should-Be 'Primary database'
            }
        }

        It 'reads a category of all as the clause, names the members otherwise, and calls a disabled rule disabled' {
            InModuleScope TestEnvironment {
                $r = Get-FreeIPAEnvironmentReport -PassThru
                $open = $r.HbacRules | Where-Object -Property Name -EQ -Value 'zz-test-legacy-open-door'
                $open.Enabled | Should-BeFalse
                $open.Users | Should-Be 'all'
                $open.Services | Should-Be 'all'
                $payroll = $r.HbacRules | Where-Object -Property Name -EQ -Value 'zz-test-finance-payroll'
                $payroll.Enabled | Should-BeTrue
                $payroll.Users | Should-Be 'praghunathan; zz-test-dept-finance'
                $payroll.Services | Should-Be 'zz-test-finance-apps'
                $sudo = $r.SudoRules[0]
                $sudo.RunAsUsers | Should-Be 'postgres'
                $sudo.Options | Should-Be '!authenticate'
                $sudo.Order | Should-Be '20'
                $r.Roles[0].Privileges | Should-Be 'zz-test-lab-password-reset; Password Policy Readers'
                $r.PasswordPolicies[0].GraceLimit | Should-Be '-1'
                $r.Services[0].Host | Should-Be 'zz-test-db01.zz-test-lab.ipa.example.com'
                $r.Services[0].ManagedBy | Should-Be 'zz-test-web01.zz-test-lab.ipa.example.com'
                @($r.ServiceDelegation.Kind) | Should-BeCollection @('Rule', 'Target')
                $r.ServiceDelegation[0].Targets | Should-Be 'zz-test-ldap-targets'
            }
        }

        It 'reads the views with their hosts and overrides, the tokens with their expiry, and the automount keys per map' {
            InModuleScope TestEnvironment {
                $r = Get-FreeIPAEnvironmentReport -PassThru
                $r.IdViews[0].AppliedTo | Should-Be 'zz-test-legacy01.zz-test-lab.ipa.example.com'
                $r.IdViews[0].UserOverrides | Should-Be 1
                $r.IdViews[0].GroupOverrides | Should-Be 1
                @($r.IdOverrides.Kind) | Should-BeCollection @('User', 'Group')
                ($r.IdOverrides | Where-Object -Property Kind -EQ -Value 'User').Login |
                    Should-Be 'zmueller-legacy'
                ($r.IdOverrides | Where-Object -Property Kind -EQ -Value 'Group').Gid | Should-Be '5100'
                $r.OtpTokens[0].Expired | Should-BeTrue
                $r.OtpTokens[0].Enabled | Should-BeTrue
                $r.OtpTokens[0].Digits | Should-Be '8'
                $r.AutomemberRules[0].Exclusive | Should-Be 'uid=.*'
                $r.AutomemberRules[0].Type | Should-Be 'group'
                $r.Automount[0].Map | Should-Be 'auto.home'
                $r.Automount[0].Info | Should-MatchString 'zz-test-nfs01'
                $r.SelinuxUserMaps[0].HbacRule | Should-Be 'zz-test-engineering-ssh'
                $r.CertMapRules[0].Enabled | Should-BeFalse
                $r.CertMapRules[0].Priority | Should-Be '20'
                $r.CaAcls[0].Name | Should-Be 'zz-test-empty-acl'
                $r.CaAcls[0].Profiles | Should-Be 'all'
                $r.CaAcls[0].Users | Should-Be ''
                $r.CaAcls[1].Users | Should-Be 'mbell; zz-test-lab-admins'
                $r.CaAcls[1].Profiles | Should-Be 'IECUserRoles'
                $r.CaAcls[1].CAs | Should-Be 'ipa'
                @($r.Certificates.Kind) | Should-BeCollection @('host', 'user')
                $nfs = $r.Certificates | Where-Object -Property Kind -EQ -Value 'host'
                $nfs.Owner | Should-Be 'zz-test-nfs01.zz-test-lab.ipa.example.com'
                $nfs.Status | Should-Be 'VALID'
                $nfs.Expired | Should-BeTrue
                $zoe = $r.Certificates | Where-Object -Property Kind -EQ -Value 'user'
                $zoe.Status | Should-Be 'REVOKED'
                $zoe.Reason | Should-Be '1'
                $zoe.Expired | Should-BeFalse
                $zoe.NotAfter | Should-Be ([DateTime]::new(2028, 9, 11, 22, 16, 42, [DateTimeKind]::Utc))
                # A zone counts its records by value, and each value of each type is its own row.
                $r.DnsZones[0].Name | Should-Be 'zz-test-lab.ipa.example.com.'
                $r.DnsZones[0].Kind | Should-Be 'Forward'
                $r.DnsZones[0].Contact | Should-Be 'hostmaster.zz-test-lab.ipa.example.com.'
                $r.DnsZones[0].DynamicUpdate | Should-BeFalse
                $r.DnsZones[0].Records | Should-Be 4
                @($r.DnsRecords | ForEach-Object { '{0} {1} {2}' -f $_.Name, $_.Type, $_.Data }) | Should-BeCollection @('@ MX 10 zz-test-legacy01.zz-test-lab.ipa.example.com.', '@ NS ipa.example.com.', 'lb A 10.213.0.10', 'lb A 10.213.0.11')
                # Proxies and providers with the users linked to each, and never a secret.
                @($r.IdentityProviders | ForEach-Object { '{0}/{1}/{2}' -f $_.Kind, $_.Name, $_.LinkedUsers }) | Should-BeCollection @('Idp/zz-test-github/0', 'Radius/zz-test-legacy-radius/1')
                ($r.IdentityProviders | Where-Object -Property Kind -EQ -Value 'Idp').Endpoint | Should-Be 'https://github.com/login/oauth/authorize'
                ($r | ConvertTo-Json -Depth 6) | Should-NotMatchString 'c2VjcmV0'
            }
        }

        It 'renders every section in the shared order to the console' {
            InModuleScope TestEnvironment {
                $null = Get-FreeIPAEnvironmentReport
                @($script:FreeIPAReportSections).Count | Should-BeGreaterThan 0
                foreach ($section in $script:FreeIPAReportSections) {
                    Should-Invoke Write-TestInformation -Times 1 -Exactly -ParameterFilter { $MessageData -like "$section (*" }
                }
                $script:FreeIPAReportSections | Should-BeCollection @('Users', 'Groups', 'Hostgroups', 'Hosts', 'Netgroups', 'HbacRules', 'SudoRules', 'Roles', 'PasswordPolicies', 'Services', 'ServiceDelegation', 'IdViews', 'IdOverrides', 'OtpTokens', 'AutomemberRules', 'Automount', 'SelinuxUserMaps', 'CertMapRules', 'CaAcls', 'Certificates', 'DnsZones', 'DnsRecords', 'IdentityProviders')
            }
        }

        It 'writes every file format as UTF-8' {
            InModuleScope TestEnvironment {
                $json = Join-Path -Path $TestDrive -ChildPath 'r.json'
                Get-FreeIPAEnvironmentReport -OutputFormat JSON -OutputPath $json
                ([System.IO.File]::ReadAllText($json, [System.Text.Encoding]::UTF8)) | Should-MatchString 'José Niño'

                $html = Join-Path -Path $TestDrive -ChildPath 'r.html'
                Get-FreeIPAEnvironmentReport -OutputFormat HTML -OutputPath $html
                ([System.IO.File]::ReadAllText($html, [System.Text.Encoding]::UTF8)) | Should-MatchString '<h2>Hosts \(1\)</h2>'

                $folder = Join-Path -Path $TestDrive -ChildPath 'csv'
                Get-FreeIPAEnvironmentReport -OutputFormat CSV -OutputPath $folder
                @(Get-ChildItem $folder -Filter 'FreeIPALab*.csv').Count | Should-Be 23
                (Import-Csv (Join-Path -Path $folder -ChildPath 'FreeIPALabUsers.csv') -Encoding UTF8 | Where-Object -Property Login -EQ -Value 'jnino').Name | Should-Be 'José Niño'
            }
        }
    }

    Context 'Error Handling' {

        It 'requires a path for a file format' {
            InModuleScope TestEnvironment {
                { Get-FreeIPAEnvironmentReport -OutputFormat JSON } | Should-Throw -ExceptionMessage '*-OutputPath*'
            }
        }
    }
}
