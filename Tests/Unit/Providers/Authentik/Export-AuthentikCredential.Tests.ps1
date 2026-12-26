#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The credential record is the one file this provider writes that an attacker would want.
    Pinned: the token never sits in it as plaintext where the platform can protect it, the
    record round-trips through Import unchanged, a SecretStore record holds only a pointer and
    the token comes back from the vault, and the file and its folder are restricted to the
    current user. What Import does with a record it cannot use is in its own suite.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'A placeholder vault password typed into a test.')]
param()

# Evaluated at discovery, because -Skip is decided before any BeforeAll runs.
$script:OnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($env:OS -eq 'Windows_NT')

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
            'OnWindows', 'TestRecord', 'TestVault'
        )
    }
}


Describe 'Export-AuthentikCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The whole folder goes, not just the record, so every test starts from a profile
            # with no record folder, whichever ran before it: the ACL test has to see the export
            # create the folder.
            $script:TestRecord = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'creds') -ChildPath 'auth.example.com.serviceaccount.json'
            Remove-Item -LiteralPath (Split-Path -Path $script:TestRecord -Parent) -Recurse -Force -ErrorAction SilentlyContinue
            $script:TestVault = @{}
            # Module scope, because an InModuleScope block cannot see the test file's variables.
            $script:OnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($env:OS -eq 'Windows_NT')
            Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
            Mock Set-TestVaultSecret { $script:TestVault[$SecretName] = ConvertFrom-TestSecureString -SecureString $Secret }
            Mock Get-TestVaultSecret { $script:TestVault[$SecretName] }
        }
    }

    Context 'Core Functionality' {

        It 'never writes the token as plaintext where the platform can protect it, and reads it back unchanged' {
            InModuleScope TestEnvironment {
                $written = Export-AuthentikCredential -Path $script:TestRecord -BaseUrl 'https://auth.example.com' -Username 'zz-test-automation' -UserPk 42 -Token (ConvertTo-TestSecureString -PlainText 'SECRET-TOKEN-VALUE') -Confirm:$false -WarningAction SilentlyContinue
                $written | Should-HaveType 'TestCredentialRecordFile'

                $text = [System.IO.File]::ReadAllText($script:TestRecord)
                if ($script:OnWindows) {
                    $written.Protection | Should-Be 'DPAPI'
                    $text | Should-NotMatchString 'SECRET-TOKEN-VALUE'
                } else {
                    # Off Windows there is no DPAPI, and the fallback says so loudly.
                    $written.Protection | Should-Be 'None'
                }

                $back = Import-AuthentikCredential -Path $script:TestRecord -WarningAction SilentlyContinue
                $back.Token | Should-Be 'SECRET-TOKEN-VALUE'
                $back.Username | Should-Be 'zz-test-automation'
                $back.UserPk | Should-Be 42
                $back.BaseUrl | Should-Be 'https://auth.example.com'
            }
        }

        It 'stores only a vault pointer under -UseSecretStore and reads the token from the vault' {
            InModuleScope TestEnvironment {
                $password = ConvertTo-SecureString -String 'vault-pass' -AsPlainText -Force
                $written = Export-AuthentikCredential -Path $script:TestRecord -BaseUrl 'https://auth.example.com' -Username 'zz-test-automation' -UserPk 42 -Token (ConvertTo-TestSecureString -PlainText 'SECRET-TOKEN-VALUE') -UseSecretStore -VaultPassword $password -Confirm:$false

                $written.Protection | Should-Be 'SecretStore'
                $written.SecretName | Should-Be 'AuthentikEnvironment-auth.example.com-zz-test-automation'
                $text = [System.IO.File]::ReadAllText($script:TestRecord)
                $text | Should-NotMatchString 'SECRET-TOKEN-VALUE'
                $text | Should-MatchString 'AuthentikEnvironment-auth.example.com-zz-test-automation'
                Should-Invoke Set-TestVaultSecret -Times 1 -Exactly -ParameterFilter {
                    (ConvertFrom-TestSecureString -SecureString $Secret) -eq 'SECRET-TOKEN-VALUE'
                }

                $back = Import-AuthentikCredential -Path $script:TestRecord -VaultPassword $password
                $back.Token | Should-Be 'SECRET-TOKEN-VALUE'
                $back.Protection | Should-Be 'SecretStore'
                Should-Invoke Get-TestVaultSecret -Times 1 -Exactly
            }
        }

        It 'restricts the record and its folder to the current user' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $null = Export-AuthentikCredential -Path $script:TestRecord -BaseUrl 'https://auth.example.com' -Username 'u' -UserPk 1 -Token (ConvertTo-TestSecureString -PlainText 't') -Confirm:$false -WarningAction SilentlyContinue

                $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
                foreach ($target in $script:TestRecord, (Split-Path -Path $script:TestRecord -Parent)) {
                    $acl = Get-Acl -LiteralPath $target
                    $acl.AreAccessRulesProtected | Should-BeTrue
                    $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
                    @($rules | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique) | Should-BeCollection @($me.Value)
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses to write anything when the vault is not usable' {
            InModuleScope TestEnvironment {
                Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }
                { Export-AuthentikCredential -Path $script:TestRecord -BaseUrl 'https://auth.example.com' -Username 'u' -UserPk 1 -Token (ConvertTo-TestSecureString -PlainText 't') -UseSecretStore -Confirm:$false } | Should-Throw -ExceptionMessage '*not usable*'
                Test-Path $script:TestRecord | Should-BeFalse
                Should-NotInvoke Set-TestVaultSecret
            }
        }
    }
}
