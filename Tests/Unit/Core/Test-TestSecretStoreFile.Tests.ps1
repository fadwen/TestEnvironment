#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Whether the SecretStore file of a user exists. The path is replaced with one in $TestDrive, so
    both answers are tested and neither depends on the store of the user who runs the tests.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'StoreFile'
        )
    }
}


Describe 'Test-TestSecretStoreFile' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Folder = $TestDrive } {
            param($Folder)
            $script:StoreFile = Join-Path -Path $Folder -ChildPath 'storefile'
            Mock Get-TestSecretStoreFilePath { $script:StoreFile }
        }
    }

    Context 'Core Functionality' {

        It 'answers <Expected> when the file <State>' -ForEach @(
            @{ State = 'exists'; Expected = $true }
            @{ State = 'does not exist'; Expected = $false }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Expected = $Expected } {
                param($Expected)
                if ($Expected) {
                    Set-Content -LiteralPath $script:StoreFile -Value 'x' -Encoding ascii
                } elseif (Test-Path -LiteralPath $script:StoreFile) {
                    Remove-Item -LiteralPath $script:StoreFile
                }

                $answer = @(Test-TestSecretStoreFile)

                $answer | Should-BeCollection -Count 1
                $answer[0] | Should-Be $Expected
            }
        }
    }
}
