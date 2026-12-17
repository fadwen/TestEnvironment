#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Graph creates a device and sets its owner only for a signed-in person. The service app is
    refused whatever it is granted, so the device step has to find a delegated connection or
    skip, and an unknown answer has to attempt the step rather than skip it.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Get-EntraDeviceWriteConnection' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'returns <Returned> for <Case>' -ForEach @(
            @{ Case = 'a person signed in with Directory.AccessAsUser.All'; AuthMode = 'DeviceCode'; Roles = @('Directory.AccessAsUser.All', 'openid'); Session = $false; Returned = 'the connection' }
            @{ Case = 'a person whose scopes could not be read'; AuthMode = 'DeviceCode'; Roles = @(); Session = $false; Returned = 'the connection' }
            @{ Case = 'a person signed in without Directory.AccessAsUser.All'; AuthMode = 'DeviceCode'; Roles = @('Directory.Read.All'); Session = $false; Returned = 'nothing' }
            @{ Case = 'the service app with a device session'; AuthMode = 'Certificate'; Roles = @('Device.ReadWrite.All'); Session = $true; Returned = 'the session' }
            @{ Case = 'the service app alone, whatever it holds'; AuthMode = 'Certificate'; Roles = @('Device.ReadWrite.All'); Session = $false; Returned = 'nothing' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ AuthMode = $AuthMode; Roles = $Roles; Session = $Session; Returned = $Returned } {
                param($AuthMode, $Roles, $Session, $Returned)
                $deviceSession = $null
                if ($Session) { $deviceSession = @{ AuthMode = 'DeviceCode'; Name = 'session' } }
                $connection = @{ AuthMode = $AuthMode; TokenRoles = $Roles; DeviceSession = $deviceSession; Name = 'connection' }

                $result = Get-EntraDeviceWriteConnection -Connection $connection

                switch ($Returned) {
                    'the connection' { $result.Name | Should-Be 'connection' }
                    'the session' { $result.Name | Should-Be 'session' }
                    'nothing' { $result | Should-BeNull }
                }
            }
        }

        It 'reads the module connection when none is given' {
            InModuleScope TestEnvironment {
                Mock Get-EntraConnection { @{ AuthMode = 'Certificate'; DeviceSession = @{ Name = 'session' } } }

                (Get-EntraDeviceWriteConnection).Name | Should-Be 'session'
                Should-Invoke -CommandName Get-EntraConnection -Times 1 -Exactly
            }
        }
    }
}
