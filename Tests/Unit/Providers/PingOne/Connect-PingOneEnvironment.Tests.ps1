#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    How the connect command keeps and reads the worker secret. The connection itself, the token
    and the request shape are Invoke-PingOneRequest's and have their own suite; every request is
    mocked here.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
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
            'TestSecret', 'TestTarget', 'TestVaultPassword'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Connect-PingOneEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:PingOneConnection = $null
            $script:TestSecret = ConvertTo-TestSecureString -PlainText 'example-worker-value'
            $script:TestTarget = @{
                EnvironmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'
                ClientId = 'bb016fd3-0157-40ac-8ca3-74eda168d0d9'
            }
            Mock Invoke-PingOneRequest {
                [PSCustomObject]@{
                    name = 'Sandbox'
                    type = 'SANDBOX'
                    organization = [PSCustomObject]@{ id = 'org-1' }
                    license = [PSCustomObject]@{ id = 'licence-1' }
                }
            }
            Mock Export-PingOneCredential { }
            Mock Import-PingOneCredential { throw 'Import-PingOneCredential was not expected here' }
            Mock Get-PingOneCredentialPath {
                if ($Legacy) { 'C:\records\environment.pingone.secret' } else { 'C:\records\environment.pingone.json' }
            }
        }
    }

    Context 'Core Functionality' {
        It 'stores nothing unless -SaveSecret is given' {
            InModuleScope TestEnvironment {
                $target = $script:TestTarget
                $connection = Connect-PingOneEnvironment @target -ClientSecret $script:TestSecret -PassThru

                $connection.EnvironmentName | Should-Be 'Sandbox'
                Should-Invoke -CommandName Export-PingOneCredential -Times 0 -Exactly
            }
        }

        It 'writes the record through the shared writer once the connection is proved' {
            InModuleScope TestEnvironment {
                $target = $script:TestTarget
                Connect-PingOneEnvironment @target -ClientSecret $script:TestSecret -SaveSecret

                Should-Invoke -CommandName Export-PingOneCredential -Times 1 -Exactly -ParameterFilter {
                    $Path -eq 'C:\records\environment.pingone.json' -and
                    $EnvironmentId -eq '0e2469df-9492-43bf-b8d6-8b9023795e55' -and
                    $ClientId -eq 'bb016fd3-0157-40ac-8ca3-74eda168d0d9' -and
                    [object]::ReferenceEquals($ClientSecret, $script:TestSecret) -and
                    -not $UseSecretStore
                }
            }
        }

        It 'passes -UseSecretStore and the vault password on to the record writer' {
            InModuleScope TestEnvironment {
                $target = $script:TestTarget
                $script:TestVaultPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                $connectArgs = @{
                    ClientSecret = $script:TestSecret
                    SaveSecret = $true
                    UseSecretStore = $true
                    VaultPassword = $script:TestVaultPassword
                }
                Connect-PingOneEnvironment @target @connectArgs

                Should-Invoke -CommandName Export-PingOneCredential -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and [object]::ReferenceEquals($VaultPassword, $script:TestVaultPassword)
                }
            }
        }

        It 'connects with the stored secret, naming the record and the older file to the reader' {
            InModuleScope TestEnvironment {
                Mock Import-PingOneCredential {
                    [PSCustomObject]@{
                        EnvironmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'
                        ClientId = 'bb016fd3-0157-40ac-8ca3-74eda168d0d9'
                        ClientSecret = $script:TestSecret
                        Protection = 'DPAPI'
                        Path = 'C:\records\environment.pingone.json'
                    }
                }
                $target = $script:TestTarget

                Connect-PingOneEnvironment @target -UseStoredSecret

                [object]::ReferenceEquals($script:PingOneConnection.ClientSecret, $script:TestSecret) | Should-BeTrue
                Should-Invoke -CommandName Import-PingOneCredential -Times 1 -Exactly -ParameterFilter {
                    $Path -eq 'C:\records\environment.pingone.json' -and
                    $LegacyPath -eq 'C:\records\environment.pingone.secret'
                }
                Should-Invoke -CommandName Export-PingOneCredential -Times 0 -Exactly
            }
        }

        It 'takes a secret from the older file, which names no client' {
            InModuleScope TestEnvironment {
                Mock Import-PingOneCredential {
                    [PSCustomObject]@{
                        EnvironmentId = ''
                        ClientId = ''
                        ClientSecret = $script:TestSecret
                        Protection = 'Legacy'
                        Path = 'C:\records\environment.pingone.secret'
                    }
                }
                $target = $script:TestTarget

                Connect-PingOneEnvironment @target -UseStoredSecret

                [object]::ReferenceEquals($script:PingOneConnection.ClientSecret, $script:TestSecret) | Should-BeTrue
            }
        }

        It 'removes the older secret file once the record that replaces it is written' {
            InModuleScope TestEnvironment {
                $olderPath = Join-Path -Path $TestDrive -ChildPath 'replaced.pingone.secret'
                [System.IO.File]::WriteAllText($olderPath, 'older content')
                Mock Get-PingOneCredentialPath {
                    if ($Legacy) { Join-Path -Path $TestDrive -ChildPath 'replaced.pingone.secret' } else { 'C:\records\environment.pingone.json' }
                }
                Mock Export-PingOneCredential { [PSCustomObject]@{ Path = $Path } }
                $target = $script:TestTarget

                Connect-PingOneEnvironment @target -ClientSecret $script:TestSecret -SaveSecret

                Should-Invoke -CommandName Export-PingOneCredential -Times 1 -Exactly
                Test-Path -LiteralPath $olderPath | Should-BeFalse
            }
        }

        It 'leaves the older secret file alone when <Case>' -ForEach @(
            @{ Case = '-SaveSecret is not given'; Save = $false; Written = $true }
            @{ Case = 'no record was written'; Save = $true; Written = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Save = $Save; Written = $Written } {
                $olderPath = Join-Path -Path $TestDrive -ChildPath 'kept.pingone.secret'
                [System.IO.File]::WriteAllText($olderPath, 'older content')
                Mock Get-PingOneCredentialPath {
                    if ($Legacy) { Join-Path -Path $TestDrive -ChildPath 'kept.pingone.secret' } else { 'C:\records\environment.pingone.json' }
                }
                if ($Written) {
                    Mock Export-PingOneCredential { [PSCustomObject]@{ Path = $Path } }
                }
                $target = $script:TestTarget

                Connect-PingOneEnvironment @target -ClientSecret $script:TestSecret -SaveSecret:$Save

                Test-Path -LiteralPath $olderPath | Should-BeTrue
            }
        }
    }

    Context 'Error Handling' {
        It 'stores nothing, not even the record, when the credential is refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-PingOneRequest { throw 'invalid_client' }
                $target = $script:TestTarget

                { Connect-PingOneEnvironment @target -ClientSecret $script:TestSecret -SaveSecret } |
                    Should-Throw -ExceptionMessage '*Could not read environment*invalid_client*'

                Should-Invoke -CommandName Export-PingOneCredential -Times 0 -Exactly
                Should-Invoke -CommandName Get-PingOneCredentialPath -Times 0 -Exactly -ParameterFilter { $Legacy }
                $null -eq $script:PingOneConnection | Should-BeTrue
            }
        }

        It 'refuses a stored secret that belongs to another client, before any request' {
            InModuleScope TestEnvironment {
                Mock Import-PingOneCredential {
                    [PSCustomObject]@{
                        EnvironmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'
                        ClientId = '11111111-2222-3333-4444-555555555555'
                        ClientSecret = $script:TestSecret
                        Protection = 'DPAPI'
                        Path = 'C:\records\environment.pingone.json'
                    }
                }
                $target = $script:TestTarget

                { Connect-PingOneEnvironment @target -UseStoredSecret } |
                    Should-Throw -ExceptionMessage '*belongs to client 11111111-2222-3333-4444-555555555555*'

                Should-Invoke -CommandName Invoke-PingOneRequest -Times 0 -Exactly
                $null -eq $script:PingOneConnection | Should-BeTrue
            }
        }
    }

    Context 'Parameter Validation' {
        It 'offers -UseSecretStore only with a secret that is given, and -UseStoredCredential as an alias' {
            $command = InModuleScope TestEnvironment { Get-Command -Name Connect-PingOneEnvironment }

            $command.Parameters['UseSecretStore'].ParameterSets.Keys | Should-BeCollection @('Secret')
            $command.Parameters['SaveSecret'].ParameterSets.Keys | Should-BeCollection @('Secret')
            ($command.Parameters['UseStoredSecret'].Aliases -contains 'UseStoredCredential') | Should-BeTrue
            $command.Parameters['VaultPassword'].ParameterType | Should-Be ([System.Security.SecureString])
        }
    }
}
