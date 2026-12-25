#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A certificate request has to be real PKCS#10 DER, built from in-box .NET in both editions.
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


Describe 'New-FreeIPACertificateRequest' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'builds a PKCS#10 request from in-box .NET, as PEM, with a SAN when asked' {
            InModuleScope TestEnvironment {
                $pem = New-FreeIPACertificateRequest -Subject 'CN=zz-test-web01.zz-test-lab.ipa.example.com,O=IPA.EXAMPLE.COM' -DnsName 'zz-test-web01.zz-test-lab.ipa.example.com' -EmailAddress 'x@ipa.example.com'
                $pem | Should-MatchString '^-----BEGIN CERTIFICATE REQUEST-----'
                $pem | Should-MatchString '-----END CERTIFICATE REQUEST-----\n$'
                $body = ($pem -replace '-----[A-Z ]+-----', '') -replace '\s', ''
                $der = [Convert]::FromBase64String($body)
                # A DER SEQUENCE, and the subject and the SAN names inside it.
                $der[0] | Should-Be 0x30
                $text = [System.Text.Encoding]::ASCII.GetString($der)
                $text | Should-MatchString 'zz-test-web01\.zz-test-lab\.ipa\.example\.com'
                $text | Should-MatchString 'x@ipa\.example\.com'
                $text | Should-MatchString 'IPA\.EXAMPLE\.COM'
            }
        }

        It 'builds a request with no SAN extension when given no names, and two requests never share a key' {
            InModuleScope TestEnvironment {
                $a = New-FreeIPACertificateRequest -Subject 'CN=jnino,O=IPA.EXAMPLE.COM'
                $b = New-FreeIPACertificateRequest -Subject 'CN=jnino,O=IPA.EXAMPLE.COM'
                $a | Should-NotBe $b
                $a.Length | Should-BeLessThan (New-FreeIPACertificateRequest -Subject 'CN=jnino,O=IPA.EXAMPLE.COM' -DnsName 'a.ipa.example.com').Length
            }
        }
    }
}
