#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The report has the shape every provider shares and counts an app's roles from the roles, because
    OneLogin's app listing leaves role_ids out.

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

Describe 'Get-OneLoginEnvironmentReport' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            # Never the real credential folder.
            Mock Get-OneLoginAppSecretRecord { }
            Mock Get-OneLoginConnection { @{ Subdomain = 'contoso'; AccountId = '123456'; Prefix = 'ZZ-TEST-' } }
            $jose = 'Jos' + [string][char]0xE9
            $script:Fixture = @{
                Attributes = @([PSCustomObject]@{ id = 1; shortname = 'zztest_seed_tag'; name = 'ZZ-TEST seed tag' })
                Users = @(
                    [PSCustomObject]@{ id = 10; username = 'zz-test-jnino'; firstname = $jose; lastname = 'Nino'; status = 1; state = 1; group_id = 20; manager_user_id = $null; role_ids = @(30); custom_attributes = [PSCustomObject]@{ zztest_contractor = 'false' } }
                    [PSCustomObject]@{ id = 11; username = 'zz-test-mbell'; firstname = 'Marcus'; lastname = 'Bell'; status = 2; state = 1; group_id = $null; manager_user_id = 10; role_ids = @(); custom_attributes = $null }
                    [PSCustomObject]@{ id = 12; username = 'zz-test-pmorel'; firstname = 'Pascale'; lastname = 'Morel'; status = 7; state = 2; group_id = $null; manager_user_id = $null; role_ids = @(); custom_attributes = $null }
                )
                Roles = @([PSCustomObject]@{ id = 30; name = 'ZZ-TEST-All Staff'; users = @(10); apps = @(40) })
                Groups = @([PSCustomObject]@{ id = 20; name = 'ZZ-TEST-Seattle HQ'; MemberIds = @('10') })
                Apps = @([PSCustomObject]@{ id = 40; name = 'ZZ-TEST-Wiki SAML'; connector_id = 110016; visible = $true })
                Mappings = @([PSCustomObject]@{ id = 50; name = 'ZZ-TEST-Finance'; enabled = $true; conditions = @(1, 2); actions = @(1) })
            }
            Mock Get-OneLoginSeededObject { @($script:Fixture[$Type]) }
            Mock Invoke-OneLoginRequest { throw "Unexpected request $Method $Path" }
        }
    }

    Context 'Core Functionality' {

        It 'returns the shared report shape with -PassThru, and nothing without it' {
            InModuleScope TestEnvironment {
                (Get-OneLoginEnvironmentReport) | Should-BeNull
                $report = Get-OneLoginEnvironmentReport -PassThru
                $report.PSObject.TypeNames[0] | Should-Be 'OneLoginEnvironmentReport'
                $report.Provider | Should-Be 'OneLogin'
                $report.Target | Should-Be 'contoso'
                @($report.Sections) | Should-BeCollection @('Attributes', 'Users', 'Roles', 'Groups', 'Apps', 'Mappings', 'Policies', 'ApiAuthorizations', 'AppRules', 'Hooks', 'SelfRegistration')
                $report.Counts.Users | Should-Be 3
                $report.UsersByStatus.Suspended | Should-Be 1
                $report.UsersByState.Rejected | Should-Be 1
                $report.UsersWithManager | Should-Be 1
                $report.UsersInNoGroup | Should-Be 2
                ($report.Users | Where-Object -Property Username -EQ -Value 'zz-test-mbell').Manager |
                    Should-Be 'zz-test-jnino'
                ($report.Apps | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Wiki SAML').Connector |
                    Should-Be 'SAML'
                ($report.Apps | Where-Object -Property Name -EQ -Value 'ZZ-TEST-Wiki SAML').Roles | Should-Be 1
            }
        }

        It 'writes a file format as UTF-8 through the shared writer and requires a path for one' {
            InModuleScope TestEnvironment {
                { Get-OneLoginEnvironmentReport -OutputFormat CSV } | Should-Throw -ExceptionMessage '*-OutputPath*'
                $folder = Join-Path -Path $TestDrive -ChildPath 'csv'
                Get-OneLoginEnvironmentReport -OutputFormat CSV -OutputPath $folder
                @(Get-ChildItem $folder -Filter 'OneLoginLab*.csv').Count | Should-Be 11
                $read = (Import-Csv (Join-Path -Path $folder -ChildPath 'OneLoginLabUsers.csv') -Encoding UTF8 | Where-Object -Property Username -EQ -Value 'zz-test-jnino').FirstName
                [string]::Equals($read, ('Jos' + [string][char]0xE9), [StringComparison]::Ordinal) | Should-BeTrue
            }
        }
    }
}
