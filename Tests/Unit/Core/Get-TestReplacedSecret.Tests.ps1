#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'OldRecordPath'
    }
}


Describe 'Get-TestReplacedSecret' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        $script:OldRecordPath = Join-Path -Path $TestDrive -ChildPath ('{0}.json' -f [guid]::NewGuid())
        InModuleScope TestEnvironment -Parameters @{ RecordPath = $script:OldRecordPath } {
            param($RecordPath)
            $script:OldRecordPath = $RecordPath
            Mock Get-TestSecretVault {
                [PSCustomObject]@{ Name = $VaultName; ModuleName = 'Microsoft.PowerShell.SecretStore' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'says <Action> for <Case>' -ForEach @(
            @{ Case = 'a new secret in the record itself'; Record = @{}; New = @{}
                Action = 'Remove'
                Consequence = "and remove the secret 'key' of the previous record in vault 'Lab'"
            }
            @{ Case = 'a new secret whose name is not known yet'; Record = @{}; New = @{ VaultName = 'Lab' }
                Action = 'Remove'; Consequence = 'and remove *'
            }
            @{ Case = 'a new secret in the same place'; Record = @{}
                New = @{ VaultName = 'Lab'; SecretName = 'key' }
                Action = 'Overwrite'; Consequence = "and write over the secret 'key' *in vault 'Lab'"
            }
            @{ Case = 'a service that differs in case and the last slash'
                Record = @{ baseUrl = 'https://LAB.example.com/' }; New = @{}
                Action = 'Remove'; Consequence = 'and remove *'
            }
            @{ Case = 'a record of another service'; Record = @{ baseUrl = 'https://other.example.com' }; New = @{}
                Action = 'Leave'; Consequence = "and leave the secret 'key' *no record names any more"
            }
            @{ Case = 'a record that names no service'; Record = @{ baseUrl = '' }; New = @{}
                Action = 'Leave'; Consequence = 'and leave *'
            }
        ) {
            $old = @{ baseUrl = 'https://lab.example.com'; vaultName = 'Lab'; secretName = 'key' }
            foreach ($name in $Record.Keys) { $old[$name] = $Record[$name] }
            [System.IO.File]::WriteAllText($script:OldRecordPath, ($old | ConvertTo-Json))
            $expected = @{ New = $New; Action = $Action; Consequence = $Consequence }
            InModuleScope TestEnvironment -Parameters $expected {
                param($New, $Action, $Consequence)
                $service = @{ ServiceField = 'baseUrl'; ServiceValue = 'https://lab.example.com' }

                $result = @(Get-TestReplacedSecret -Path $script:OldRecordPath @service @New)

                $result | Should-BeCollection -Count 1
                $result[0] | Should-HaveType 'TestReplacedSecret'
                $result[0].VaultName | Should-Be 'Lab'
                $result[0].SecretName | Should-Be 'key'
                $result[0].Action | Should-Be $Action
                $result[0].Consequence | Should-BeLikeString $Consequence
            }
        }

        It 'returns nothing for <Case>' -ForEach @(
            @{ Case = 'no record'; Text = $null }
            @{ Case = 'a file that is not JSON'; Text = 'not json' }
            @{ Case = 'an empty file'; Text = '' }
            @{ Case = 'a record that holds its secret'
                Text = '{"baseUrl":"https://lab.example.com","protection":"DPAPI"}'
            }
            @{ Case = 'a record that names no vault'
                Text = '{"baseUrl":"https://lab.example.com","secretName":"key"}'
            }
        ) {
            if ($null -ne $Text) { [System.IO.File]::WriteAllText($script:OldRecordPath, $Text) }
            InModuleScope TestEnvironment {
                $service = @{ ServiceField = 'baseUrl'; ServiceValue = 'https://lab.example.com' }
                @(Get-TestReplacedSecret -Path $script:OldRecordPath @service) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'ends when the file is there and cannot be read' {
            [System.IO.File]::WriteAllText($script:OldRecordPath, '{}')
            $stream = [System.IO.File]::Open($script:OldRecordPath, 'Open', 'Read', 'None')
            try {
                InModuleScope TestEnvironment {
                    $service = @{ ServiceField = 'baseUrl'; ServiceValue = 'https://lab.example.com' }
                    { Get-TestReplacedSecret -Path $script:OldRecordPath @service } |
                        Should-Throw -ExceptionType ([System.Management.Automation.MethodInvocationException])
                }
            } finally {
                $stream.Dispose()
            }
        }
    }
}
