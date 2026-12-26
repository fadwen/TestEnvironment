#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A credential record outlives the session that wrote it, so it can be missing, damaged, or
    written by another user or machine. Each of those is refused with what to do about it
    rather than a stack trace, and before the record is used. That a good record comes back
    unchanged is proved by the round trips in Export-FreeIPACredential.Tests.ps1.
#>

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
}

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
            'TestRecord', 'WriteRecord'
        )
    }
}


Describe 'Import-FreeIPACredential' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestRecord = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'creds') -ChildPath 'ipa.example.com.freeipa.json'
            $script:WriteRecord = {
                param([string]$Json)
                $null = New-Item -ItemType Directory -Path (Split-Path -Path $script:TestRecord -Parent) -Force
                [System.IO.File]::WriteAllText($script:TestRecord, $Json)
            }
        }
    }

    Context 'Error Handling' {

        It 'explains a record that another user or machine wrote rather than failing opaquely' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $forged = @{ schemaVersion = 1; provider = 'FreeIPA'; baseUrl = 'https://ipa.example.com'; username = 'u'; protection = 'DPAPI'; passwordProtected = '01000000d08c9ddf0115d1118c7a00c04fc297eb0100000000' } | ConvertTo-Json
                & $script:WriteRecord $forged
                { Import-FreeIPACredential -Path $script:TestRecord } | Should-Throw -ExceptionMessage '*could not be decrypted*New-TestServiceApp -Force*'
            }
        }

        It 'refuses a record with a required field missing' {
            InModuleScope TestEnvironment {
                & $script:WriteRecord (@{ baseUrl = 'https://ipa.example.com' } | ConvertTo-Json)
                { Import-FreeIPACredential -Path $script:TestRecord } | Should-Throw -ExceptionMessage "*'username'*"
            }
        }

        It 'names the command to run when there is no record' {
            InModuleScope TestEnvironment {
                { Import-FreeIPACredential -Path (Join-Path -Path $TestDrive -ChildPath 'nowhere.json') } | Should-Throw -ExceptionMessage '*New-TestServiceApp*'
            }
        }
    }
}
