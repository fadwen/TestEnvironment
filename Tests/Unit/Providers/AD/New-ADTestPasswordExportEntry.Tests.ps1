#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-ADTestPasswordExportEntry' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'builds one ADTestPasswordExportEntry holding the password as a SecureString' {
            InModuleScope TestEnvironment {
                $password = [System.Security.SecureString]::new()
                $password.AppendChar('x')
                $created = [datetime]'2026-12-10'

                $entryArgs = @{ ServiceAccountName = 'svc-app1'; Password = $password; CreatedDate = $created }
                $entry = New-ADTestPasswordExportEntry @entryArgs

                $entry | Should-HaveType 'ADTestPasswordExportEntry'
                $entry.ServiceAccountName | Should-Be 'svc-app1'
                $entry.CreatedDate | Should-Be $created
                Should-HaveType -Actual $entry.Password -Expected ([System.Security.SecureString])
            }
        }

        It 'adds the optional properties only when they are given' {
            InModuleScope TestEnvironment {
                $password = [System.Security.SecureString]::new()
                $password.AppendChar('x')

                $entryArgs = @{ ServiceAccountName = 'svc-db1'; Password = $password; Department = 'IT' }
                $entry = New-ADTestPasswordExportEntry @entryArgs

                $entry.Department | Should-Be 'IT'
                $entry.PSObject.Properties['Description'] | Should-BeNull
                $entry.PSObject.Properties['ExpirationDate'] | Should-BeNull
            }
        }
    }
}
