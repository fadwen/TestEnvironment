#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Connecting is the one step every other command depends on, and its failure modes are
    quiet: a connection stored before it was proven leaves every later command failing with
    an unrelated message, and a -PassThru that carried the password would put it in every
    transcript. Both are pinned here, along with what FreeIPA does to passwords - an admin-set
    one is expired on arrival, and the realm's policy expires the service account's on its own
    schedule - and what the connect does about each: change a bootstrap credential only when
    told the new password, rotate the service account's on its own and rewrite the record.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
    Justification = 'Test passwords, typed into a test file.')]
param()

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Logins', 'OwnPassword', 'SuppliedCredential'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Connect-FreeIPAEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:FreeIPAConnection = $null
            $script:SuppliedCredential = [pscredential]::new('admin', (ConvertTo-SecureString -String 'admin-pw' -AsPlainText -Force))
            Mock New-FreeIPAHttpClient {
                $client = [PSCustomObject]@{ Disposed = $false }
                $client | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $this.Disposed = $true }
                [PSCustomObject]@{ Client = $client; Cookies = $null }
            }
            Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $true; Reason = $null } }
            Mock Invoke-FreeIPARequest {
                switch ($Method) {
                    'ping' { [PSCustomObject]@{ summary = 'IPA server version 4.13.1. API version 2.257' } }
                    'whoami' { [PSCustomObject]@{ arguments = @($Connection.Username) } }
                    'env' { [PSCustomObject]@{ result = [PSCustomObject]@{ domain = 'ipa.example.com'; realm = 'IPA.EXAMPLE.COM' } } }
                }
            }
            Mock Set-FreeIPAPassword { }
            Mock Export-FreeIPACredential { [PSCustomObject]@{ Path = $Path; Protection = 'DPAPI' } }
        }
    }

    Context 'Parameter Validation' {

        It 'rejects a prefix with no trailing separator' {
            InModuleScope TestEnvironment {
                { Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -Credential $script:SuppliedCredential -Prefix 'LAB' } | Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Connect-FreeIPAEnvironment'
            }
        }

        It 'rejects a CA file that is not PEM' {
            InModuleScope TestEnvironment {
                $notPem = Join-Path -Path $TestDrive -ChildPath 'ca.txt'
                [System.IO.File]::WriteAllText($notPem, 'not a certificate')
                { Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -Credential $script:SuppliedCredential -CertificateAuthorityPath $notPem } | Should-Throw -ExceptionMessage '*PEM*'
            }
        }
    }

    Context 'Core Functionality' {

        BeforeEach {
            Set-TestStandInEncryption
        }

        It 'stores the connection with what the server said about itself' {
            InModuleScope TestEnvironment {
                Connect-FreeIPAEnvironment -BaseUrl 'https://ipa.example.com/' -Credential $script:SuppliedCredential

                $script:FreeIPAConnection.BaseUrl | Should-Be 'https://ipa.example.com'
                $script:FreeIPAConnection.Username | Should-Be 'admin'
                $script:FreeIPAConnection.Password | Should-Be 'admin-pw'
                $script:FreeIPAConnection.AuthType | Should-Be 'Credential'
                $script:FreeIPAConnection.ApiVersion | Should-Be '2.257'
                $script:FreeIPAConnection.Domain | Should-Be 'ipa.example.com'
                $script:FreeIPAConnection.Realm | Should-Be 'IPA.EXAMPLE.COM'
                $script:FreeIPAConnection.Prefix | Should-Be 'ZZ-TEST-'
                $script:FreeIPAConnection.SeedTag | Should-Be 'ZZ-TEST-seed'
            }
        }

        It 'never returns the password or the client' {
            InModuleScope TestEnvironment {
                $result = Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -Credential $script:SuppliedCredential -PassThru

                $result.PSObject.Properties.Name | Should-NotContainCollection @('Password')
                $result.PSObject.Properties.Name | Should-NotContainCollection @('Client')
                ($result | ConvertTo-Json -Depth 3) | Should-NotMatchString 'admin-pw'
                $result.Identity | Should-Be 'admin'
                $result.PinnedCa | Should-BeFalse
            }
        }

        It 'changes an expired bootstrap password when it is told the new one' {
            InModuleScope TestEnvironment {
                $script:Logins = 0
                Mock Connect-FreeIPASession {
                    $script:Logins++
                    if ($script:Logins -eq 1) { return [PSCustomObject]@{ Success = $false; Reason = 'password-expired' } }
                    [PSCustomObject]@{ Success = $true; Reason = $null }
                }

                Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -Credential $script:SuppliedCredential -NewPassword (ConvertTo-SecureString -String 'fresh-pw' -AsPlainText -Force)
                Should-Invoke Set-FreeIPAPassword -Times 1 -Exactly -ParameterFilter {
                    $Username -eq 'admin' -and
                        (ConvertFrom-TestSecureString -SecureString $OldPassword) -eq 'admin-pw' -and
                        (ConvertFrom-TestSecureString -SecureString $NewPassword) -eq 'fresh-pw'
                }
                $script:FreeIPAConnection.Password | Should-Be 'fresh-pw'
            }
        }

        It 'reads the record under -ServiceAccount, trusts the CA it carries, and rotates an expired password' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPACredentialPath { 'C:\record.json' }
                Mock Import-FreeIPACredential {
                    [PSCustomObject]@{ BaseUrl = 'https://ipa.example.com'; Username = 'zz-test-automation'; Password = 'old-pw'; CaCertificate = '-----BEGIN CERTIFICATE-----x'; Protection = 'DPAPI'; VaultName = $null }
                }
                $script:Logins = 0
                Mock Connect-FreeIPASession {
                    $script:Logins++
                    if ($script:Logins -eq 1) { return [PSCustomObject]@{ Success = $false; Reason = 'password-expired' } }
                    [PSCustomObject]@{ Success = $true; Reason = $null }
                }

                Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -ServiceAccount -WarningAction SilentlyContinue

                Should-Invoke New-FreeIPAHttpClient -Times 1 -Exactly -ParameterFilter { $CaCertificate -like '-----BEGIN CERTIFICATE-----*' }
                Should-Invoke Set-FreeIPAPassword -Times 1 -Exactly -ParameterFilter {
                    $Username -eq 'zz-test-automation' -and
                        (ConvertFrom-TestSecureString -SecureString $OldPassword) -eq 'old-pw'
                }
                Should-Invoke Export-FreeIPACredential -Times 1 -Exactly -ParameterFilter { $Path -eq 'C:\record.json' -and
                        (ConvertFrom-TestSecureString -SecureString $Password) -ne 'old-pw' -and $CaCertificate -like '-----BEGIN*' }
                $script:FreeIPAConnection.AuthType | Should-Be 'ServiceAccount'
                $script:FreeIPAConnection.Identity | Should-Be 'zz-test-automation'
                $script:FreeIPAConnection.CredentialPath | Should-Be 'C:\record.json'
            }
        }

        It 'writes a rotated password back to the vault it came from, with the password of the caller' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPACredentialPath { 'C:\record.json' }
                Mock Import-FreeIPACredential {
                    [PSCustomObject]@{
                        BaseUrl = 'https://ipa.example.com'
                        Username = 'zz-test-automation'
                        Password = 'old-pw'
                        CaCertificate = '-----BEGIN CERTIFICATE-----x'
                        Protection = 'SecretStore'
                        VaultName = 'LabVault'
                    }
                }
                $script:Logins = 0
                Mock Connect-FreeIPASession {
                    $script:Logins++
                    if ($script:Logins -eq 1) {
                        return [PSCustomObject]@{ Success = $false; Reason = 'password-expired' }
                    }
                    [PSCustomObject]@{ Success = $true; Reason = $null }
                }
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $connectArgs = @{
                    BaseUrl = 'https://ipa.example.com'
                    ServiceAccount = $true
                    VaultPassword = $script:OwnPassword
                    WarningAction = 'SilentlyContinue'
                }

                Connect-FreeIPAEnvironment @connectArgs

                Should-Invoke Export-FreeIPACredential -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and $VaultName -eq 'LabVault' -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'derives the domain from the server name when the realm does not report one' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    switch ($Method) {
                        'ping' { [PSCustomObject]@{ summary = 'IPA server version 4.13.1. API version 2.257' } }
                        'whoami' { [PSCustomObject]@{ arguments = @('admin') } }
                        'env' { throw 'FreeIPA env failed' }
                    }
                }

                Connect-FreeIPAEnvironment -BaseUrl https://ipa.lab.example.com -Credential $script:SuppliedCredential -WarningAction SilentlyContinue
                $script:FreeIPAConnection.Domain | Should-Be 'lab.example.com'
            }
        }
    }

    Context 'Error Handling' {

        It 'leaves an expired password alone where the new one could not be encrypted (<Case>)' -ForEach @(
            @{ Case = 'off Windows'; Platform = 'Linux' }
            @{ Case = 'Windows without a working DPAPI'; Platform = 'Windows' }
        ) {
            # A record an earlier version wrote off Windows. Changed first, the only copy of the
            # new password would have been in this session.
            InModuleScope TestEnvironment -Parameters @{ Platform = $Platform } {
                param($Platform)
                $runtime = [PSCustomObject]@{ Platform = $Platform }
                Mock Get-TestRuntime { $runtime }
                Mock ConvertFrom-SecureString { throw 'The system cannot find the file specified.' }
                Mock Get-FreeIPACredentialPath { 'C:\record.json' }
                Mock Import-FreeIPACredential {
                    [PSCustomObject]@{
                        BaseUrl = 'https://ipa.example.com'
                        Username = 'zz-test-automation'
                        Password = 'old-pw'
                        CaCertificate = '-----BEGIN CERTIFICATE-----x'
                        Protection = 'None'
                        VaultName = $null
                    }
                }
                Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $false; Reason = 'password-expired' } }

                # This command has no -UseSecretStore, so the advice is the command that has.
                { Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -ServiceAccount } |
                    Should-Throw -FullyQualifiedErrorId 'FreeIPAPasswordNotRotated,*' -ExceptionMessage (
                        'Could not authenticate*expired*not changed*-Credential*New-TestServiceApp -Force -UseSecretStore*')

                Should-NotInvoke Set-FreeIPAPassword
                Should-NotInvoke Export-FreeIPACredential
            }
        }

        It 'stores nothing when the login is refused' {
            InModuleScope TestEnvironment {
                Mock Connect-FreeIPASession { [PSCustomObject]@{ Success = $false; Reason = 'invalid-password' } }

                { Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -Credential $script:SuppliedCredential } |
                    Should-Throw -ExceptionMessage '*Could not authenticate*invalid-password*'

                $script:FreeIPAConnection | Should-BeNull
            }
        }

        It 'refuses an expired bootstrap password when it is not told the new one' {
            InModuleScope TestEnvironment {
                $script:Logins = 0
                Mock Connect-FreeIPASession {
                    $script:Logins++
                    if ($script:Logins -eq 1) { return [PSCustomObject]@{ Success = $false; Reason = 'password-expired' } }
                    [PSCustomObject]@{ Success = $true; Reason = $null }
                }

                { Connect-FreeIPAEnvironment -BaseUrl https://ipa.example.com -Credential $script:SuppliedCredential } |
                    Should-Throw -ExceptionMessage '*expired*-NewPassword*'
                Should-NotInvoke Set-FreeIPAPassword
            }
        }

        It 'refuses a realm whose domain is neither reported nor in the server name' {
            InModuleScope TestEnvironment {
                Mock Invoke-FreeIPARequest {
                    switch ($Method) {
                        'ping' { [PSCustomObject]@{ summary = 'IPA server version 4.13.1. API version 2.257' } }
                        'whoami' { [PSCustomObject]@{ arguments = @('admin') } }
                        'env' { throw 'FreeIPA env failed' }
                    }
                }

                { Connect-FreeIPAEnvironment -BaseUrl https://ipa -Credential $script:SuppliedCredential -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*cannot be derived*'
                $script:FreeIPAConnection | Should-BeNull
            }
        }
    }
}
