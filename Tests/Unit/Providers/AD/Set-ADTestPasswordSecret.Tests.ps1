#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Storing the generated service account passwords in a vault. An entry holds its password as a
    SecureString and the vault takes one, so the plain value is never read here. What is pinned:
    the vault is handed the entry's own SecureString under a namespaced name, and an entry whose
    password is text, or missing, is skipped and not stored.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Stored'
        )
    }
}


Describe 'Set-ADTestPasswordSecret' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Stored = [System.Collections.Generic.List[object]]::new()
            Mock Import-Module { }
            Mock Get-SecretVault { [PSCustomObject]@{ Name = 'ADTestEnvironment' } }
            Mock Get-SecretInfo { }
            # The write goes through Set-TestVaultSecret, the one place the module writes to a
            # vault, which hands Set-Secret the value as -SecureStringSecret.
            Mock Set-Secret {
                $script:Stored.Add([PSCustomObject]@{
                        Name = $Name
                        Secret = $SecureStringSecret
                        Vault = $Vault
                        Metadata = $Metadata
                    })
            }
        }
    }

    Context 'Core Functionality' {

        It 'hands the vault the SecureString the entry holds, under a namespaced name' {
            InModuleScope TestEnvironment {
                $password = ConvertTo-TestSecureString -PlainText 'example-value'
                $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

                $result = Set-ADTestPasswordSecret -PasswordData @($entry) -Confirm:$false
                $result | Should-HaveType 'ADTestPasswordSecretResult'

                $script:Stored | Should-BeCollection -Count 1
                [object]::ReferenceEquals($script:Stored[0].Secret, $password) | Should-BeTrue
                $script:Stored[0].Name | Should-BeLikeString 'ADTestEnvironment-svc-example-*'
                $script:Stored[0].Vault | Should-Be 'ADTestEnvironment'
                @($result.StoredSecrets) | Should-BeCollection -Count 1
                @($result.SkippedSecrets) | Should-BeCollection -Count 0
            }
        }

        It 'records which account the secret belongs to in its metadata' {
            InModuleScope TestEnvironment {
                $password = ConvertTo-TestSecureString -PlainText 'example-value'
                $entry = @{ ServiceAccountName = 'svc-example'; Password = $password; Description = 'Reporting' }

                $null = Set-ADTestPasswordSecret -PasswordData @($entry) -Confirm:$false

                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].Metadata.ServiceAccount | Should-Be 'svc-example'
                $script:Stored[0].Metadata.Description | Should-Be 'Reporting'
                $script:Stored[0].Metadata.Source | Should-Be 'ADTestEnvironment'
            }
        }

        It 'writes the dates of the metadata the same way under the culture <Culture>' -ForEach @(
            @{ Culture = 'en-US' }
            @{ Culture = 'th-TH' }
            @{ Culture = 'ar-SA' }
        ) {
            # Get-ADTestPasswordFromVault picks the newest secret by the text of StoredDate and parses
            # ExpirationDate. The year of this date is 2569 under th-TH and 1448 under ar-SA.
            InModuleScope TestEnvironment -Parameters @{ Culture = $Culture } {
                param($Culture)
                Mock Get-Date { [datetime]'2026-12-05T13:04:05' }
                $entry = @{
                    ServiceAccountName = 'svc-example'
                    Password = ConvertTo-TestSecureString -PlainText 'example-value'
                    CreatedDate = [datetime]'2026-12-04T01:02:03'
                    ExpirationDate = [datetime]'2027-01-02T03:04:05'
                }
                $thread = [System.Threading.Thread]::CurrentThread
                $sessionCulture = $thread.CurrentCulture
                try {
                    $thread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
                    $null = Set-ADTestPasswordSecret -PasswordData @($entry) -Confirm:$false
                } finally {
                    $thread.CurrentCulture = $sessionCulture
                }

                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].Name | Should-Be 'ADTestEnvironment-svc-example-20261205-130405'
                $script:Stored[0].Metadata.StoredDate | Should-Be '2026-12-05 13:04:05'
                $script:Stored[0].Metadata.CreatedDate | Should-Be '2026-12-04 01:02:03'
                $script:Stored[0].Metadata.ExpirationDate | Should-Be '2027-01-02 03:04:05'
            }
        }

        It 'stores nothing under -WhatIf and does not report the secret as stored' {
            # The suppression on the function says Set-TestVaultSecret asks once for each secret.
            # This pins that it is the call that stops the write, and that a write that did not
            # happen is not counted.
            InModuleScope TestEnvironment {
                $password = ConvertTo-TestSecureString -PlainText 'example-value'
                $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

                $result = Set-ADTestPasswordSecret -PasswordData @($entry) -WhatIf

                Should-Invoke -CommandName Set-Secret -Times 0 -Exactly
                @($result.StoredSecrets) | Should-BeCollection -Count 0
                @($result.SkippedSecrets) | Should-BeCollection -Count 1
                $result.SkippedSecrets[0].SkipReason | Should-Be 'The write was not confirmed'
                $result.SkippedSecrets[0].Skipped | Should-BeTrue
                @($result.Warnings) | Should-BeCollection -Count 1
            }
        }

        It 'records a write the caller declined as skipped, with a warning' {
            # -WhatIf does not reach this: a confirmation that is refused makes the writer return
            # false with no what-if line, so the warning is the only thing the caller is told.
            InModuleScope TestEnvironment {
                Mock Set-TestVaultSecret { $false }
                $password = ConvertTo-TestSecureString -PlainText 'example-value'
                $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

                $output = Set-ADTestPasswordSecret -PasswordData @($entry) -Confirm:$false 3>&1
                $warnings = @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $result = @($output | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })[0]

                @($result.StoredSecrets) | Should-BeCollection -Count 0
                @($result.SkippedSecrets) | Should-BeCollection -Count 1
                $result.SkippedSecrets[0].Skipped | Should-BeTrue
                $result.SkippedSecrets[0].SkipReason | Should-Be 'The write was not confirmed'
                @($result.Warnings) | Should-BeCollection -Count 1
                $result.Warnings[0] | Should-BeLikeString '*svc-example*was not stored*'
                $warnings | Should-BeCollection -Count 1
                $warnings[0].Message | Should-Be $result.Warnings[0]
            }
        }

        It 'skips an entry whose password is <Case>, and stores the rest' -ForEach @(
            @{ Case = 'text'; Value = 'plain-text-value' }
            @{ Case = 'missing'; Value = $null }
            @{ Case = 'an empty SecureString'; Value = [System.Security.SecureString]::new() }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Value = $Value } {
                $entries = @(
                    @{ ServiceAccountName = 'svc-bad'; Password = $Value }
                    @{ ServiceAccountName = 'svc-good'; Password = (ConvertTo-TestSecureString -PlainText 'example-value') }
                )

                $skipArgs = @{
                    PasswordData = $entries
                    Confirm = $false
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                $result = Set-ADTestPasswordSecret @skipArgs

                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].Name | Should-BeLikeString 'ADTestEnvironment-svc-good-*'
                @($result.SkippedSecrets) | Should-BeCollection -Count 1
                $result.SkippedSecrets[0].ServiceAccount | Should-Be 'svc-bad'

                # One reason for all three, and it names the cause: a text password is present,
                # so calling it missing sends the reader looking for a value that is there.
                $expected = 'Skipping entry whose Password is not a non-empty SecureString for account: svc-bad'
                $result.SkippedSecrets[0].SkipReason | Should-Be 'Password is not a non-empty SecureString'
                @($result.Warnings) | Should-BeCollection -Count 1
                $result.Warnings[0] | Should-Be $expected
                @($warnings | Where-Object { "$_" -eq $expected }) | Should-BeCollection -Count 1
            }
        }

        It 'counts in TotalStored the passwords the vault took, and not the ones it skipped' {
            # The orchestration reads this property. It once did not exist, so the count the seed
            # reported was empty and a run that skipped every entry looked like one that stored all.
            InModuleScope TestEnvironment {
                Mock Get-SecretInfo { [PSCustomObject]@{ Name = $Name } } -ParameterFilter { $Name -like '*svc-there-*' }
                $entries = @(
                    @{ ServiceAccountName = 'svc-there'; Password = (ConvertTo-TestSecureString -PlainText 'example-a') }
                    @{ ServiceAccountName = 'svc-new'; Password = (ConvertTo-TestSecureString -PlainText 'example-b') }
                    @{ ServiceAccountName = 'svc-text'; Password = 'plain-text-value' }
                )

                $result = Set-ADTestPasswordSecret -PasswordData $entries -Confirm:$false -WarningAction SilentlyContinue

                $result.TotalPasswords | Should-Be 3
                $result.TotalStored | Should-Be 1
                @($result.SkippedSecrets) | Should-BeCollection -Count 2
                $script:Stored | Should-BeCollection -Count 1

                $none = Set-ADTestPasswordSecret -PasswordData @($entries[0], $entries[2]) -Confirm:$false -WarningAction SilentlyContinue
                $none.TotalStored | Should-Be 0
            }
        }
    }

    Context 'Error Handling' {

        It 'fails an entry whose secret lookup failed, writes nothing over it, and stores the rest' {
            InModuleScope TestEnvironment {
                # A non-terminating error, as the store gives one. Read as no secret, the write
                # that follows would replace a secret that may be there.
                Mock Get-SecretInfo -ParameterFilter { $Name -like '*svc-unreadable-*' } -MockWith {
                    Write-Error -Message 'Store file integrity check failed.' -ErrorId 'StoreUnreadable'
                }
                $first = ConvertTo-TestSecureString -PlainText 'value-one'
                $second = ConvertTo-TestSecureString -PlainText 'value-two'
                $storeArgs = @{
                    PasswordData = @(
                        @{ ServiceAccountName = 'svc-unreadable'; Password = $first }
                        @{ ServiceAccountName = 'svc-fine'; Password = $second }
                    )
                    Confirm = $false
                    ErrorAction = 'Continue'
                    WarningAction = 'SilentlyContinue'
                }

                $result = Set-ADTestPasswordSecret @storeArgs

                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0].Name | Should-BeLikeString '*svc-fine-*'
                @($result.FailedSecrets) | Should-BeCollection -Count 1
                $result.FailedSecrets[0].ServiceAccount | Should-Be 'svc-unreadable'
                $result.FailedSecrets[0].Error | Should-BeLikeString '*integrity check failed*'
                $result.TotalStored | Should-Be 1
            }
        }

        Context 'A failure before anything is stored' {

            # Both messages reach the person who ran New-ADTestServiceAccount -UseSecretStore, through
            # the orchestration's warning, so each names only what that person can run.
            It 'names only commands the module exports when the vault is not there' {
                # Read here and not in the module scope, which sees the private functions too.
                $exported = @((Get-Module -Name TestEnvironment).ExportedFunctions.Keys)

                InModuleScope TestEnvironment -Parameters @{ Exported = $exported } {
                    param($Exported)

                    Mock Get-SecretVault { }
                    $password = ConvertTo-TestSecureString -PlainText 'example-value'
                    $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

                    $store = { Set-ADTestPasswordSecret -PasswordData @($entry) -VaultName 'Lab' -Confirm:$false }
                    $failure = $store |
                        Should-Throw -ExceptionMessage "SecretStore vault 'Lab' was not found*"

                    $named = @([regex]::Matches($failure.Exception.Message, '\b[A-Z][a-z]+-[A-Za-z]+\b') |
                            ForEach-Object { $_.Value })
                    ($named -join ', ') | Should-Be (
                        'New-ADTestServiceAccount, New-TestEnvironment, Connect-TestEnvironment')
                    # Where the passwords are is the caller's to say: it knows about -PassThru and
                    # -ExportPasswordFile, and this function does not.
                    $failure.Exception.Message | Should-NotBeLikeString '*PassThru*'
                    $failure.Exception.Message | Should-NotBeLikeString '*nowhere else*'
                    $failure.Exception.Message | Should-NotBeLikeString '*warnings above*'
                    @($named | Where-Object { $Exported -notcontains $_ }) | Should-BeCollection -Count 0
                    Should-Invoke -CommandName Set-Secret -Times 0 -Exactly
                }
            }

            It 'says a vault lookup that failed failed, and not that the vault is missing' {
                InModuleScope TestEnvironment {
                    Mock Get-SecretVault {
                        Write-Error -Message 'The vault registry could not be read.' -ErrorId 'RegistryUnreadable'
                    }
                    $password = ConvertTo-TestSecureString -PlainText 'example-value'
                    $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

                    $caught = $null
                    try {
                        $storeArgs = @{
                            PasswordData = @($entry)
                            VaultName = 'Lab'
                            Confirm = $false
                            ErrorAction = 'Continue'
                        }
                        $null = Set-ADTestPasswordSecret @storeArgs
                    } catch {
                        $caught = $_
                    }

                    $caught | Should-NotBeNull
                    $expected = ("Could not look up SecretStore vault 'Lab', so no password was stored:" +
                        '*could not be read*')
                    $caught.Exception.Message | Should-BeLikeString $expected
                    $caught.Exception.Message | Should-NotBeLikeString '*was not found*'
                    Should-Invoke -CommandName Set-Secret -Times 0 -Exactly
                }
            }

            It 'names the module to install when SecretManagement cannot be imported' {
                InModuleScope TestEnvironment {
                    Mock Import-Module { throw 'no such module' }
                    $password = ConvertTo-TestSecureString -PlainText 'example-value'
                    $entry = @{ ServiceAccountName = 'svc-example'; Password = $password }

                    $failure = { Set-ADTestPasswordSecret -PasswordData @($entry) -Confirm:$false } |
                        Should-Throw -ExceptionMessage 'The Microsoft.PowerShell.SecretManagement module could not*'

                    # Install-Module is there on Windows PowerShell 5.1, where a domain controller
                    # runs this, and on PowerShell 7. Install-PSResource is not there on 5.1.
                    $failure.Exception.Message |
                        Should-BeLikeString '*Install-Module Microsoft.PowerShell.SecretManagement -Scope CurrentUser*'
                    $failure.Exception.Message | Should-NotBeLikeString '*Install-PSResource*'
                    $failure.Exception.Message | Should-BeLikeString '*no such module*'
                    $failure.Exception.Message | Should-NotBeLikeString '*Test-ADTestSecretStorePrerequisite*'
                    Should-Invoke -CommandName Set-Secret -Times 0 -Exactly
                }
            }
        }
    }
}
