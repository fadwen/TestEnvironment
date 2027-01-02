#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    This function decides which groups teardown is allowed to delete. Okta has no recycle bin, and a
    group that goes takes every app assignment made through it along. The tests are therefore mostly
    about what it must not return.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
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
            'ListedGroup'
        )
    }
}


Describe 'Get-OktaSeededGroup' -Tag 'Unit', 'Private', 'Destructive', 'Safety' {

    Context 'Core Functionality' {

        It 'claims <Claimed> of a group that <Case>' -ForEach @(
            @{ Case = 'has the prefix and ends in the marker'; Claimed = 1 }
            @{ Case = 'has both in another letter case'; Claimed = 1
                Name = 'zz-test-Engineering'; Description = 'Engineering [zz-test-seed]'
            }
            @{ Case = 'has the prefix and no marker'; Claimed = 0; Description = 'Engineering' }
            @{ Case = 'has the prefix and no description at all'; Claimed = 0; Description = $null }
            @{ Case = 'quotes the marker in the middle of its description'; Claimed = 0
                Description = 'Replaces the [ZZ-TEST-seed] group'
            }
            @{ Case = 'has the marker and no prefix'; Claimed = 0; Name = 'Engineering' }
            @{ Case = 'holds the prefix further on in its name'; Claimed = 0; Name = 'Old ZZ-TEST-Engineering' }
            @{ Case = 'belongs to a lab whose prefix starts the same way'; Claimed = 0
                Name = 'ZZ-TEST2-Engineering'
            }
            @{ Case = 'was imported from an app'; Claimed = 0; Type = 'APP_GROUP' }
            @{ Case = 'is built into Okta'; Claimed = 0; Type = 'BUILT_IN' }
        ) {
            $values = @{
                Claimed = $Claimed
                Group = [PSCustomObject]@{
                    id = 'g1'
                    # Each case gives only the keys it changes. A missing key is tested with
                    # ContainsKey, not by reading its variable, which would find a $Name or $Type
                    # of a scope further out, such as the script that started the run.
                    type = if ($_.ContainsKey('Type')) { $Type } else { 'OKTA_GROUP' }
                    profile = [PSCustomObject]@{
                        name = if ($_.ContainsKey('Name')) { $Name } else { 'ZZ-TEST-Engineering' }
                        description = if ($_.ContainsKey('Description')) { $Description } else {
                            'Engineering [ZZ-TEST-seed]'
                        }
                    }
                }
            }
            InModuleScope TestEnvironment -Parameters $values {
                param($Group, $Claimed)
                $script:ListedGroup = $Group
                Mock Invoke-OktaRequest { $script:ListedGroup }

                $found = @(Get-OktaSeededGroup -Prefix 'ZZ-TEST' -SeedMarker '[ZZ-TEST-seed]')

                $found | Should-BeCollection -Count $Claimed
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'GET' -and $Path -eq '/api/v1/groups' -and $Paginate
                }
            }
        }

        It 'warns about the Okta group that only has the name when asked, and about no other' {
            # An imported group is the other directory's: the AD seed's own groups reach Okta that way.
            InModuleScope TestEnvironment {
                $rows = @(
                    @{ Name = 'ZZ-TEST-Engineering'; Type = 'OKTA_GROUP'; Text = 'Engineering [ZZ-TEST-seed]' }
                    @{ Name = 'ZZ-TEST-Sales'; Type = 'OKTA_GROUP'; Text = 'Edited by somebody' }
                    @{ Name = 'ZZ-TEST2-Sales'; Type = 'OKTA_GROUP'; Text = 'Another lab' }
                    @{ Name = 'ZZ-TEST-Domain Admins'; Type = 'APP_GROUP'; Text = 'Imported' }
                    @{ Name = 'ZZ-TEST-Domain Users'; Type = 'APP_GROUP'; Text = 'Imported [ZZ-TEST-seed]' }
                )
                $script:ListedGroup = foreach ($row in $rows) {
                    [PSCustomObject]@{
                        id = $row.Name
                        type = $row.Type
                        profile = [PSCustomObject]@{ name = $row.Name; description = $row.Text }
                    }
                }
                Mock Invoke-OktaRequest { $script:ListedGroup }
                $groupArgs = @{ Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]' }

                $unproven = [System.Collections.Generic.List[string]]::new()
                $asked = @(Get-OktaSeededGroup @groupArgs -WarnUnproven 3>&1)
                $notAsked = @(Get-OktaSeededGroup @groupArgs -UnprovenName $unproven 3>&1)

                $notAsked | Should-BeCollection -Count 1
                $notAsked[0].id | Should-Be 'ZZ-TEST-Engineering'
                # A name that an imported group holds is taken as well, and New-OktaGroup refuses it.
                $unproven |
                    Should-BeCollection @('ZZ-TEST-Sales', 'ZZ-TEST-Domain Admins', 'ZZ-TEST-Domain Users')
                $warnings = @($asked | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
                $asked | Should-BeCollection -Count 2
                $warnings | Should-BeCollection -Count 1
                $warnings[0].Message | Should-BeLikeString "The group 'ZZ-TEST-Sales' *left alone*"
            }
        }
    }
}
