#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A binding is a row of three references, and every one of them has to resolve to a seeded
    object or the grant lands on somebody else's application. These tests pin the resolution
    of each target kind and each subject kind, that a user subject is sent as the integer pk
    Authentik requires, that a rule is bound by its own pk, and that a re-run finds the
    existing binding by target and subject rather than stacking another.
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
    $script:BindingRows = @(Import-Csv -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Authentik\Data\AuthentikBindings.csv') -Encoding UTF8)
    $script:EntitlementRows = @(Import-Csv -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Authentik\Data\AuthentikEntitlements.csv') -Encoding UTF8)
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'SeededEntitlements', 'TestCreated'
        )
    }
}


Describe 'New-AuthentikBinding' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ entitlements = $script:EntitlementRows } {
            param($entitlements)
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            $script:SeededEntitlements = @($entitlements | ForEach-Object {
                    [PSCustomObject]@{ pbm_uuid = "pbm-$($_.Application)-$($_.Name)"; name = "ZZ-TEST-$($_.Name)"; attributes = [PSCustomObject]@{ labKey = "$($_.Application)/$($_.Name)" } }
                })
            Mock Get-AuthentikSeededObject {
                switch ($Type) {
                    'Applications' { @('expenses', 'wiki', 'intranet', 'payroll', 'hidden-utility' | ForEach-Object { [PSCustomObject]@{ slug = "zz-test-$_"; pbm_uuid = "pbm-$_" } }) }
                    'Entitlements' { $script:SeededEntitlements }
                    'NotificationRules' { @([PSCustomObject]@{ pk = 'rule-alert'; name = 'ZZ-TEST-Alert Relay' }) }
                    'Groups' { @('All-Staff', 'Dept-Engineering', 'Contractors', 'Dept-Finance', 'Team-Platform', 'Lab-Admins' | ForEach-Object { [PSCustomObject]@{ pk = "g-$_"; attributes = [PSCustomObject]@{ labKey = $_ } } }) }
                    'Users' { @([PSCustomObject]@{ pk = 1; username = 'awhitfield' }, [PSCustomObject]@{ pk = 5; username = 'praghunathan' }, [PSCustomObject]@{ pk = 6; username = 'talvarez' }) }
                    'Policies' { @([PSCustomObject]@{ pk = 'pol-lf'; name = 'ZZ-TEST-Login Failures' }) }
                    default { @() }
                }
            }

            $script:TestCreated = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'GET' -and $Path -eq '/policies/bindings/') { return @() }
                if ($Method -eq 'POST' -and $Path -eq '/policies/bindings/') {
                    $script:TestCreated.Add($Body)
                    return [PSCustomObject]@{ pk = "b-$($script:TestCreated.Count)" }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates every binding, resolving each target and subject kind' {
            InModuleScope TestEnvironment -Parameters @{ expected = $script:BindingRows.Count } {
                param($expected)
                $r = New-AuthentikBinding -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikBindingResult'
                @($r.Bindings) | Should-All { $_ | Should-HaveType 'AuthentikBinding' }

                $r.TotalBindings | Should-Be $expected
                $r.CreatedBindings | Should-Be $expected
                $r.Errors | Should-BeCollection -Count 0

                $groupOnApp = $script:TestCreated | Where-Object { $_.target -eq 'pbm-expenses' -and $_.group }
                $groupOnApp.group | Should-Be 'g-All-Staff'

                $userOnApp = $script:TestCreated | Where-Object { $_.target -eq 'pbm-intranet' }
                $userOnApp.user | Should-Be 1
                ($userOnApp.user -is [int]) | Should-BeTrue

                $userOnEntitlement = $script:TestCreated | Where-Object { $_.target -eq 'pbm-payroll-Administrator' }
                $userOnEntitlement.user | Should-Be 5

                $policyOnRule = $script:TestCreated | Where-Object { $_.target -eq 'rule-alert' }
                $policyOnRule.policy | Should-Be 'pol-lf'
            }
        }

        It 'never sends more than one subject on a binding' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikBinding -Confirm:$false
                @($script:TestCreated).Count | Should-BeGreaterThan 0
                foreach ($body in $script:TestCreated) {
                    @(@('group', 'user', 'policy') | Where-Object { $body.ContainsKey($_) }).Count | Should-Be 1
                }
            }
        }

        It 'finds an existing binding by target and subject and does not stack another' {
            InModuleScope TestEnvironment {
                Mock Invoke-AuthentikRequest {
                    if ($Method -eq 'GET') { return @([PSCustomObject]@{ pk = 'b-old'; group = 'g-Team-Platform'; user = $null; policy = $null }) }
                    if ($Method -eq 'POST') { $script:TestCreated.Add($Body); return [PSCustomObject]@{ pk = 'b-new' } }
                    return $null
                }

                $r = New-AuthentikBinding -Target entitlement:wiki/Editor -PassThru -Confirm:$false

                $r.ExistingBindings | Should-Be 1
                $r.CreatedBindings | Should-Be 1
                $script:TestCreated[0].user | Should-Be 6
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikBinding -WhatIf
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -ne 'GET' }
            }
        }
    }

    Context 'Error Handling' {

        It 'reports a target or subject that does not exist and creates nothing for that row' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject { @() }

                $r = New-AuthentikBinding -PassThru -Confirm:$false -WarningAction SilentlyContinue

                $r.CreatedBindings | Should-Be 0
                @($r.Errors).Count | Should-Be $r.TotalBindings
                Should-NotInvoke Invoke-AuthentikRequest -ParameterFilter { $Method -eq 'POST' }
            }
        }
    }
}
