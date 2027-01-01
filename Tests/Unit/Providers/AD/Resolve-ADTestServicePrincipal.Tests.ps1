#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The service account step writes these names and the verification compares them, so a template that
    came out wrong would be wrong in both and pass. These hold the names themselves.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Resolve-ADTestServicePrincipal' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {
        It 'gives <Count> name(s) for <Case>' -ForEach @(
            @{ Case = 'an empty column'; Template = ''; Names = @(); Count = 0 }
            @{
                Case = 'one template'; Template = 'MSSQLSvc/{prefix}sql.{zone}:1433'
                Names = @('MSSQLSvc/zz-test-sql.zz-test-lab.contoso.com:1433'); Count = 1
            }
            @{
                Case = 'two templates and an empty one'; Template = 'http/{prefix}web.{zone};;http/Fixed'
                Names = @('http/zz-test-web.zz-test-lab.contoso.com', 'http/Fixed'); Count = 2
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Template = $Template; Names = $Names } {
                param($Template, $Names)
                $spnArgs = @{ Prefix = 'ZZ-TEST-'; ZoneName = 'zz-test-lab.contoso.com' }

                $resolved = @(Resolve-ADTestServicePrincipal -Template $Template @spnArgs)

                $resolved | Should-BeCollection $Names
            }
        }
    }
}
