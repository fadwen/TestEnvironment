#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OktaRefusalMessage' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'gives the message for an object that <Case>' -ForEach @(
            @{ Case = 'this run deactivated'; Deactivation = @{ Deactivated = $true; Refusal = '' }
                Expected = 'Okta said no. It was deactivated before that and is inactive now.'
            }
            @{ Case = 'could not be deactivated'; Deactivation = @{ Deactivated = $false; Refusal = 'HTTP 403.' }
                Expected = 'Okta said no. It could not be deactivated before that: HTTP 403.'
            }
            @{ Case = 'was inactive before'; Deactivation = @{ Deactivated = $false; Refusal = '' }
                Expected = 'Okta said no. '
            }
            @{ Case = 'was not there to deactivate'; Deactivation = $null; Expected = 'Okta said no. ' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Deactivation = $Deactivation; Expected = $Expected } {
                param($Deactivation, $Expected)
                $answer = if ($Deactivation) { [PSCustomObject]$Deactivation }
                $recordArgs = @{ ErrorId = 'Refused'; Category = 'InvalidOperation' }
                $record = New-TestErrorRecord -Message 'Okta said no. ' @recordArgs

                Get-OktaRefusalMessage -ErrorRecord $record -Deactivation $answer | Should-Be $Expected
            }
        }
    }
}
