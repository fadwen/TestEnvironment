#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Invoke-OktaDeactivation' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'deactivates an object <Case>' -ForEach @(
            @{ Case = 'that is active'; Item = [PSCustomObject]@{ id = 'x1'; status = 'ACTIVE' } }
            @{ Case = 'in another state'; Item = [PSCustomObject]@{ id = 'x1'; status = 'INVALID' } }
            @{ Case = 'that is listed without a status'; Item = [PSCustomObject]@{ id = 'x1' } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Item = $Item } {
                param($Item)
                Mock Invoke-OktaRequest { [PSCustomObject]@{ id = 'noise' } }

                $answer = @(Invoke-OktaDeactivation -Path '/api/v1/zones/x1' -InputObject $Item)

                $answer | Should-BeCollection -Count 1
                $answer[0] | Should-HaveType 'OktaDeactivation'
                $answer[0].Deactivated | Should-BeTrue
                $answer[0].Refusal | Should-Be ''
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ExclusiveFilter {
                    $Method -eq 'POST' -and $Path -eq '/api/v1/zones/x1/lifecycle/deactivate'
                }
            }
        }

        It 'sends nothing for an object that is inactive' {
            InModuleScope TestEnvironment {
                Mock Invoke-OktaRequest { }

                $item = [PSCustomObject]@{ id = 'x1'; status = 'INACTIVE' }
                $answer = Invoke-OktaDeactivation -Path '/api/v1/zones/x1' -InputObject $item

                $answer.Deactivated | Should-BeFalse
                $answer.Refusal | Should-Be ''
                Should-NotInvoke Invoke-OktaRequest
            }
        }
    }

    Context 'Error Handling' {

        It 'answers with the refusal and writes no error, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-OktaRequest { throw 'Okta POST failed with HTTP 403' }

                $item = [PSCustomObject]@{ id = 'x1'; status = 'ACTIVE' }
                $callArgs = @{ Path = '/api/v1/zones/x1'; InputObject = $item; ErrorAction = $Preference }
                $output = @(Invoke-OktaDeactivation @callArgs 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Deactivated | Should-BeFalse
                $output[0].Refusal | Should-Be 'Okta POST failed with HTTP 403'
            }
        }
    }
}
