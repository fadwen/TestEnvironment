#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # SecretManagement is absent on the CI runner, which leaves Pester with no command to mock.
    # See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-ADTestPasswordFromVault' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The command checks that SecretManagement is installed and imports it. Neither may
            # depend on what the machine running the tests has.
            Mock Get-Module -ParameterFilter { $ListAvailable } -MockWith {
                [PSCustomObject]@{ Name = 'Microsoft.PowerShell.SecretManagement' }
            }
            Mock Import-Module { }
            Mock Get-SecretInfo { }
            Mock Get-Secret { }
        }
    }

    Context 'Error Handling' {

        It 'names the commands that fill the vault when the vault is missing' {
            InModuleScope TestEnvironment {
                Mock Get-SecretVault { }

                $failure = { Get-ADTestPasswordFromVault -ServiceAccountName 'svc-app1' -VaultName 'Lab' } |
                    Should-Throw -ExceptionMessage "*SecretStore vault 'Lab' not found*"

                $message = $failure.Exception.Message
                $message | Should-BeLikeString '*New-ADTestServiceAccount -UseSecretStore*'
                $message | Should-BeLikeString '*New-TestEnvironment -Provider AD -UseSecretStore*'
                # A private function that writes the plain-text file and never touches a vault.
                $message | Should-NotBeLikeString '*Export-ADTestPasswordDocumentation*'
                Should-Invoke Get-SecretInfo -Times 0 -Exactly
                Should-Invoke Get-Secret -Times 0 -Exactly
            }
        }

        It 'names only commands the module exports' {
            # Read here and not in the module, where Get-Module is mocked.
            $exported = @((Get-Module TestEnvironment).ExportedFunctions.Keys)

            InModuleScope TestEnvironment -Parameters @{ Exported = $exported } {
                param($Exported)

                Mock Get-SecretVault { }

                $failure = { Get-ADTestPasswordFromVault -ListSecrets -VaultName 'Lab' } | Should-Throw

                $named = @([regex]::Matches($failure.Exception.Message, '\b[A-Z][a-z]+-[A-Za-z]+\b') |
                        ForEach-Object { $_.Value })
                $named | Should-BeCollection -Count 2
                $notExported = foreach ($name in $named) {
                    if ($name -notin $Exported) { $name }
                }
                @($notExported) -join ', ' | Should-Be ''
            }
        }
    }
}
