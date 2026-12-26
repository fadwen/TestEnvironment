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

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
}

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

        It 'does not leave the plaintext recoverable by inspection' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $secret = 'kty-RSA-d-VERYSECRETKEYMATERIAL'
                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret)

                $protected | Should-HaveType 'TestProtectedSecret'
                $protected.Value | Should-NotBe $secret
                $protected.Value.Contains('VERYSECRET') | Should-BeFalse
                $protected.Value.Contains($secret) | Should-BeFalse
            }
        }

        It 'round-trips exactly, including JSON punctuation and non-ASCII' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $secret = '{"kty":"RSA","note":"a `$dollar, a ''quote'' and Z' + [string][char]0xFC + 'rich"}'
                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret)

                Unprotect-TestSecret -Method $protected.Method -Value $protected.Value |
                    Should-Be $secret
            }
        }

        It 'reports DPAPI so the caller can record what it wrote' -Skip:(-not $script:OnWindows) {
            # The Method is written into the credential file and drives how it is read back, so a
            # wrong value here is unrecoverable rather than merely inaccurate.
            InModuleScope TestEnvironment {
                (Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText 'x')).Method | Should-Be 'DPAPI'
            }
        }

        It 'never returns a value the plaintext can be read straight back out of' -Skip:(-not $script:OnWindows) {
            # The regression, found by running on Linux. ConvertFrom-SecureString does not throw
            # off Windows and does not encrypt either - it returns the UTF-16 bytes of the
            # plaintext as hex, so 'SECRETKEYMATERIAL' came back as 5300450043... and decoded
            # straight back. The module recorded Protection = DPAPI and Encrypted = True for a
            # credential sitting in effective plaintext.
            #
            # The refusal that replaced it off Windows is tested below, and on the platform itself in
            # SecretStorageOffWindows.Tests.ps1. Here the value must not be a hex encoding of the
            # plaintext.
            InModuleScope TestEnvironment {
                $secret = 'SECRETKEYMATERIAL'
                $protected = Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret)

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
    }

    Context 'Error Handling' {

        It 'refuses where the platform has no DPAPI, and never calls the cmdlet that only encodes' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Linux' } }
                Mock ConvertFrom-SecureString { 'encoded' }

                { Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText 'tok-42') } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretNotEncryptable,*' -ExceptionMessage '*-UseSecretStore*'

                Should-NotInvoke ConvertFrom-SecureString
            }
        }

        It 'names the vault and keeps the cause when Windows cannot encrypt' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
                $cause = [System.Security.Cryptography.CryptographicException]::new('The profile is not loaded.')
                Mock ConvertFrom-SecureString { throw $cause }

                $thrown = { Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText 'tok-42') } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretEncryptionFailed,*' -ExceptionMessage '*profile is not loaded*-UseSecretStore*'

                $thrown.Exception.InnerException |
                    Should-HaveType ([System.Security.Cryptography.CryptographicException])
                $thrown.Exception.Message | Should-NotBeLikeString '*tok-42*'
            }
        }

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

                { Protect-TestSecret -Secret (ConvertTo-TestSecureString -PlainText $secret) } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretNotEncrypted,*'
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
