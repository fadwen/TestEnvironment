#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The credential record is the one file this provider writes that an attacker would want.
    Pinned: the password never sits in it as plaintext where the platform can protect it, the
    record round-trips through Import unchanged including the pinned CA, a SecretStore record
    holds only a pointer and the password comes back from the vault, and the file and its
    folder are restricted to the current user. The protection itself lives in Core and is
    exercised through it. What Import does with a record it cannot use is in its own suite.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'A placeholder vault password typed into a test.')]
param()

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


Describe 'Export-FreeIPACredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The whole folder goes, not just the record, so every test starts from a profile
            # with no record folder, whichever ran before it: the ACL test has to see the export
            # create the folder.
            $script:TestRecord = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'creds') -ChildPath 'ipa.example.com.freeipa.json'
            Remove-Item -LiteralPath (Split-Path -Path $script:TestRecord -Parent) -Recurse -Force -ErrorAction SilentlyContinue
            $script:TestVault = @{}
            $script:OnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($env:OS -eq 'Windows_NT')
            Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
            Mock Set-TestVaultSecret { $script:TestVault[$SecretName] = ConvertFrom-TestSecureString -SecureString $Secret }
            Mock Get-TestVaultSecret { $script:TestVault[$SecretName] }
        }
    }

    Context 'Core Functionality' {

        It 'never writes the password as plaintext where the platform can protect it, and reads it and the CA back unchanged' {
            InModuleScope TestEnvironment {
                $written = Export-FreeIPACredential -Path $script:TestRecord -BaseUrl 'https://ipa.example.com' -Username 'zz-test-automation' -Password (ConvertTo-TestSecureString -PlainText 'SECRET-PASSWORD') -CaCertificate "-----BEGIN CERTIFICATE-----`nabc`n-----END CERTIFICATE-----" -Confirm:$false -WarningAction SilentlyContinue
                $written | Should-HaveType 'TestCredentialRecordFile'

                $text = [System.IO.File]::ReadAllText($script:TestRecord)
                if ($script:OnWindows) {
                    $written.Protection | Should-Be 'DPAPI'
                    $text | Should-NotMatchString 'SECRET-PASSWORD'
                } else {
                    $written.Protection | Should-Be 'None'
                }
                $text | Should-MatchString '"provider": *"FreeIPA"'

                $back = Import-FreeIPACredential -Path $script:TestRecord -WarningAction SilentlyContinue
                $back | Should-HaveType 'FreeIPACredential'
                $back.Password | Should-Be 'SECRET-PASSWORD'
                $back.Username | Should-Be 'zz-test-automation'
                $back.BaseUrl | Should-Be 'https://ipa.example.com'
                $back.CaCertificate | Should-MatchString 'BEGIN CERTIFICATE'
            }
        }

        It 'stores only a vault pointer under -UseSecretStore and reads the password from the vault' {
            InModuleScope TestEnvironment {
                $password = ConvertTo-SecureString -String 'vault-pass' -AsPlainText -Force
                $written = Export-FreeIPACredential -Path $script:TestRecord -BaseUrl 'https://ipa.example.com' -Username 'zz-test-automation' -Password (ConvertTo-TestSecureString -PlainText 'SECRET-PASSWORD') -UseSecretStore -VaultPassword $password -Confirm:$false

                $written.Protection | Should-Be 'SecretStore'
                $written.SecretName | Should-Be 'FreeIPAEnvironment-ipa.example.com-zz-test-automation'
                $text = [System.IO.File]::ReadAllText($script:TestRecord)
                $text | Should-NotMatchString 'SECRET-PASSWORD'
                Should-Invoke Set-TestVaultSecret -Times 1 -Exactly -ParameterFilter {
                    (ConvertFrom-TestSecureString -SecureString $Secret) -eq 'SECRET-PASSWORD'
                }

                $back = Import-FreeIPACredential -Path $script:TestRecord -VaultPassword $password
                $back.Password | Should-Be 'SECRET-PASSWORD'
                $back.Protection | Should-Be 'SecretStore'
                $back.CaCertificate | Should-BeNull
            }
        }

        It 'restricts the record and its folder to the current user' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $null = Export-FreeIPACredential -Path $script:TestRecord -BaseUrl 'https://ipa.example.com' -Username 'u' -Password (ConvertTo-TestSecureString -PlainText 'p') -Confirm:$false -WarningAction SilentlyContinue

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
                { Export-FreeIPACredential -Path $script:TestRecord -BaseUrl 'https://ipa.example.com' -Username 'u' -Password (ConvertTo-TestSecureString -PlainText 'p') -UseSecretStore -Confirm:$false } | Should-Throw -ExceptionMessage '*not usable*'
                Test-Path $script:TestRecord | Should-BeFalse
                Should-NotInvoke Set-TestVaultSecret
            }
        }
    }
}
