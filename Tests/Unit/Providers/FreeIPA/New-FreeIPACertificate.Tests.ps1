#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The certificates are the one thing the seed asks the realm to make that the realm can
    never unmake, so what is pinned here is mostly restraint: the request built with the login
    or host name as the common name and the realm as the organisation, the SAN only where a
    row asks and the email taken from the user's own entry, a row satisfied by a certificate
    already in its state so a second run asks the CA for nothing, the revoked rows revoked with
    their reason, a refused row recorded and the rest continued, and the private key never
    returned.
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
            'Calls', 'Held', 'Serial'
        )
    }
}


Describe 'New-FreeIPACertificate' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com'; Realm = 'IPA.EXAMPLE.COM' } }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            $script:Held = @{}
            $script:Serial = 100
            Mock New-FreeIPACertificateRequest { "-----BEGIN CERTIFICATE REQUEST-----`nREQUEST FOR $Subject SAN $($DnsName -join ',') $($EmailAddress -join ',')`n-----END CERTIFICATE REQUEST-----`n" }
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options; Find = [bool]$Find })
                switch ($Method) {
                    'cert_find' {
                        $owner = @($Options.user) + @($Options.service) + @($Options.host) | Where-Object { $_ } | Select-Object -First 1
                        if ($script:Held.ContainsKey($owner)) { return @($script:Held[$owner]) }
                        return @()
                    }
                    'user_show' { return [PSCustomObject]@{ result = [PSCustomObject]@{ uid = @($Arguments[0]); mail = @("$($Arguments[0])@ipa.example.com") } } }
                    'cert_request' {
                        $script:Serial++
                        return [PSCustomObject]@{ result = [PSCustomObject]@{ serial_number = "$script:Serial"; subject = "CN=x,O=IPA.EXAMPLE.COM"; valid_not_after = 'Mon Sep 11 22:16:42 2028 UTC' } }
                    }
                    'cert_revoke' { return [PSCustomObject]@{ result = [PSCustomObject]@{ revoked = $true } } }
                }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'has no parameter for a profile, a validity or keeping the private key' {
            InModuleScope TestEnvironment {
                (Get-Command New-FreeIPACertificate).Parameters.Keys | Should-NotContainCollection @('Profile', 'ValidityDays', 'KeepPrivateKey')
            }
        }
    }

    Context 'Core Functionality' {

        It 'asks the CA for each row with the right subject, principal, profile and SAN, and revokes the revoked ones with their reason' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPACertificate -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPACertificateResult'
                $r.TotalCertificates | Should-Be 10
                $r.Issued | Should-Be 10
                $r.Revoked | Should-Be 3
                $r.Existing | Should-Be 0
                $r.Errors | Should-BeCollection -Count 0

                $requests = @($script:Calls | Where-Object { $_.Method -eq 'cert_request' })
                $requests.Count | Should-Be 10
                $ada = $requests | Where-Object { $_.Options.principal -eq 'awhitfield@IPA.EXAMPLE.COM' }
                $ada.Arguments[0] | Should-MatchString 'CN=awhitfield,O=IPA\.EXAMPLE\.COM'
                $ada.Arguments[0] | Should-MatchString 'awhitfield@ipa\.example\.com'
                $ada.Options.profile_id | Should-Be 'IECUserRoles'
                $ada.Options.add | Should-BeTrue
                # No email SAN for a row that did not ask, and the user's entry not read for it.
                $jose = $requests | Where-Object { $_.Options.principal -eq 'jnino@IPA.EXAMPLE.COM' }
                $jose.Arguments[0] | Should-NotMatchString '@ipa\.example\.com'
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'user_show' -and $Arguments[0] -eq 'jnino' }

                $web = $requests | Where-Object { $_.Options.principal -eq 'HTTP/zz-test-web01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM' }
                $web.Arguments[0] | Should-MatchString 'CN=zz-test-web01\.zz-test-lab\.ipa\.example\.com,O=IPA\.EXAMPLE\.COM SAN zz-test-web01\.zz-test-lab\.ipa\.example\.com'
                $web.Options.profile_id | Should-Be 'caIPAserviceCert'
                $nfs = $requests | Where-Object { $_.Options.principal -eq 'host/zz-test-nfs01.zz-test-lab.ipa.example.com@IPA.EXAMPLE.COM' }
                $nfs.Arguments[0] | Should-MatchString 'CN=zz-test-nfs01\.zz-test-lab\.ipa\.example\.com'

                $revocations = @($script:Calls | Where-Object { $_.Method -eq 'cert_revoke' })
                @($revocations | ForEach-Object { $_.Options.revocation_reason }) | Should-BeCollection @(1, 6, 5)
                # Every serial revoked is one this run was issued.
                $issued = @($r.Certificates.Serial)
                foreach ($revocation in $revocations) { $issued | Should-ContainCollection $revocation.Arguments[0] }

                ($r.Certificates | Where-Object -Property Key -EQ -Value 'zmueller-compromised').State |
                    Should-Be 'Revoked'
                ($r.Certificates | Where-Object -Property Key -EQ -Value 'zmueller-current').State |
                    Should-Be 'Valid'
                ($r.Certificates | Where-Object -Property Key -EQ -Value 'zmueller-current').NotAfter | Should-Be ([DateTime]::new(2028, 9, 11, 22, 16, 42, [DateTimeKind]::Utc))
                @($r.Certificates | Get-Member -MemberType NoteProperty).Name | Should-NotContainCollection @('PrivateKey', 'Key', 'Csr')
            }
        }

        It 'asks the CA for nothing a principal already holds in the state the row wants' {
            InModuleScope TestEnvironment {
                $script:Held['zmueller'] = @(
                    [PSCustomObject]@{ serial_number = '7'; status = 'REVOKED'; subject = 'CN=zmueller,O=IPA.EXAMPLE.COM'; valid_not_after = 'Mon Sep 11 22:16:42 2028 UTC' }
                    [PSCustomObject]@{ serial_number = '8'; status = 'VALID'; subject = 'CN=zmueller,O=IPA.EXAMPLE.COM'; valid_not_after = 'Mon Sep 11 22:16:42 2028 UTC' }
                )
                $script:Held['talvarez'] = @([PSCustomObject]@{ serial_number = '9'; status = 'REVOKED'; subject = 'CN=talvarez,O=IPA.EXAMPLE.COM' })
                $r = New-FreeIPACertificate -CertificateKey zmueller-compromised, zmueller-current, talvarez -PassThru -Confirm:$false
                $r.Existing | Should-Be 2
                # A revoked one on the disabled user does not satisfy a row that wants a valid one.
                $r.Issued | Should-Be 1
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'cert_request' }
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'cert_revoke' }
                ($r.Certificates | Where-Object -Property Key -EQ -Value 'zmueller-compromised').Serial |
                    Should-Be '7'
                ($r.Certificates | Where-Object -Property Key -EQ -Value 'zmueller-current').Serial | Should-Be '8'
            }
        }

        It 'asks the CA for nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPACertificate -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
                Should-NotInvoke New-FreeIPACertificateRequest
            }
        }
    }

    Context 'Error Handling' {

        It 'records a request the CA refused against its row and continues with the rest' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    if ($Method -eq 'cert_request' -and $Options.principal -like 'talvarez@*') { throw 'FreeIPA cert_request failed (ACIError 2100): Insufficient access' }
                    if ($Method -eq 'cert_find') { return @() }
                    [PSCustomObject]@{ result = [PSCustomObject]@{ serial_number = '1'; subject = 'x'; valid_not_after = 'Mon Sep 11 22:16:42 2028 UTC' } }
                }
                $r = New-FreeIPACertificate -CertificateKey talvarez, jnino, web01-http -PassThru -Confirm:$false -ErrorAction SilentlyContinue
                @($r.Errors).Count | Should-Be 1
                $r.Errors[0] | Should-MatchString 'talvarez'
                $r.Issued | Should-Be 2
            }
        }
    }
}
