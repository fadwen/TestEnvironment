#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A token's secret is a credential, so it is never kept or returned. Pinned too: each token
    enrolled on its owner, the QR code suppressed, the disabled and expired states, and the
    immutable fields left alone on a re-run.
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
            'Calls'
        )
    }
}


Describe 'New-FreeIPAOtpToken' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                [PSCustomObject]@{ result = [PSCustomObject]@{ ipatokenuniqueid = @($Arguments[0]); ipatokenotpkey = 'SECRET-KEY-MATERIAL'; uri = 'otpauth://totp/x?secret=SECRET-KEY-MATERIAL' } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'enrols each token on its owner with the QR code suppressed, and never keeps or returns the secret' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAOtpToken -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAOtpTokenResult'
                $r.CreatedTokens | Should-Be 4
                $adds = @($script:Calls | Where-Object { $_.Method -eq 'otptoken_add' })
                $adds.Arguments | Should-BeCollection @('zz-test-jnino-phone', 'zz-test-zmueller-key', 'zz-test-talvarez-old', 'zz-test-mbell-expired')
                foreach ($add in $adds) {
                    $add.Options.no_qrcode | Should-BeTrue
                    $add.Options.description | Should-MatchString '\[ZZ-TEST-seed\]$'
                    $add.Options.ContainsKey('ipatokenotpkey') | Should-BeFalse
                }
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-jnino-phone' }).Options.ipatokenowner | Should-Be 'jnino'
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-zmueller-key' }).Options.type | Should-Be 'hotp'
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-zmueller-key' }).Options.ipatokenvendor | Should-Be 'Yubico'
                ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-talvarez-old' }).Options.ipatokendisabled | Should-BeTrue
                $expired = ($adds | Where-Object { $_.Arguments[0] -eq 'zz-test-mbell-expired' }).Options
                $expired.ipatokenotpdigits | Should-Be 8
                (ConvertFrom-FreeIPADateTime -Value $expired.ipatokennotafter) | Should-BeLessThan ([DateTimeOffset]::UtcNow)
                ($r | ConvertTo-Json -Depth 5) | Should-NotMatchString 'SECRET-KEY-MATERIAL'
                ($r.Tokens | Where-Object -Property Key -EQ -Value 'mbell-expired').Expired | Should-BeTrue
            }
        }

        It 'modifies only what a token can change on a re-run' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ ipatokenuniqueid = @('zz-test-jnino-phone') }) }
                $r = New-FreeIPAOtpToken -TokenId jnino-phone -PassThru -Confirm:$false
                $r.UpdatedTokens | Should-Be 1
                $mod = ($script:Calls | Where-Object { $_.Method -eq 'otptoken_mod' })
                $mod.Options.ContainsKey('type') | Should-BeFalse
                $mod.Options.ContainsKey('ipatokenotpalgorithm') | Should-BeFalse
                $mod.Options.ipatokendisabled | Should-BeFalse
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'otptoken_add' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAOtpToken -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
