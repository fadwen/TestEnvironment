#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A linked-object definition is deleted with every link made with it, on every user, so the
    proof that one is the seed's decides whether teardown may take real people's links. Each half
    of the proof is pinned on its own.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Test-OktaSeededLinkedObject' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'returns <Expected> for a definition that <Case>' -ForEach @(
            @{ Case = 'has the prefix and the marker on both halves'; Expected = $true
                Primary = 'zztestLabMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'zztestLabMentee'; AssociatedText = 'Mentee [ZZ-TEST-seed]'
            }
            @{ Case = 'has the bare name the seed data uses'; Expected = $false
                Primary = 'labMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'labMentee'; AssociatedText = 'Mentee [ZZ-TEST-seed]'
            }
            @{ Case = 'has the prefix and no marker'; Expected = $false
                Primary = 'zztestLabMentor'; PrimaryText = 'Mentor'
                Associated = 'zztestLabMentee'; AssociatedText = 'Mentee'
            }
            @{ Case = 'has the marker on the primary half only'; Expected = $false
                Primary = 'zztestLabMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'zztestLabMentee'; AssociatedText = 'Mentee'
            }
            @{ Case = 'has the marker in the middle of a description'; Expected = $false
                Primary = 'zztestLabMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'zztestLabMentee'; AssociatedText = 'Mentee [ZZ-TEST-seed], as in the lab'
            }
            @{ Case = 'has the prefix further on in a name'; Expected = $false
                Primary = 'notzztestLabMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'zztestLabMentee'; AssociatedText = 'Mentee [ZZ-TEST-seed]'
            }
            @{ Case = 'has an unprefixed associated half'; Expected = $false
                Primary = 'zztestLabMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'mentee'; AssociatedText = 'Mentee [ZZ-TEST-seed]'
            }
            @{ Case = 'has the prefix in another letter case'; Expected = $false
                Primary = 'ZZTESTLabMentor'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'ZZTESTLabMentee'; AssociatedText = 'Mentee [ZZ-TEST-seed]'
            }
            @{ Case = 'is the prefix and nothing else'; Expected = $false
                Primary = 'zztest'; PrimaryText = 'Mentor [ZZ-TEST-seed]'
                Associated = 'zztestLabMentee'; AssociatedText = 'Mentee [ZZ-TEST-seed]'
            }
        ) {
            $parameters = @{
                Primary = $Primary; PrimaryText = $PrimaryText
                Associated = $Associated; AssociatedText = $AssociatedText
            }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Primary, $PrimaryText, $Associated, $AssociatedText)
                $definition = [PSCustomObject]@{
                    primary = [PSCustomObject]@{ name = $Primary; description = $PrimaryText }
                    associated = [PSCustomObject]@{ name = $Associated; description = $AssociatedText }
                }
                Test-OktaSeededLinkedObject -Definition $definition -Prefix 'ZZ-TEST' -SeedMarker '[ZZ-TEST-seed]'
            } | Should-Be $Expected
        }

        It 'returns $false for a definition without an associated half or descriptions' {
            InModuleScope TestEnvironment {
                $definition = [PSCustomObject]@{ primary = [PSCustomObject]@{ name = 'zztestLabMentor' } }
                Test-OktaSeededLinkedObject -Definition $definition -Prefix 'ZZ-TEST' -SeedMarker '[ZZ-TEST-seed]'
            } | Should-Be $false
        }

        It 'reads a definition built from hashtables as it reads one from the API' {
            InModuleScope TestEnvironment {
                $definition = @{
                    primary = @{ name = 'zztestLabMentor'; description = 'Mentor [ZZ-TEST-seed]' }
                    associated = @{ name = 'zztestLabMentee'; description = 'Mentee [ZZ-TEST-seed]' }
                }
                Test-OktaSeededLinkedObject -Definition $definition -Prefix 'ZZ-TEST' -SeedMarker '[ZZ-TEST-seed]'
            } | Should-Be $true
        }
    }
}
