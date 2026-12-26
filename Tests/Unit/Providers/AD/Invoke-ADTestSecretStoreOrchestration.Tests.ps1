#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The step between the service account seed and the vault. What is pinned is the count it
    reports: PasswordsStored is the number Set-ADTestPasswordSecret says the vault took. The two
    once disagreed on the property's name, so the count was always empty, and the callers took a
    result with no errors to mean every password was stored. The writer underneath is the real
    one here, with only the vault cmdlets mocked, so a renamed property fails this suite.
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
            'Entries', 'OwnPassword', 'Stored'
        )
    }
}


Describe 'Invoke-ADTestSecretStoreOrchestration' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Stored = [System.Collections.Generic.List[string]]::new()
            Mock Write-Verbose { }
            Mock Test-ADTestSecretStorePrerequisite { [PSCustomObject]@{ AllModulesAvailable = $true; Errors = @() } }
            Mock New-ADTestSecretVault {
                [PSCustomObject]@{ VaultCreated = $true; VaultConfigured = $true; Errors = @(); Warnings = @() }
            }
            Mock Import-Module { }
            Mock Get-SecretVault { [PSCustomObject]@{ Name = 'Lab' } }
            Mock Get-SecretInfo { }
            Mock Set-Secret { $script:Stored.Add($Name) }
            $script:Entries = @(
                @{ ServiceAccountName = 'svc-a'; Password = (ConvertTo-TestSecureString -PlainText 'example-a') }
                @{ ServiceAccountName = 'svc-b'; Password = (ConvertTo-TestSecureString -PlainText 'example-b') }
                @{ ServiceAccountName = 'svc-c'; Password = (ConvertTo-TestSecureString -PlainText 'example-c') }
            )
        }
    }

    Context 'Core Functionality' {

        It 'reports every password as stored when the vault took them all' {
            InModuleScope TestEnvironment {
                $result = Invoke-ADTestSecretStoreOrchestration -PasswordData $script:Entries -VaultName 'Lab'
                $result | Should-HaveType 'ADTestSecretStoreResult'

                $result.PasswordsStored | Should-Be 3
                $result.TotalPasswords | Should-Be 3
                @($result.Errors) | Should-BeCollection -Count 0
                $script:Stored | Should-BeCollection -Count 3
            }
        }

        It 'reports the number stored, not the number given, when some entries were skipped' {
            InModuleScope TestEnvironment {
                Mock Get-SecretInfo { [PSCustomObject]@{ Name = $Name } } -ParameterFilter { $Name -like '*svc-b-*' }
                $script:Entries[2]['Password'] = 'plain-text-value'

                $result = Invoke-ADTestSecretStoreOrchestration -PasswordData $script:Entries -VaultName 'Lab' -WarningAction SilentlyContinue

                $result.PasswordsStored | Should-Be 1
                $result.TotalPasswords | Should-Be 3
                @($result.Errors) | Should-BeCollection -Count 0
                @($result.SecretResult.SkippedSecrets) | Should-BeCollection -Count 2
                @($result.Warnings) | Should-BeCollection -Count 2
                $script:Stored | Should-BeCollection -Count 1
                $script:Stored[0] | Should-BeLikeString '*svc-a-*'
            }
        }

        It 'reports none stored when every entry was skipped, without an error' {
            InModuleScope TestEnvironment {
                Mock Get-SecretInfo { [PSCustomObject]@{ Name = $Name } }

                $result = Invoke-ADTestSecretStoreOrchestration -PasswordData $script:Entries -VaultName 'Lab' -WarningAction SilentlyContinue

                $result.PasswordsStored | Should-Be 0
                @($result.Errors) | Should-BeCollection -Count 0
                Should-Invoke Set-Secret -Times 0 -Exactly
                Should-Invoke Write-Verbose -Times 1 -Exactly -ParameterFilter {
                    $Message -eq 'Stored 0 of 3 passwords in vault'
                }
            }
        }

        It 'hands the vault the password it was given, and leaves the default in place otherwise' {
            InModuleScope TestEnvironment {
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault'

                $null = Invoke-ADTestSecretStoreOrchestration -PasswordData $script:Entries -VaultName 'Lab' -VaultPassword $script:OwnPassword
                $null = Invoke-ADTestSecretStoreOrchestration -PasswordData $script:Entries -VaultName 'Lab'

                Should-Invoke New-ADTestSecretVault -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'Lab' -and -not $NoDefaultPassword -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
                Should-Invoke New-ADTestSecretVault -Times 1 -Exactly -ParameterFilter {
                    $VaultName -eq 'Lab' -and -not $NoDefaultPassword -and
                    -not $PesterBoundParameters.ContainsKey('VaultPassword')
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'tries every entry and reports the number stored when one write fails, under the error preference <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
            @{ Preference = 'SilentlyContinue' }
            @{ Preference = 'Ignore' }
        ) {
            # A failed write once ended the loop under Stop: the entries after it were never
            # tried and the result was lost, so a vault holding one password was reported as
            # holding none.
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                Mock Set-Secret {
                    if ($Name -like '*svc-b-*') { throw 'The vault refused this one.' }
                    $script:Stored.Add($Name)
                }
                $runArgs = @{
                    PasswordData = $script:Entries
                    VaultName = 'Lab'
                    ErrorAction = $Preference
                    WarningAction = 'SilentlyContinue'
                }

                $output = @(Invoke-ADTestSecretStoreOrchestration @runArgs 2>&1)

                # The refusal is in Errors, which the caller reports; an error record here
                # would end the function under Stop and ignore a caller who asked for silence.
                @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) |
                    Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 1
                $result = $output[0]
                $result.PasswordsStored | Should-Be 2
                $result.TotalPasswords | Should-Be 3
                @($result.Errors) | Should-BeCollection -Count 1
                $result.Errors[0] | Should-BeLikeString "*Failed to store secret for 'svc-b'*The vault refused this one.*"
                Should-Invoke Set-Secret -Times 3 -Exactly
                $script:Stored | Should-BeCollection -Count 2
            }
        }

        It 'stores nothing and reports the error when the vault could not be made' {
            InModuleScope TestEnvironment {
                Mock New-ADTestSecretVault {
                    [PSCustomObject]@{ VaultCreated = $false; VaultConfigured = $false; Errors = @('store is locked'); Warnings = @() }
                }

                $result = Invoke-ADTestSecretStoreOrchestration -PasswordData $script:Entries -VaultName 'Lab' -ErrorAction SilentlyContinue

                $result.PasswordsStored | Should-Be 0
                @($result.Errors) | Should-BeCollection -Count 1
                $result.Errors[0] | Should-BeLikeString '*store is locked*'
                Should-Invoke Set-Secret -Times 0 -Exactly
            }
        }
    }
}
