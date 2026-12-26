#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Where the generated service account passwords go. The file of them is plain text, so it is
    written only when the caller asked for it with -ExportPasswordFile: it was once the default,
    and it was also what a vault that refused the passwords fell back to, so a caller who chose
    the vault could still end up with every password in a file in the current folder.

    What is pinned: no file without the switch, on any path; the vault and the file are
    independent; and a run that kept the passwords nowhere says so.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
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
            'Entries', 'OwnPassword'
        )
    }
}


Describe 'Save-ADTestServiceAccountPassword' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }
            Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 2; Errors = @() } }
            $script:Entries = @(
                @{ ServiceAccountName = 'ZZ-TEST-svc-a'; Password = ConvertTo-TestSecureString -PlainText 'example-a' }
                @{ ServiceAccountName = 'ZZ-TEST-svc-b'; Password = ConvertTo-TestSecureString -PlainText 'example-b' }
            )
        }
    }

    Context 'Core Functionality' {

        It 'writes no file and stores nothing when neither was asked for, and says the passwords were not kept' {
            InModuleScope TestEnvironment {
                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke Export-TestPasswordDocumentation
                Should-NotInvoke Invoke-ADTestSecretStoreOrchestration
                $result | Should-HaveType 'TestEnvironment.ADServiceAccountPasswordResult'
                $result.PasswordFile | Should-BeNull
                $result.SecretStoreResult | Should-BeNull
                $result.Kept | Should-BeFalse
                $notKept = @($warnings | Where-Object { "$_" -like '*2 generated service account passwords were not kept*' })
                $notKept | Should-BeCollection -Count 1
                "$($notKept[0])" | Should-BeLikeString '*-UseSecretStore*-ExportPasswordFile*'
            }
        }

        It 'says the passwords are lost when the caller was not given the result, and what to do about it' {
            InModuleScope TestEnvironment {
                $null = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -WarningVariable warnings -WarningAction SilentlyContinue

                @($warnings) | Should-BeCollection -Count 1
                $text = "$($warnings[0])"
                $text | Should-BeLikeString 'The 2 generated service account passwords were not kept in a vault or a file. They were not returned either, because -PassThru was not given, so they cannot be recovered.*'
                # Nothing that reads as if they could still be picked up.
                $text.Contains('result this command returned') | Should-BeFalse
                # The switch does nothing on a second run, so the way out is named.
                $text | Should-BeLikeString '*work only on the run that creates the accounts*skips the accounts that exist*'
                $text | Should-BeLikeString '*Remove-TestEnvironment*seed again*or reset the passwords*'
            }
        }

        It 'says where the passwords are when the caller was given the result' {
            InModuleScope TestEnvironment {
                $null = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -ResultReturned -WarningVariable warnings -WarningAction SilentlyContinue

                @($warnings) | Should-BeCollection -Count 1
                $text = "$($warnings[0])"
                $text | Should-BeLikeString 'The 2 generated service account passwords were not kept in a vault or a file. They are in the PasswordData of the result this command returned, and nowhere else; if that result was not kept in a variable they cannot be recovered.*'
                $text.Contains('-PassThru was not given') | Should-BeFalse
                $text | Should-BeLikeString '*work only on the run that creates the accounts*Remove-TestEnvironment*'
            }
        }

        It 'writes the file when -ExportPasswordFile is given, and warns where the plain text went' {
            InModuleScope TestEnvironment {
                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -ExportPasswordFile -WarningVariable warnings -WarningAction SilentlyContinue

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ParameterFilter { @($PasswordData).Count -eq 2 }
                Should-NotInvoke Invoke-ADTestSecretStoreOrchestration
                $result.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
                $result.Kept | Should-BeTrue
                @($warnings | Where-Object { "$_" -like '*plain text to: C:\out\TestAccountPW.txt' }) | Should-BeCollection -Count 1
                @($warnings | Where-Object { "$_" -like '*were not kept*' }) | Should-BeCollection -Count 0
            }
        }

        It 'adds to the file the user step wrote when it is given one' {
            InModuleScope TestEnvironment {
                $null = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -ExportPasswordFile -ExportFilePath 'C:\out\run.txt' -WarningAction SilentlyContinue

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ExclusiveFilter {
                    $FilePath -eq 'C:\out\run.txt' -and $NameProperty -eq 'ServiceAccountName'
                }
            }
        }

        It 'stores in the vault under -UseSecretStore and writes no file' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault'
                $keepArgs = @{
                    PasswordData = $script:Entries
                    UseSecretStore = $true
                    VaultName = 'Lab'
                    VaultPassword = $script:OwnPassword
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }
                $result = Save-ADTestServiceAccountPassword @keepArgs

                Should-Invoke Invoke-ADTestSecretStoreOrchestration -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'Lab' -and @($PasswordData).Count -eq 2 -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
                Should-NotInvoke Export-TestPasswordDocumentation
                $result.SecretStoreResult.PasswordsStored | Should-Be 2
                $result.PasswordFile | Should-BeNull
                $result.Stored | Should-BeTrue
                $result.Kept | Should-BeTrue
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        It 'does both when both are asked for' {
            InModuleScope TestEnvironment {
                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -ExportPasswordFile -WarningAction SilentlyContinue

                Should-Invoke Invoke-ADTestSecretStoreOrchestration -Times 1 -Exactly
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
                $result.SecretStoreResult.PasswordsStored | Should-Be 2
                $result.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
            }
        }

        It 'does nothing and warns of nothing when no password was generated' {
            InModuleScope TestEnvironment {
                $result = Save-ADTestServiceAccountPassword -PasswordData @() -UseSecretStore -ExportPasswordFile -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke Invoke-ADTestSecretStoreOrchestration
                Should-NotInvoke Export-TestPasswordDocumentation
                $result.Kept | Should-BeFalse
                @($warnings) | Should-BeCollection -Count 0
            }
        }

        It 'stores and writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -ExportPasswordFile -WhatIf -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke Invoke-ADTestSecretStoreOrchestration
                Should-NotInvoke Export-TestPasswordDocumentation
                $result.Kept | Should-BeFalse
                @($warnings) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'writes no file in place of a vault that <Case>, and says the passwords were not kept' -ForEach @(
            @{ Case = 'throws'; Expected = 'SecretStore orchestration failed: vault locked' }
            @{ Case = 'reports errors'; Expected = 'SecretStore orchestration completed with errors: denied' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Case = $Case; Expected = $Expected } {
                if ($Case -eq 'throws') {
                    Mock Invoke-ADTestSecretStoreOrchestration { throw 'vault locked' }
                } else {
                    Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 0; Errors = @('denied') } }
                }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke Export-TestPasswordDocumentation
                $result.PasswordFile | Should-BeNull
                $result.Kept | Should-BeFalse
                @($warnings | Where-Object { "$_" -eq $Expected }) | Should-BeCollection -Count 1
                @($warnings | Where-Object { "$_" -like '*were not kept*' }) | Should-BeCollection -Count 1
            }
        }

        It 'says nothing that contradicts itself when the vault is missing and <Case>' -ForEach @(
            @{ Case = 'a file was asked for'; File = $true; Returned = $true }
            @{ Case = 'the result is not returned'; File = $false; Returned = $false }
            @{ Case = 'the result is returned'; File = $false; Returned = $true }
        ) {
            # What the person who ran the exported command reads is every warning together. The
            # vault step's own message is produced for real: only the vault lookup is mocked.
            InModuleScope TestEnvironment -Parameters @{ File = $File; Returned = $Returned } {
                Mock Get-SecretVault { }
                Mock Set-Secret { }
                Mock Invoke-ADTestSecretStoreOrchestration {
                    Set-ADTestPasswordSecret -PasswordData $PasswordData -VaultName $VaultName -Confirm:$false
                }
                $saveArgs = @{
                    PasswordData = $script:Entries
                    UseSecretStore = $true
                    ExportPasswordFile = $File
                    ResultReturned = $Returned
                    WarningVariable = 'warnings'
                    WarningAction = 'SilentlyContinue'
                }

                $result = Save-ADTestServiceAccountPassword @saveArgs

                $text = @($warnings | ForEach-Object { "$_" }) -join "`n"
                $text | Should-BeLikeString '*SecretStore orchestration failed: SecretStore vault*was not found*'
                Should-Invoke -CommandName Set-Secret -Times 0 -Exactly
                # No warning is written before this one, so none may be pointed at.
                $text | Should-NotBeLikeString '*warnings above*'
                if ($File) {
                    $result.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
                    $text | Should-BeLikeString '*written as plain text to: C:\out\TestAccountPW.txt*'
                    $text | Should-NotBeLikeString '*nowhere else*'
                    $text | Should-NotBeLikeString '*were not kept*'
                } elseif ($Returned) {
                    $text | Should-BeLikeString '*They are in the PasswordData of the result this command returned*'
                    $text | Should-NotBeLikeString '*They were not returned either*'
                } else {
                    $text | Should-BeLikeString '*They were not returned either*'
                    $text | Should-NotBeLikeString '*result that -PassThru returns*'
                    $text | Should-NotBeLikeString '*result this command returned*'
                }
            }
        }

        It 'still writes the file the caller asked for when the vault refuses the passwords' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { throw 'vault locked' }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -ExportPasswordFile -WarningAction SilentlyContinue

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly
                $result.PasswordFile | Should-Be 'C:\out\TestAccountPW.txt'
                $result.Kept | Should-BeTrue
                # Kept through the file alone: the vault did not take them.
                $result.Stored | Should-BeFalse
            }
        }

        It 'reports the vault as not having stored the passwords when it returns errors, though it returned a result' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration { [PSCustomObject]@{ PasswordsStored = 0; Errors = @('denied') } }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -ExportPasswordFile -WarningAction SilentlyContinue

                $result.SecretStoreResult | Should-NotBeNull
                $result.Stored | Should-BeFalse
                $result.Kept | Should-BeTrue
            }
        }

        It 'does not report passwords as stored when the vault skipped every one, and says they were not kept' {
            # No error is returned for a skipped entry, so the absence of errors once counted as
            # stored and the warning that the passwords were lost was never written.
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration {
                    [PSCustomObject]@{
                        PasswordsStored = 0
                        Errors = @()
                        SecretResult = [PSCustomObject]@{
                            SkippedSecrets = @(
                                [PSCustomObject]@{ ServiceAccount = 'ZZ-TEST-svc-a'; SkipReason = 'Secret already exists' }
                                [PSCustomObject]@{ ServiceAccount = 'ZZ-TEST-svc-b'; SkipReason = 'The write was not confirmed' }
                            )
                        }
                    }
                }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -VaultName 'Lab' -WarningVariable warnings -WarningAction SilentlyContinue

                $result.Stored | Should-BeFalse
                $result.StoredCount | Should-Be 0
                $result.Kept | Should-BeFalse
                $partial = @($warnings | Where-Object { "$_" -like "The vault 'Lab' holds 0 of the 2 service account passwords.*" })
                $partial | Should-BeCollection -Count 1
                "$($partial[0])" | Should-BeLikeString '*ZZ-TEST-svc-a (Secret already exists); ZZ-TEST-svc-b (The write was not confirmed).'
                @($warnings | Where-Object { "$_" -like 'The 2 generated service account passwords were not kept*' }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'counts what the vault took when it also returned errors' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration {
                    [PSCustomObject]@{ PasswordsStored = 1; Errors = @("Failed to store secret for 'ZZ-TEST-svc-b': denied") }
                }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -WarningVariable warnings -WarningAction SilentlyContinue

                $result.Stored | Should-BeFalse
                $result.StoredCount | Should-Be 1
                $result.Kept | Should-BeFalse
                @($warnings | Where-Object { "$_" -like 'SecretStore orchestration completed with errors:*denied' }) |
                    Should-BeCollection -Count 1
                @($warnings | Where-Object { "$_" -like '1 of the 2 generated service account passwords were not kept*' }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'names an entry that has no account name in the list of what was not stored' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration {
                    [PSCustomObject]@{
                        PasswordsStored = 1
                        Errors = @()
                        SecretResult = [PSCustomObject]@{
                            SkippedSecrets = @([PSCustomObject]@{ ServiceAccount = $null; SkipReason = 'Missing ServiceAccountName' })
                        }
                    }
                }

                $null = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -WarningVariable warnings -WarningAction SilentlyContinue

                @($warnings | Where-Object { "$_" -like '*Not stored: an entry with no name (Missing ServiceAccountName).' }) |
                    Should-BeCollection -Count 1
            }
        }

        It 'says how many passwords were lost when the vault took only some' {
            InModuleScope TestEnvironment {
                Mock Invoke-ADTestSecretStoreOrchestration {
                    [PSCustomObject]@{
                        PasswordsStored = 1
                        Errors = @()
                        SecretResult = [PSCustomObject]@{
                            SkippedSecrets = @(
                                [PSCustomObject]@{ ServiceAccount = 'ZZ-TEST-svc-b'; SkipReason = 'Secret already exists' }
                            )
                        }
                    }
                }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -VaultName 'Lab' -WarningVariable warnings -WarningAction SilentlyContinue

                $result.Stored | Should-BeFalse
                $result.StoredCount | Should-Be 1
                $result.Kept | Should-BeFalse
                @($warnings | Where-Object { "$_" -like "The vault 'Lab' holds 1 of the 2*Not stored: ZZ-TEST-svc-b (Secret already exists)." }) |
                    Should-BeCollection -Count 1
                @($warnings | Where-Object { "$_" -like '1 of the 2 generated service account passwords were not kept*' }) |
                    Should-BeCollection -Count 1

                # The file holds every password, so with it nothing is lost.
                $both = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -UseSecretStore -ExportPasswordFile -WarningVariable bothWarnings -WarningAction SilentlyContinue
                $both.Stored | Should-BeFalse
                $both.Kept | Should-BeTrue
                @($bothWarnings | Where-Object { "$_" -like '*were not kept*' }) | Should-BeCollection -Count 0
            }
        }

        It 'reports a file that could not be written and does not claim the passwords were kept' {
            InModuleScope TestEnvironment {
                Mock Export-TestPasswordDocumentation { throw 'the file could not be restricted to the current user.' }

                $result = Save-ADTestServiceAccountPassword -PasswordData $script:Entries -ExportPasswordFile -WarningVariable warnings -WarningAction SilentlyContinue

                $result.PasswordFile | Should-BeNull
                $result.Kept | Should-BeFalse
                @($warnings | Where-Object { "$_" -like 'The password file was not written:*restricted to the current user*' }) |
                    Should-BeCollection -Count 1
                @($warnings | Where-Object { "$_" -like '*were not kept*' }) | Should-BeCollection -Count 1
            }
        }
    }
}
