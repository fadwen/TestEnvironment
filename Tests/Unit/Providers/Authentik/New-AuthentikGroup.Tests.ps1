#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A group's parents are named by primary key, which a child cannot know until the parent
    exists, so the creation order is the whole correctness of this function. The CSV lists
    children and parents in whatever order reads well; these tests assert that the parent is
    created first regardless, that the parent's key is resolved to the pk Authentik handed
    back, and that every group carries the tag teardown proves ownership by.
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
    $script:GroupRows = @(Import-Csv -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Authentik\Data\AuthentikGroups.csv') -Encoding UTF8)
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestCreated'
        )
    }
}


Describe 'New-AuthentikGroup' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject { @() }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ pk = "pk-$($Body.attributes.labKey)"; name = $Body.name }
                }
                return [PSCustomObject]@{ pk = 'pk-existing'; name = $Body.name }
            }
        }
    }

    Context 'Parameter Validation' {

        It 'refuses a name the CSV does not define' {
            InModuleScope TestEnvironment {
                { New-AuthentikGroup -GroupName Dept-Nonexistent -Confirm:$false } | Should-Throw -ExceptionMessage '*Dept-Nonexistent*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every group with the prefix on the name and the tag in the attributes' {
            InModuleScope TestEnvironment -Parameters @{ expected = $script:GroupRows.Count } {
                param($expected)
                $r = New-AuthentikGroup -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikGroupResult'
                @($r.Groups) | Should-All { $_ | Should-HaveType 'AuthentikGroup' }

                $r.TotalGroups | Should-Be $expected
                $r.CreatedGroups | Should-Be $expected
                $r.Errors | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { -not $_.name.StartsWith('ZZ-TEST-') }) | Should-BeCollection -Count 0
                @($script:TestCreated | Where-Object { $_.attributes.labSeedTag -ne 'ZZ-TEST-seed' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates only the designed rows under -Tier Core' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikGroup -Tier Core -PassThru -Confirm:$false

                $r.TotalGroups | Should-Be 9
                @($script:TestCreated | ForEach-Object { $_.attributes.labKey }) | Should-ContainCollection @('All-Staff', 'Empty-Hold')
                @($script:TestCreated | Where-Object { $_.attributes.labKey -eq 'allemployees' }) | Should-BeCollection -Count 0
            }
        }

        It 'creates a parent before its child and hands the child the parent pk' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikGroup -Confirm:$false

                $keys = @($script:TestCreated | ForEach-Object { $_.attributes.labKey })
                $keys.IndexOf('All-Staff') | Should-BeLessThan $keys.IndexOf('Dept-Engineering')
                $keys.IndexOf('Dept-Engineering') | Should-BeLessThan $keys.IndexOf('Team-Platform')

                $leaf = $script:TestCreated | Where-Object { $_.attributes.labKey -eq 'Team-Platform' }
                $leaf.parents | Should-BeCollection @('pk-Dept-Engineering')
            }
        }

        It 'creates every parent of a multi-parent group first and hands the child all of them' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikGroup -Confirm:$false

                $keys = @($script:TestCreated | ForEach-Object { $_.attributes.labKey })
                # AD's Print Operators sit under Server Operators and Account Operators, which
                # both sit under Domain Admins: a graph, not a tree.
                $keys.IndexOf('testserveroperators') | Should-BeLessThan $keys.IndexOf('testprintoperators')
                $keys.IndexOf('testaccountoperators') | Should-BeLessThan $keys.IndexOf('testprintoperators')

                $child = $script:TestCreated | Where-Object { $_.attributes.labKey -eq 'testprintoperators' }
                @($child.parents | Sort-Object) | Should-BeCollection @('pk-testaccountoperators', 'pk-testserveroperators')
            }
        }

        It 'says and keeps a parent that is not in the selection, and creates the child without it' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikGroup -GroupName testprintoperators, testserveroperators -PassThru -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue

                $r.CreatedGroups | Should-Be 2
                @($warnings | Where-Object { $_ -like '*testaccountoperators*' }).Count | Should-Be 1
                # Both groups of the selection have a parent outside it.
                $r.Errors | Should-BeCollection -Count 2
                $r.Errors[0] | Should-BeLikeString "Group '*' names parent 'testdomainadmins'*"
                $r.Errors[1] | Should-BeLikeString "Group '*' names parent 'testaccountoperators'*"
                ($script:TestCreated | Where-Object { $_.attributes.labKey -eq 'testprintoperators' }).parents | Should-BeCollection @('pk-testserveroperators')
                $print = @($r.Groups | Where-Object { $_.Key -eq 'testprintoperators' })
                $print.Parent | Should-Be 'testserveroperators'
                $server = @($r.Groups | Where-Object { $_.Key -eq 'testserveroperators' })
                $server.Parent | Should-Be ''
            }
        }

        It 'names no missing parent for a group that was refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest { throw 'HTTP 403' }

                $createArgs = @{ GroupName = 'testprintoperators'; PassThru = $true; Confirm = $false }
                $output = @(New-AuthentikGroup @createArgs -ErrorAction Continue 2>&1)
                $refusals = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
                $r = $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }

                $refusals | Should-BeCollection -Count 1
                $r.CreatedGroups | Should-Be 0
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "Failed to create group '*': HTTP 403"
            }
        }

        It 'says of a group that exists that it was left without its parent' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    [PSCustomObject]@{
                        pk = 'pk-existing'; attributes = [PSCustomObject]@{ labKey = 'testserveroperators' }
                    }
                }

                $updateArgs = @{ GroupName = 'testserveroperators'; PassThru = $true; Confirm = $false }
                $r = New-AuthentikGroup @updateArgs -WarningAction SilentlyContinue

                $r.UpdatedGroups | Should-Be 1
                $r.Errors | Should-BeCollection -Count 1
                $r.Errors[0] | Should-BeLikeString "*'testdomainadmins', which does not exist, or is * without it."
            }
        }

        It 'never makes a superuser group' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikGroup -Confirm:$false
                @($script:TestCreated | Where-Object { $_.is_superuser }) | Should-BeCollection -Count 0
            }
        }

        It 'carries the accented display name through unmangled' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikGroup -GroupName Site-Zurich -PassThru -Confirm:$false
                $r.Groups[0].Name | Should-Be ('ZZ-TEST-Z' + [string][char]0xFC + 'rich Site Access')
            }
        }

        It 'updates a group that already exists rather than creating a second' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @([PSCustomObject]@{ pk = 'pk-existing'; name = 'ZZ-TEST-Department Finance'; attributes = [PSCustomObject]@{ labKey = 'Dept-Finance' } }) }

                $r = New-AuthentikGroup -GroupName Dept-Finance -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.UpdatedGroups | Should-Be 1
                $r.CreatedGroups | Should-Be 0
                Should-Invoke Invoke-AuthentikRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' -and $Path -eq '/core/groups/pk-existing/' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikGroup -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }
}
