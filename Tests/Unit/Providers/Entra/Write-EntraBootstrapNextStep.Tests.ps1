#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The banner after an interactive sign-in is where a person reads what to run next. Pinned:
    that it prints the commands of the state it is given, under the names the module exports,
    and the reason when the tenant could not be read. The lines are read from the information
    stream itself, with -InformationVariable and the output silenced, so this is also where the
    stream a person's console shows is checked end to end.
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



Describe 'Write-EntraBootstrapNextStep' -Tag 'Unit' {

    Context 'Core Functionality' {

        It 'prints every command the state carries, using the exported dispatcher names' {
            InModuleScope TestEnvironment {
                $state = [PSCustomObject]@{
                    PSTypeName = 'EntraBootstrapState'; Scenario = 'ReadyToConnect'; TenantName = 'Contoso'
                    Applications = @([PSCustomObject]@{ DisplayName = 'ZZ-TEST-ServiceApp'; ClientId = 'client-1' })
                    RecordClientId = 'client-1'; RecordExists = $true; KeyProtection = 'SecretStore'; CheckError = $null
                    Commands = @('Connect-TestEnvironment -Provider Entra -TenantId t -UseSecretStore', 'Get-TestServiceApp -TestCredential')
                }

                $records = $null
                Write-EntraBootstrapNextStep -State $state -InformationAction SilentlyContinue -InformationVariable records

                @($records).Count | Should-BeGreaterThan 3
                $joined = @($records | ForEach-Object { "$($_.MessageData)" }) -join "`n"
                $joined | Should-MatchString 'ZZ-TEST-ServiceApp'
                $joined | Should-MatchString 'Connect-TestEnvironment -Provider Entra -TenantId t -UseSecretStore'
                $joined | Should-MatchString 'Get-TestServiceApp -TestCredential'
                $joined | Should-NotMatchString 'Connect-EntraEnvironment'
            }
        }

        It 'says why the credential of an app cannot be used when <Case>' -ForEach @(
            @{ Case = 'its key is in a store that is not read'; Exists = $true; SameApp = $true
                Expected = '*its key is in the certificate store, which the module reads on Windows only.*'
            }
            @{ Case = 'the record names another app'; Exists = $true; SameApp = $false
                Expected = '*the record on this machine names a different application (client-9).*'
            }
            @{ Case = 'there is no record'; Exists = $false; SameApp = $false
                Expected = '*this machine holds no credential record for it.*'
            }
        ) {
            $case = @{ Exists = $Exists; SameApp = $SameApp; Expected = $Expected }
            InModuleScope TestEnvironment -Parameters $case {
                param($Exists, $SameApp, $Expected)
                $state = [PSCustomObject]@{
                    PSTypeName = 'EntraBootstrapState'; Scenario = 'AppWithoutCredential'; TenantName = 'Contoso'
                    Applications = @(
                        [PSCustomObject]@{ DisplayName = 'ZZ-TEST-ServiceApp'; ClientId = 'client-1' }
                    )
                    RecordClientId = 'client-9'; RecordExists = $Exists; RecordMatchesApp = $SameApp
                    KeyProtection = $null; CheckError = $null; Commands = @('New-TestServiceApp -Force')
                }

                $records = $null
                $writeArgs = @{ InformationAction = 'SilentlyContinue'; InformationVariable = 'records' }
                Write-EntraBootstrapNextStep -State $state @writeArgs

                (@($records | ForEach-Object { "$($_.MessageData)" }) -join "`n") | Should-BeLikeString $Expected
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

                $records = $null
                Write-EntraBootstrapNextStep -State $state -InformationAction SilentlyContinue -InformationVariable records

                (@($records | ForEach-Object { "$($_.MessageData)" }) -join "`n") | Should-MatchString 'HTTP 403'
            }
        }
    }
}
