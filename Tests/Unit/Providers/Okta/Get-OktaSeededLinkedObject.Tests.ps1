#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OktaSeededLinkedObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Invoke-OktaRequest {
                # The seed's own, one whose description was edited, one under the bare name that an
                # earlier release used, the same name in another case, and one of the org's own.
                $rows = @(
                    @{ Primary = 'zztestLabMentor'; Associated = 'zztestLabMentee'; Mark = ' [ZZ-TEST-seed]' }
                    @{ Primary = 'zztestLabMentor'; Associated = 'zztestEdited'; Mark = '' }
                    @{ Primary = 'labMentor'; Associated = 'labMentee'; Mark = '' }
                    @{ Primary = 'LabMentor'; Associated = 'LabMentee'; Mark = '' }
                    @{ Primary = 'manager'; Associated = 'subordinate'; Mark = '' }
                )
                foreach ($row in $rows) {
                    [PSCustomObject]@{
                        primary = @{ name = $row.Primary; description = "One$($row.Mark)" }
                        associated = @{ name = $row.Associated; description = "Other$($row.Mark)" }
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'emits the definition that is proved, and warns about the others with a seeded name when asked' {
            InModuleScope TestEnvironment {
                $connection = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }

                $notAsked = @(Get-OktaSeededLinkedObject -Connection $connection 3>&1)
                $asked = @(Get-OktaSeededLinkedObject -Connection $connection -WarnUnproven 3>&1)

                $notAsked | Should-BeCollection -Count 1
                $notAsked[0].associated.name | Should-Be 'zztestLabMentee'
                $warnings = @($asked | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $asked | Should-BeCollection -Count 3
                $warnings | Should-BeCollection -Count 2
                $warnings[0].Message | Should-BeLikeString "The linked object 'zztestLabMentor'*left alone*"
                $warnings[1].Message | Should-BeLikeString "The linked object 'labMentor'*left alone*"
            }
        }
    }
}
