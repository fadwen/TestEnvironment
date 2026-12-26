#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $unitRoot = Split-Path -Path $unitRoot -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-EntraStoredCredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        $script:RecordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
    }

    Context 'Core Functionality' {

        It 'takes the key from the certificate store on Windows' {
            [System.IO.File]::WriteAllText($script:RecordPath,
                '{"clientId":"c1","displayName":"Lab","certificateThumbprint":"AB12"}')
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:RecordPath } {
                param($RecordPath)
                $path = $RecordPath
                Mock Get-TestCredentialPath { $path }
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
                Mock Get-TestCertificate { 'the certificate' }

                $stored = Get-EntraStoredCredential -TenantId 'tenant1'

                $stored.ClientId | Should-Be 'c1'
                $stored.KeyProtection | Should-Be 'CertificateStore'
                Should-Invoke Get-TestCertificate -Times 1 -Exactly -ExclusiveFilter { $Thumbprint -eq 'AB12' }
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the command that replaces the key on <Platform> when <Case>' -ForEach @(
            @{ Platform = 'Linux'; Case = 'the record says it is in the certificate store'
                Text = '{"clientId":"c1","certificateThumbprint":"AB12","keyProtection":"CertificateStore"}'
            }
            @{ Platform = 'macOS'; Case = 'the record is from before the vault existed'
                Text = '{"clientId":"c1","certificateThumbprint":"AB12"}'
            }
        ) {
            [System.IO.File]::WriteAllText($script:RecordPath, $Text)
            InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:RecordPath; Platform = $Platform } {
                param($RecordPath, $Platform)
                $runtime = [PSCustomObject]@{ Platform = $Platform }
                $path = $RecordPath
                Mock Get-TestCredentialPath { $path }
                Mock Get-TestRuntime { $runtime }
                Mock Get-TestCertificate { }

                { Get-EntraStoredCredential -TenantId 'tenant1' } |
                    Should-Throw -ExceptionMessage "*on $Platform. *New-TestServiceApp -Force -UseSecretStore*"

                Should-Invoke Get-TestCertificate -Times 0 -Exactly
            }
        }
    }
}
