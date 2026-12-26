#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Writing the worker credential record. It goes through the shared record writer like every
    other provider's, so it names the environment and the client and never holds the secret as
    text. Import-PingOneCredential.Tests.ps1 covers reading one back. The records are written for
    real, into TestDrive.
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
            'Folder', 'RecordPath', 'TestClientId', 'TestEnvironmentId'
        )
    }
}

Describe 'Export-PingOneCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        Set-TestStandInEncryption
        InModuleScope TestEnvironment {
            $script:TestEnvironmentId = '0e2469df-9492-43bf-b8d6-8b9023795e55'
            $script:TestClientId = 'bb016fd3-0157-40ac-8ca3-74eda168d0d9'
            $script:Folder = Join-Path -Path $TestDrive -ChildPath ([Guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $script:Folder -ItemType Directory
            $script:RecordPath = Join-Path -Path $script:Folder -ChildPath "$script:TestEnvironmentId.pingone.json"
        }
    }

    Context 'Core Functionality' {

        It 'writes a record that names the environment and the client and does not hold the secret as text' {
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
                $written | Should-HaveType 'TestCredentialRecordFile'

                $bytes = [System.IO.File]::ReadAllBytes($script:RecordPath)
                $text = [System.Text.Encoding]::UTF8.GetString($bytes)
                $record = $text | ConvertFrom-Json

                # No byte order mark: the shared writer writes none on either edition.
                $bytes[0] | Should-Be ([byte][char]'{')
                $record.schemaVersion | Should-Be 1
                $record.environmentId | Should-Be $script:TestEnvironmentId
                $record.clientId | Should-Be $script:TestClientId
                if ($written.Protection -ne 'None') {
                    $text.Contains('example-worker-value') | Should-BeFalse
                }
            }
        }

        It 'writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'example-worker-value'
                $exportArgs = @{
                    Path = $script:RecordPath
                    EnvironmentId = $script:TestEnvironmentId
                    ClientId = $script:TestClientId
                    ClientSecret = $secret
                    WhatIf = $true
                }
                $written = Export-PingOneCredential @exportArgs

                $null -eq $written | Should-BeTrue
                Test-Path -LiteralPath $script:RecordPath | Should-BeFalse
            }
        }
    }
}
