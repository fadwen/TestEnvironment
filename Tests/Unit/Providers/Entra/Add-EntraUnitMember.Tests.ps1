#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    -WhatIf on a re-run over an existing lab once wrote to Graph. New-EntraGroup,
    New-EntraGuestUser and New-EntraApplication put an object they found already seeded into
    their working set before any ShouldProcess was asked, and the later phases - group
    membership and placement in the administrative unit - acted on that set without asking.
    The per-command suites mock Add-EntraUnitMember away and seed no existing objects, so they
    could not see it.

    These tests keep the real Add-EntraUnitMember, give each command an object that already
    exists, and record every request that would change the tenant. Under -WhatIf there must be
    none; without it, the same run must produce some, so a test that records nothing cannot pass
    by accident.
#>

BeforeDiscovery {
    $script:ReusedObjectCases = @(
        @{ Command = 'New-EntraGroup'; Arguments = @{ GroupKey = 'nested-tier2', 'nested-tier3' } }
        @{ Command = 'New-EntraGuestUser'; Arguments = @{ GuestKey = 'gmember' } }
        @{ Command = 'New-EntraApplication'; Arguments = @{ ApplicationKey = 'app-assigned' } }
    )
}

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path (Get-Module -Name TestEnvironment).ModuleBase -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
    # The suite sets a provider connection in the module the whole run shares; AfterAll puts it back.
    $script:SavedModuleConnection = Save-TestModuleConnection
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestWrites'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Add-EntraUnitMember' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }
            $script:TestWrites = [System.Collections.Generic.List[string]]::new()

            Mock Write-Verbose { }
            Mock Write-TestProgress { }

            # The groups and the application are found already seeded, with the units they go in.
            Mock Get-EntraSeededObject {
                switch ($Type) {
                    'Groups' {
                        [PSCustomObject]@{ id = 'existing-tier2'; displayName = 'ENTRALAB-Nested Tier 2' }
                        [PSCustomObject]@{ id = 'existing-tier3'; displayName = 'ENTRALAB-Nested Tier 3' }
                    }
                    # The members that the data names for the nested groups. One that is not there is an error.
                    'Users' {
                        foreach ($login in 'talvarez', 'hkobayashi') {
                            [PSCustomObject]@{
                                id = "user-$login"
                                userPrincipalName = "ENTRALAB-$login@contoso.onmicrosoft.com"
                            }
                        }
                    }
                    'Applications' {
                        [PSCustomObject]@{
                            id = 'existing-app'
                            appId = 'app-1'
                            displayName = 'ENTRALAB-Expense Portal'
                            tags = @()
                        }
                    }
                    'AdministrativeUnits' {
                        foreach ($unitType in 'Groups', 'Users', 'Applications') {
                            [PSCustomObject]@{ id = "au-$unitType"; displayName = "ENTRALAB-$unitType" }
                        }
                    }
                }
            }

            # A guest's lookup finds it, and the group it belongs in resolves.
            Mock Resolve-EntraSeededId { 'group-dept' }
            Mock Invoke-EntraRequest {
                if ($Method -ne 'GET') {
                    $script:TestWrites.Add("$Method $Path")
                    return
                }
                if ($Path -like '/servicePrincipals*') { return [PSCustomObject]@{ id = 'sp-1' } }
                [PSCustomObject]@{ id = 'existing-guest'; userPrincipalName = 'guest@contoso.onmicrosoft.com' }
            }

            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    if ($item.Method -ne 'GET') { $script:TestWrites.Add("$($item.Method) $($item.Url)") }
                    [PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $item.Reference
                        Success = $true
                        Status = 204
                        Body = $null
                        Error = $null
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {
        # Without -WhatIf the same run must write, so a recorder that saw nothing cannot pass.
        It '<Command> writes nothing under -WhatIf to objects already seeded' -ForEach $script:ReusedObjectCases {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command; Arguments = $Arguments } {
                $null = & $Command @Arguments -WhatIf -WarningAction SilentlyContinue
                $script:TestWrites.Count | Should-Be 0

                $null = & $Command @Arguments -Confirm:$false -WarningAction SilentlyContinue
                $script:TestWrites.Count | Should-BeGreaterThan 0
            }
        }

        It 'Add-EntraUnitMember places nothing and reports none placed under -WhatIf' {
            InModuleScope TestEnvironment {
                $memberArgs = @{ UnitId = 'au-Groups'; UnitName = 'ENTRALAB-Groups'; ObjectId = 'one', 'two' }
                $placed = Add-EntraUnitMember @memberArgs -WhatIf

                $placed | Should-Be 0
                Should-Invoke -CommandName Invoke-EntraBatch -Times 0 -Exactly
            }
        }

        It 'Add-EntraUnitMember places every object it is given when it is not declined' {
            InModuleScope TestEnvironment {
                $placed = Add-EntraUnitMember -UnitId 'au-Groups' -ObjectId 'one', 'two' -Confirm:$false

                $placed | Should-Be 2
                $script:TestWrites | Should-BeCollection -Count 2
                $script:TestWrites[0] | Should-Be 'POST /directory/administrativeUnits/au-Groups/members/$ref'
            }
        }
    }
}
