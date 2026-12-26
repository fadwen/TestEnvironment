#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A match rule is a regular expression, so a domain written into one unescaped would match
    others. Pinned: the domain and the realm escaped, and the disabled rule disabled.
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


Describe 'New-FreeIPACertMapRule' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com'; Realm = 'IPA.EXAMPLE.COM' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                [PSCustomObject]@{ result = [PSCustomObject]@{ cn = @($Arguments[0]) } }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the three rules with the domain and the realm escaped into the match rules, and disables the disabled one' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPACertMapRule -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPACertMapRuleResult'
                $r.CreatedRules | Should-Be 3
                $realm = ($script:Calls | Where-Object { $_.Method -eq 'certmaprule_add' -and $_.Arguments[0] -eq 'zz-test-realm-ca' }).Options
                $realm.ipacertmapmatchrule | Should-Be '<ISSUER>CN=Certificate Authority,O=IPA\.EXAMPLE\.COM'
                $realm.ipacertmapmaprule | Should-Be '(userCertificate;binary={cert!bin})'
                $realm.ipacertmappriority | Should-Be 5
                $smartcard = ($script:Calls | Where-Object { $_.Method -eq 'certmaprule_add' -and $_.Arguments[0] -eq 'zz-test-lab-smartcard' }).Options
                $smartcard.ipacertmapmatchrule | Should-Be '<ISSUER>CN=Lab Issuing CA,O=IPALAB'
                $smartcard.ipacertmapmaprule | Should-MatchString '^\(ipacertmapdata='
                $smartcard.ipacertmappriority | Should-Be 10
                $email = ($script:Calls | Where-Object { $_.Method -eq 'certmaprule_add' -and $_.Arguments[0] -eq 'zz-test-legacy-email-match' }).Options
                $email.ipacertmapmatchrule | Should-Be '<SAN:rfc822Name>.*@ipa\.example\.com'
                Should-Invoke Invoke-FreeIPARequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'certmaprule_disable' -and $Arguments[0] -eq 'zz-test-legacy-email-match' }
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -eq 'certmaprule_disable' -and $Arguments[0] -eq 'zz-test-lab-smartcard' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPACertMapRule -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}
