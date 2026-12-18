#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The banner after an interactive sign-in is where a person reads what to run next. Pinned:
    that it prints the commands of the state it is given, under the names the module exports,
    and the reason when the tenant could not be read.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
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
            'HostLines'
        )
    }
}


Describe 'Write-EntraBootstrapNextStep' -Tag 'Unit' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:HostLines = [System.Collections.Generic.List[string]]::new()
            Mock Write-Host { $script:HostLines.Add([string]$Object) }
        }
    }

    Context 'Core Functionality' {

        It 'prints every command the state carries, using the exported dispatcher names' {
            InModuleScope TestEnvironment {
                $state = [PSCustomObject]@{
                    PSTypeName = 'EntraBootstrapState'; Scenario = 'ReadyToConnect'; TenantName = 'Contoso'
                    Applications = @([PSCustomObject]@{ DisplayName = 'ZZ-TEST-ServiceApp'; ClientId = 'client-1' })
                    RecordClientId = 'client-1'; RecordExists = $true; KeyProtection = 'SecretStore'; CheckError = $null
                    Commands = @('Connect-TestEnvironment -Provider Entra -TenantId t -UseSecretStore', 'Get-TestServiceApp -TestCredential')
                }

                Write-EntraBootstrapNextStep -State $state

                $joined = $script:HostLines -join "`n"
                $joined | Should-MatchString 'ZZ-TEST-ServiceApp'
                $joined | Should-MatchString 'Connect-TestEnvironment -Provider Entra -TenantId t -UseSecretStore'
                $joined | Should-MatchString 'Get-TestServiceApp -TestCredential'
                $joined | Should-NotMatchString 'Connect-EntraEnvironment'
            }
        }

        It 'explains the reason when the tenant could not be read' {
            InModuleScope TestEnvironment {
                $state = [PSCustomObject]@{
                    PSTypeName = 'EntraBootstrapState'; Scenario = 'Unknown'; TenantName = 'Contoso'
                    Applications = @(); RecordClientId = $null; RecordExists = $false; KeyProtection = $null
                    CheckError = 'HTTP 403: accessDenied'
                    Commands = @('New-TestServiceApp', 'New-TestServiceApp -Force')
                }

                Write-EntraBootstrapNextStep -State $state

                ($script:HostLines -join "`n") | Should-MatchString 'HTTP 403'
            }
        }
    }
}
