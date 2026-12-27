#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Where a secret goes on Linux and macOS, on the platform itself. Every other test of the refusal
    tells the module that it is on Linux, so on a Windows runner nothing showed that the module finds
    that out by itself, that the vault works there, or that the files it writes are restricted.

    A secret outside a vault is refused before anything is written. With -UseSecretStore it goes into
    a real SecretStore, and the record holds the way to it. SecretStore keeps one store for a user, so
    the second test runs in a process of its own whose home folder is in TestDrive.
#>

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
    $script:OffWindows = -not (Test-TestWindowsHost)
    # The generated stubs have the names of these modules and no manifest.
    $script:HasSecretStore = @(
        foreach ($name in 'Microsoft.PowerShell.SecretManagement', 'Microsoft.PowerShell.SecretStore') {
            Get-Module -Name $name -ListAvailable |
                Where-Object { $_.Path -like '*.psd1' } |
                Select-Object -First 1
        }
    ).Count -eq 2
}

BeforeAll {
    $script:ModuleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../..')).Path
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Saving a secret off Windows' -Tag 'Unit', 'Private', 'Safety' -Skip:(-not $script:OffWindows) {

    Context 'Error Handling' {

        It 'refuses a record without a vault, and leaves no file and no folder behind' {
            $folder = Join-Path -Path $TestDrive -ChildPath 'refused'
            InModuleScope TestEnvironment -Parameters @{ Folder = $folder } {
                param($Folder)
                $exportArgs = @{
                    Path = Join-Path -Path $Folder -ChildPath 'record.json'
                    Record = @{ baseUrl = 'https://lab.example.com' }
                    ServiceField = 'baseUrl'
                    Secret = ConvertTo-TestSecureString -PlainText 'example-value'
                    SecretField = 'token'
                    SecretName = 'example'
                    Confirm = $false
                }

                $expected = @{
                    FullyQualifiedErrorId = 'TestSecretNotEncryptable,*'
                    ExceptionMessage = '*-UseSecretStore*'
                }
                { Export-TestCredentialRecord @exportArgs } | Should-Throw @expected
            }

            Test-Path -LiteralPath $folder | Should-BeFalse
        }
    }

    Context 'Core Functionality' {

        It 'keeps the secret in a real vault and the record for its owner' -Skip:(-not $script:HasSecretStore) {
            $homePath = Join-Path -Path $TestDrive -ChildPath 'home'
            $null = New-Item -Path $homePath -ItemType Directory
            $recordPath = Join-Path -Path $homePath -ChildPath 'records/record.json'
            $saved = @{ HOME = $env:HOME; PSModulePath = $env:PSModulePath }
            try {
                $env:HOME = $homePath
                # Without the stubs, whose empty commands would answer for a module that is missing.
                $env:PSModulePath = @($env:PSModulePath -split [System.IO.Path]::PathSeparator |
                        Where-Object { $_ -notlike '*Stubs' }) -join [System.IO.Path]::PathSeparator
                $answer = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command {
                        $ErrorActionPreference = 'Stop'
                        & (Import-Module -Name $args[0] -PassThru) {
                            param($Path)
                            $exportArgs = @{
                                Path = $Path
                                Record = @{ baseUrl = 'https://lab.example.com' }
                                ServiceField = 'baseUrl'
                                Secret = ConvertTo-TestSecureString -PlainText 'example-value'
                                SecretField = 'token'
                                SecretName = 'example'
                                UseSecretStore = $true
                                VaultName = 'LabVault'
                                Confirm = $false
                            }
                            $file = Export-TestCredentialRecord @exportArgs
                            $importArgs = @{
                                Path = $Path
                                SecretField = 'token'
                                MissingRecordMessage = 'none'
                                RewriteHint = 'none'
                            }
                            $file.Protection
                            (Import-TestCredentialRecord @importArgs).Secret
                            [string](Get-Item -LiteralPath $Path).UnixFileMode
                            [string](Get-Item -LiteralPath (Split-Path -Path $Path -Parent)).UnixFileMode
                        } $args[1]
                    } -args (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'), $recordPath)
            } finally {
                foreach ($name in $saved.Keys) { Set-Item -LiteralPath "env:$name" -Value $saved[$name] }
            }

            $LASTEXITCODE | Should-Be 0
            $answer | Should-BeCollection @(
                'SecretStore', 'example-value', 'UserWrite, UserRead', 'UserExecute, UserWrite, UserRead')
            $record = [System.IO.File]::ReadAllText($recordPath)
            $record.Contains('example-value') | Should-BeFalse
            ($record | ConvertFrom-Json).vaultName | Should-Be 'LabVault'
        }
    }
}
