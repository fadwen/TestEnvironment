#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The OneLogin snapshot reader behind Compare-TestEnvironment. It reads the users the way teardown
    finds them and reduces each to the identity every provider's reader returns, so the same person
    has the same key in each. The key is the username without the seed prefix, the name is kept as
    parts, and a suspended or rejected person counts as disabled.

    Everything is mocked. The account is never reached.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Fixture'
        )
    }
}

Describe 'Get-OneLoginIdentitySnapshot' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OneLoginConnection { @{ Subdomain = 'contoso'; AccountId = '123456'; Prefix = 'ZZ-TEST-' } }
            $jose = 'Jos' + [string][char]0xE9
            $script:Fixture = @{
                Users = @(
                    [PSCustomObject]@{ id = 10; username = 'zz-test-jnino'; firstname = $jose; lastname = 'Nino'; status = 1; state = 1; group_id = 20; manager_user_id = $null; role_ids = @(30); custom_attributes = [PSCustomObject]@{ zztest_contractor = 'false' } }
                    [PSCustomObject]@{ id = 11; username = 'zz-test-mbell'; firstname = 'Marcus'; lastname = 'Bell'; status = 2; state = 1; group_id = $null; manager_user_id = 10; role_ids = @(); custom_attributes = $null }
                    [PSCustomObject]@{ id = 12; username = 'zz-test-pmorel'; firstname = 'Pascale'; lastname = 'Morel'; status = 7; state = 2; group_id = $null; manager_user_id = $null; role_ids = @(); custom_attributes = $null }
                )
            }
            Mock Get-OneLoginSeededObject { @($script:Fixture[$Type]) }
            Mock Invoke-OneLoginRequest { throw "Unexpected request $Method $Path" }
        }
    }

    Context 'Core Functionality' {

        It 'keys each person by the username without the prefix, keeps the name as parts, and calls suspended and rejected disabled' {
            InModuleScope TestEnvironment {
                $snapshot = Get-OneLoginIdentitySnapshot
                $snapshot | Should-HaveType 'OneLoginIdentitySnapshot'
                $snapshot.Provider | Should-Be 'OneLogin'
                $snapshot.Target | Should-Be 'contoso'
                @($snapshot.Identities | ForEach-Object Key) | Should-BeCollection @('jnino', 'mbell', 'pmorel')
                @($snapshot.Identities | ForEach-Object Enabled) | Should-BeCollection @($true, $false, $false)
                $snapshot.Identities[0].DisplayName | Should-BeNull
                $snapshot.Identities[0].Surname | Should-Be 'Nino'
            }
        }
    }
}
