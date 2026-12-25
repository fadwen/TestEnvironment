#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Encryption at rest for every provider's durable credential: a service app private key that
    can mint admin-scoped tokens, a service account token or password.

    The failure mode these guard against is the quiet one: a value that looks encrypted and is
    not. ConvertFrom-SecureString returns a long hex string either way, so "it produced output"
    proves nothing. The tests therefore assert on the two properties that actually matter -
    the plaintext is not recoverable by inspection, and the round trip is exact - rather than
    on the shape of the result.
#>

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    $script:Scratch = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "protect-$([Guid]::NewGuid())"
    New-Item -ItemType Directory -Path $script:Scratch -Force | Out-Null

    # Inside InModuleScope, $script: resolves to the MODULE's scope rather than this file's, so
    # the path has to be pushed across explicitly. Reading $script:Scratch in there without this
    # silently yields $null, which surfaces as "cannot bind argument to parameter 'Path'".
    InModuleScope TestEnvironment -Parameters @{ ScratchPath = $script:Scratch } {
        param($ScratchPath)
        $script:Scratch = $ScratchPath
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Scratch'
        )
    }

    Remove-Item -Path $script:Scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Protect-TestSecret' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Parameter Validation' {

        It 'takes the secret as a SecureString and refuses an empty one' {
            InModuleScope TestEnvironment {
                (Get-Command -Name Protect-TestSecret).Parameters['Secret'].ParameterType |
                    Should-Be ([System.Security.SecureString])

                { Protect-TestSecret -Secret ([System.Security.SecureString]::new()) } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Protect-TestSecret'
            }
        }
    }

    Context 'Core Functionality' {

        It 'does not leave the plaintext recoverable by inspection' {
            InModuleScope TestEnvironment {
                $secret = 'kty-RSA-d-VERYSECRETKEYMATERIAL'
                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret)

                $protected | Should-HaveType 'TestProtectedSecret'
                $protected.Value | Should-NotBe $secret
                $protected.Value.Contains('VERYSECRET') | Should-BeFalse
                $protected.Value.Contains($secret) | Should-BeFalse
            }
        }

        It 'round-trips exactly, including JSON punctuation and non-ASCII' {
            InModuleScope TestEnvironment {
                $secret = '{"kty":"RSA","note":"a `$dollar, a ''quote'' and Z' + [string][char]0xFC + 'rich"}'
                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret)

                Unprotect-TestSecret -Method $protected.Method -Value $protected.Value |
                    Should-Be $secret
            }
        }

        It 'reports DPAPI on Windows so the caller can record what it wrote' {
            # The Method is written into the credential file and drives how it is read back, so a
            # wrong value here is unrecoverable rather than merely inaccurate.
            InModuleScope TestEnvironment {
                if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) {
                    (Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText 'x')).Method | Should-Be 'DPAPI'
                }
            }
        }

        It 'never returns a value the plaintext can be read straight back out of' {
            # The regression, found by running on Linux. ConvertFrom-SecureString does not throw
            # off Windows and does not encrypt either - it returns the UTF-16 bytes of the
            # plaintext as hex, so 'SECRETKEYMATERIAL' came back as 5300450043... and decoded
            # straight back. The module recorded Protection = DPAPI and Encrypted = True for a
            # credential sitting in effective plaintext.
            #
            # This asserts the property rather than the platform, so it holds wherever it runs:
            # if the Method says DPAPI, the value must not be a hex encoding of the plaintext.
            InModuleScope TestEnvironment {
                $secret = 'SECRETKEYMATERIAL'
                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret) -WarningAction SilentlyContinue

                if ($protected.Method -eq 'DPAPI') {
                    $isHex = ($protected.Value -match '^[0-9a-fA-F]+$' -and
                        ($protected.Value.Length % 2) -eq 0)
                    if ($isHex) {
                        $raw = [byte[]]::new($protected.Value.Length / 2)
                        for ($i = 0; $i -lt $raw.Length; $i++) {
                            $raw[$i] = [Convert]::ToByte($protected.Value.Substring($i * 2, 2), 16)
                        }
                        [System.Text.Encoding]::Unicode.GetString($raw).Contains($secret) |
                            Should-BeFalse
                    }
                }
            }
        }

        It 'claims DPAPI only on Windows' {
            InModuleScope TestEnvironment {
                $isWin32 = $PSVersionTable['Platform'] -eq 'Win32NT'
                $onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $isWin32 -or ($env:OS -eq 'Windows_NT')

                $method = (Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText 'x') -WarningAction SilentlyContinue).Method

                if ($onWindows) { $method | Should-Be 'DPAPI' } else { $method | Should-Be 'None' }
            }
        }

        It 'keeps a DPAPI result whose bytes happen to hold the plaintext somewhere' {
            # A real blob read as UTF-16 held a one-character secret about once in a thousand, and
            # that was taken for an unencrypted value, so the secret went to disk unprotected.
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
                $blob = '01000000D08C9DDF0115D1118C7A00C04FC297EB' + '7800' + '0100000000000000'
                Mock ConvertFrom-SecureString { $blob }

                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText 'x')

                $protected.Method | Should-Be 'DPAPI'
                $protected.Value | Should-Be $blob
            }
        }

        It 'returns the plain value with Method None where the platform has no DPAPI' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Linux' } }
                $secret = 'tok-' + [string][char]0xE9 + '-42'

                $secure = ConvertTo-TestSecureString -PlainText $secret
                $protected = Protect-TestSecret -Secret $secure -WarningAction SilentlyContinue

                $protected | Should-HaveType 'TestProtectedSecret'
                $protected.Method | Should-Be 'None'
                [string]::Equals($protected.Value, $secret, [StringComparison]::Ordinal) | Should-BeTrue
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses a result that is the plaintext as hex, in either case (<Case>)' -ForEach @(
            @{ Case = 'upper' }
            @{ Case = 'lower' }
        ) {
            # What ConvertFrom-SecureString returns where there is no DPAPI, measured on Linux
            # with PowerShell 7.7: the UTF-16 bytes of the plaintext, in lowercase hex.
            InModuleScope TestEnvironment -Parameters @{ Case = $Case } {
                param($Case)
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
                $secret = 'tok-' + [string][char]0xE9
                $hex = [System.BitConverter]::ToString([System.Text.Encoding]::Unicode.GetBytes($secret)).Replace('-', '')
                if ($Case -eq 'lower') { $hex = $hex.ToLowerInvariant() }
                Mock ConvertFrom-SecureString { $hex }

                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret) -WarningAction SilentlyContinue

                $protected.Method | Should-Be 'None'
            }
        }
    }
}

Describe 'Unprotect-TestSecret' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'passes an unprotected value straight through when the method says None' {
            InModuleScope TestEnvironment {
                Unprotect-TestSecret -Method 'None' -Value 'plain' | Should-Be 'plain'
            }
        }
    }

    Context 'Error Handling' {

        It 'explains what to do when a DPAPI blob will not decrypt' {
            # DPAPI ties the secret to the user and the machine, so this is what a copied profile
            # looks like. The raw CryptographicException names none of that.
            InModuleScope TestEnvironment {
                { Unprotect-TestSecret -Method 'DPAPI' -Value 'deadbeefnotarealblob' } |
                    Should-Throw -ExceptionMessage '*machine*'
            }
        }
    }
}
