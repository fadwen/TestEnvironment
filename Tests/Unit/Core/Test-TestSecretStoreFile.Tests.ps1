#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Where the SecretStore file is looked for. The folder is the real one of the user who runs the
    tests, so only the path is asserted, from the verbose line, and never whether it exists.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Test-TestSecretStoreFile' -Tag 'Unit', 'Private', 'Safety' {

    It 'looks in the folder SecretStore uses on <Platform>' -ForEach @(
        @{ Platform = 'Windows'; Folder = 'Microsoft/PowerShell/secretmanagement/localstore' }
        @{ Platform = 'Unix'; Folder = '.secretmanagement/localstore' }
    ) {
        InModuleScope TestEnvironment -Parameters @{ Platform = $Platform; Folder = $Folder } {
            param($Platform, $Folder)
            $script:RuntimePlatform = $Platform
            Mock Get-TestRuntime { [PSCustomObject]@{ Platform = $script:RuntimePlatform } }

            $output = @(Test-TestSecretStoreFile -Verbose 4>&1)

            $answer = @($output | Where-Object { $_ -is [bool] })
            $answer | Should-BeCollection -Count 1
            $lines = @($output | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] })
            $lines | Should-BeCollection -Count 1
            $lines[0].Message.Replace('\', '/') | Should-BeLikeString "*/$Folder/storefile'"
        }
    }
}
