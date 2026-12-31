#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A role in Authentik is granted through a group, and a group's role list is replaced by a
    PATCH rather than appended to, so the one way to get this wrong is to hand a group a list
    that drops a role it already held. That merge is pinned, along with the permission grant
    by codename, the role held by nobody, and that a re-run finds the role rather than
    creating a second one under the same name.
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
            'Assigned', 'GroupPatches', 'RoleBodies'
        )
    }
}


Describe 'New-AuthentikRole' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject {
                if ($Type -eq 'Groups') {
                    return @(
                        [PSCustomObject]@{ pk = 'g-admins'; name = 'ZZ-TEST-Lab Admins'; roles = @('someone-elses-role'); attributes = [PSCustomObject]@{ labKey = 'Lab-Admins' } }
                        [PSCustomObject]@{ pk = 'g-platform'; name = 'ZZ-TEST-Team Platform'; roles = @(); attributes = [PSCustomObject]@{ labKey = 'Team-Platform' } }
                    )
                }
                @()
            }

            $script:RoleBodies = [System.Collections.Generic.List[object]]::new()
            $script:Assigned = @{}
            $script:GroupPatches = @{}
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST' -and $Path -eq '/rbac/roles/') {
                    $script:RoleBodies.Add($Body)
                    return [PSCustomObject]@{ pk = "role-$($script:RoleBodies.Count)"; name = $Body.name }
                }
                if ($Method -eq 'POST' -and $Path -like '/rbac/permissions/assigned_by_roles/*/assign/') {
                    $script:Assigned[$Path] = $Body.permissions
                    return $null
                }
                if ($Method -eq 'PATCH' -and $Path -like '/core/groups/*') { $script:GroupPatches[$Path] = $Body; return $null }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every role with the prefix and grants its permissions by codename' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikRole -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikRoleResult'
                @($r.Roles) | Should-All { $_ | Should-HaveType 'AuthentikRole' }

                $r.TotalRoles | Should-Be 3
                $r.CreatedRoles | Should-Be 3
                $r.Errors | Should-BeCollection -Count 0
                @($script:RoleBodies | Where-Object { -not $_.name.StartsWith('ZZ-TEST-') }) | Should-BeCollection -Count 0
                @($script:Assigned['/rbac/permissions/assigned_by_roles/role-1/assign/']) | Should-ContainCollection @('authentik_core.reset_user_password')
                $r.PermissionsAssigned | Should-Be 7
            }
        }

        It 'merges the role into what the group already holds rather than replacing it' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikRole -RoleName Lab-Operator -Confirm:$false

                @($script:GroupPatches['/core/groups/g-admins/'].roles) | Should-BeCollection @('someone-elses-role', 'role-1')
            }
        }

        It 'assigns the unheld role to no group and says so' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikRole -RoleName Unassigned-Role -PassThru -Confirm:$false

                $r.GroupsAssigned | Should-Be 0
                $r.Roles[0].Groups | Should-BeCollection -Count 0
                $script:GroupPatches.Count | Should-Be 0
            }
        }

        It 'reuses a role that already exists and still assigns it' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'Roles') { return @([PSCustomObject]@{ pk = 'role-existing'; name = 'ZZ-TEST-Application Auditor' }) }
                    if ($Type -eq 'Groups') { return @([PSCustomObject]@{ pk = 'g-platform'; name = 'x'; roles = @(); attributes = [PSCustomObject]@{ labKey = 'Team-Platform' } }) }
                    @()
                }

                $r = New-AuthentikRole -RoleName App-Auditor -PassThru -Confirm:$false

                $r.CreatedRoles | Should-Be 0
                $r.UpdatedRoles | Should-Be 1
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/rbac/roles/' }
                @($script:GroupPatches['/core/groups/g-platform/'].roles) | Should-BeCollection @('role-existing')
            }
        }

        It 'touches no group under -SkipGroups' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikRole -SkipGroups -Confirm:$false
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'PATCH' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikRole -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }

    Context 'Error Handling' {

        It 'still gives the role to the groups after one that Authentik refused' {
            InModuleScope TestEnvironment {
                $csv = '"Name","DisplayName","Permissions","Groups","Purpose"', '"R","R","","Lab-Admins;Team-Platform",""'
                Set-Content -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'AuthentikRoles.csv') -Value $csv
                Mock Get-AuthentikDataPath { $TestDrive }
                Mock Invoke-AuthentikRequest { throw 'HTTP 403 from Authentik' } -ParameterFilter {
                    $Path -eq '/core/groups/g-admins/'
                }

                $output = @(New-AuthentikRole -PassThru -Confirm:$false -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 2
                $output[0].Roles[0].Groups | Should-BeCollection @('Team-Platform')
                $output[0].GroupsAssigned | Should-Be 1
                $output[1].FullyQualifiedErrorId | Should-Be 'AuthentikRoleGroupNotAssigned,New-AuthentikRole'
                @($script:GroupPatches.Keys) | Should-BeCollection @('/core/groups/g-platform/')
            }
        }

        It 'reports a group that does not exist and still creates the role' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @() }

                $r = New-AuthentikRole -RoleName App-Auditor -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedRoles | Should-Be 1
                @($r.Errors).Count | Should-Be 1
            }
        }
    }
}
