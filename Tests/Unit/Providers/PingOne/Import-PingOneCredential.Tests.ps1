#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Reading the worker credential record. PingOne once wrote its own file, the protected secret
    and nothing else, with no restriction on the file, no check that the secret was protected and
    no vault. The record goes through the shared reader like every other provider's, and the older
    file is still read. Export-PingOneCredential.Tests.ps1 covers what is written. The records are
    written for real, into TestDrive.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Folder', 'RecordPath', 'TestClientId', 'TestEnvironmentId', 'TestLegacyPath'
        )
    }
}

Describe 'Import-PingOneCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:TestEnvironmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'
            $script:TestClientId = 'bb016fd3-0157-40ac-8ca3-74eda168d0d9'
            $script:Folder = Join-Path -Path $TestDrive -ChildPath ([Guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $script:Folder -ItemType Directory
            $script:RecordPath = Join-Path -Path $script:Folder -ChildPath "$script:TestEnvironmentId.pingone.json"
            $script:TestLegacyPath = Join-Path -Path $script:Folder -ChildPath "$script:TestEnvironmentId.pingone.secret"
        }
    }

    Context 'Core Functionality' {

        It 'reads back what Export-PingOneCredential wrote, with the secret as a SecureString' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'example-worker-value'
                $exportArgs = @{
                    Path = $script:RecordPath
                    EnvironmentId = $script:TestEnvironmentId
                    ClientId = $script:TestClientId
                    ClientSecret = $secret
                    Confirm = $false
                    WarningAction = 'SilentlyContinue'
                }
                $written = Export-PingOneCredential @exportArgs

                $read = Import-PingOneCredential -Path $script:RecordPath -WarningAction SilentlyContinue

                $written.Path | Should-Be $script:RecordPath
                $read | Should-HaveType 'PingOneCredential'
                $read.EnvironmentId | Should-Be $script:TestEnvironmentId
                $read.ClientId | Should-Be $script:TestClientId
                $read.ClientSecret | Should-HaveType ([System.Security.SecureString])
                ConvertFrom-TestSecureString -SecureString $read.ClientSecret | Should-Be 'example-worker-value'
                $read.Protection | Should-Be $written.Protection
                $read.Path | Should-Be $script:RecordPath
            }
        }

        It 'reads the older secret file when there is no record, and leaves it as it was' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'older-worker-value'
                $protected = ConvertFrom-SecureString -SecureString $secret
                [System.IO.File]::WriteAllText($script:TestLegacyPath, $protected + "`r`n")
                $before = [System.IO.File]::ReadAllBytes($script:TestLegacyPath)

                $importArgs = @{
                    Path = $script:RecordPath
                    LegacyPath = $script:TestLegacyPath
                    WarningVariable = 'legacyWarning'
                    WarningAction = 'SilentlyContinue'
                }
                $read = Import-PingOneCredential @importArgs

                @($legacyWarning) | Should-BeCollection -Count 1
                [string]$legacyWarning[0] | Should-BeLikeString '*-ClientSecret and -SaveSecret*'
                $read | Should-HaveType 'PingOneCredential'
                ConvertFrom-TestSecureString -SecureString $read.ClientSecret | Should-Be 'older-worker-value'
                $read.Protection | Should-Be 'Legacy'
                $read.ClientId | Should-Be ''
                $read.Path | Should-Be $script:TestLegacyPath
                Test-Path -LiteralPath $script:RecordPath | Should-BeFalse
                $after = [System.IO.File]::ReadAllBytes($script:TestLegacyPath)
                [System.Convert]::ToBase64String($after) | Should-Be ([System.Convert]::ToBase64String($before))
            }
        }

        It 'prefers the record to the older file when both are there' {
            InModuleScope TestEnvironment {
                $older = ConvertTo-TestSecureString -PlainText 'older-worker-value'
                [System.IO.File]::WriteAllText($script:TestLegacyPath, (ConvertFrom-SecureString -SecureString $older))
                $exportArgs = @{
                    Path = $script:RecordPath
                    EnvironmentId = $script:TestEnvironmentId
                    ClientId = $script:TestClientId
                    ClientSecret = ConvertTo-TestSecureString -PlainText 'newer-worker-value'
                    Confirm = $false
                    WarningAction = 'SilentlyContinue'
                }
                $null = Export-PingOneCredential @exportArgs

                $importArgs = @{
                    Path = $script:RecordPath
                    LegacyPath = $script:TestLegacyPath
                    WarningAction = 'SilentlyContinue'
                }
                $read = Import-PingOneCredential @importArgs

                ConvertFrom-TestSecureString -SecureString $read.ClientSecret | Should-Be 'newer-worker-value'
                $read.ClientId | Should-Be $script:TestClientId
            }
        }
    }

    Context 'Error Handling' {

        It 'says how to store a secret when there is neither a record nor an older file' {
            InModuleScope TestEnvironment {
                { Import-PingOneCredential -Path $script:RecordPath -LegacyPath $script:TestLegacyPath } |
                    Should-Throw -ExceptionMessage '*No credential record at*-ClientSecret and -SaveSecret*'
            }
        }

        It 'says the older file could not be read when it does not hold a protected secret' {
            InModuleScope TestEnvironment {
                [System.IO.File]::WriteAllText($script:TestLegacyPath, 'not a protected secret')

                Mock Write-Warning { }

                { Import-PingOneCredential -Path $script:RecordPath -LegacyPath $script:TestLegacyPath } |
                    Should-Throw -ExceptionMessage '*could not be read*-ClientSecret and -SaveSecret*'

                # Nothing was read, so nothing says it was.
                Should-Invoke -CommandName Write-Warning -Times 0 -Exactly
            }
        }
    }
}
