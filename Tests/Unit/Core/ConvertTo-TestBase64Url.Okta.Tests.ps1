#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Base64url is where JWT implementations written by hand go wrong, and the failure is
    always the same shape: it works for most inputs and produces an invalid signature for
    some, because whether padding or a '+' turns up depends on the byte length and content of
    the particular key you generated.

    These tests therefore care about the awkward lengths and about inputs that are guaranteed
    to produce the two URL-unsafe characters, rather than about a single happy path.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) { Import-Module (Join-Path $script:ModuleRoot 'TestEnvironment.psd1') }
}


# Exception to TST-01: a second suite for Core/ConvertTo-TestBase64Url.ps1, holding the cases a JWT
# signature depends on. It came from the Okta module with the provider and is kept apart from
# ConvertTo-TestBase64Url.Tests.ps1 so those cases stay together.
Describe 'ConvertTo-TestBase64Url' -Tag 'Unit', 'Private' {

    It 'produces no padding characters' {
        InModuleScope TestEnvironment {
            # Every remainder class in one test: 1, 2 and 3 bytes over a multiple of 3 are the
            # three cases standard base64 pads differently.
            foreach ($length in 1..12) {
                $bytes = [byte[]]@(1..$length)
                $encoded = ConvertTo-TestBase64Url -Bytes $bytes
                $encoded | Should-NotMatchString '='
            }
        }
    }

    It 'produces no URL-unsafe characters' {
        InModuleScope TestEnvironment {
            # 0xFB 0xFF encodes to '+/' in standard base64, so this input is guaranteed to
            # produce both of the characters that must be swapped.
            $bytes = [byte[]]@(0xFB, 0xFF, 0xBF, 0xFF, 0xEF, 0xFF)
            $encoded = ConvertTo-TestBase64Url -Bytes $bytes

            $encoded | Should-NotMatchString '\+'
            $encoded | Should-NotMatchString '/'
        }
    }

    It 'round-trips arbitrary bytes exactly' {
        InModuleScope TestEnvironment {
            $random = [System.Security.Cryptography.RandomNumberGenerator]::Create()
            foreach ($length in @(1, 2, 3, 16, 31, 32, 255, 256)) {
                $bytes = [byte[]]::new($length)
                $random.GetBytes($bytes)

                $decoded = ConvertFrom-TestBase64Url -Text (ConvertTo-TestBase64Url -Bytes $bytes)

                [Convert]::ToBase64String($decoded) | Should-Be ([Convert]::ToBase64String($bytes))
            }
            $random.Dispose()
        }
    }

    It 'preserves leading zero bytes' {
        InModuleScope TestEnvironment {
            # This is the one that matters for JWK. RFC 7518 says integer members are minimal
            # big-endian, but .NET's RSAParameters requires exact fixed lengths, so a decoder
            # that strips a leading zero produces a key that will not import. The round trip
            # has to be byte-exact, not numerically equal.
            $bytes = [byte[]]@(0x00, 0x00, 0x01, 0x02)
            $decoded = ConvertFrom-TestBase64Url -Text (ConvertTo-TestBase64Url -Bytes $bytes)

            $decoded.Length | Should-Be 4
            $decoded[0] | Should-Be 0
        }
    }

    It 'rejects a string whose length cannot be valid base64url' {
        InModuleScope TestEnvironment {
            { ConvertFrom-TestBase64Url -Text 'AAAAA' } | Should-Throw -ExceptionMessage '*Not valid base64url*'
        }
    }

    It 'returns an empty array for an empty string' {
        InModuleScope TestEnvironment {
            @(ConvertFrom-TestBase64Url -Text '').Count | Should-Be 0
        }
    }
}
