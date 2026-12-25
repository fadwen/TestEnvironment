#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Where the SecretStore file is looked for. SecretStore fixes the folder and reports it nowhere, so
    a wrong one is not an error: it reads as a store that nobody has set up.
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
            'RuntimePlatform'
        )
    }
}


Describe 'Get-TestSecretStoreFilePath' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'gives the folder SecretStore uses on <Platform>' -ForEach @(
            @{ Platform = 'Windows'; Folder = 'Microsoft/PowerShell/secretmanagement/localstore' }
            @{ Platform = 'Unix'; Folder = '.secretmanagement/localstore' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Platform = $Platform; Folder = $Folder } {
                param($Platform, $Folder)
                $script:RuntimePlatform = $Platform
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = $script:RuntimePlatform } }
                $root = if ($Platform -eq 'Windows') {
                    [System.Environment]::GetFolderPath('LocalApplicationData')
                } else {
                    $HOME
                }

                $path = Get-TestSecretStoreFilePath

                $path.Replace('\', '/') | Should-Be "$($root.Replace('\', '/'))/$Folder/storefile"
            }
        }
    }
}
