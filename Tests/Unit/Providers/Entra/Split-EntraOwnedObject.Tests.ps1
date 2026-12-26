#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Under an OwnedBy grant the teardown deletes what this function calls owned. An app set aside by
    mistake is left in the tenant, and one claimed by mistake is a delete that Graph refuses.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'OwnerRoot', 'Tenant'
        )
    }
}


Describe 'Split-EntraOwnedObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Tenant = @{ TenantId = 'contoso' }
            Mock Get-EntraConnection { throw 'The connection given has to be used.' }
            Mock Invoke-EntraRequest {
                switch -Wildcard ($Path) {
                    '*/mine/owners' { [PSCustomObject]@{ id = 'somebody-else' }; [PSCustomObject]@{ id = 'me' } }
                    '*/theirs/owners' { [PSCustomObject]@{ id = 'somebody-else' } }
                    '*/unreadable/owners' { throw 'Graph refused' }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'reads the owners of <Type> and splits them by the connected identity' -ForEach @(
            @{ Type = 'Applications'; Root = '/applications' }
            @{ Type = 'ServicePrincipals'; Root = '/servicePrincipals' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type; Root = $Root } {
                param($Type, $Root)
                $script:OwnerRoot = $Root
                $objects = 'mine', 'theirs', 'ownerless' | ForEach-Object { [PSCustomObject]@{ id = $_; displayName = $_ } }

                $split = Split-EntraOwnedObject -Object $objects -Type $Type -IdentityObjectId 'me' -Connection $script:Tenant

                $split | Should-HaveType 'EntraOwnedObjectSplit'
                @($split.Owned.id) | Should-BeCollection @('mine')
                @($split.Unowned) | Should-BeCollection -Count 2
                @($split.Unowned.id) | Should-BeCollection @('theirs', 'ownerless')
                Should-Invoke Invoke-EntraRequest -Times 3 -Exactly
                Should-Invoke Invoke-EntraRequest -Times 3 -Exactly -ParameterFilter {
                    $Method -eq 'GET' -and $Path -like "$($script:OwnerRoot)/*/owners" -and $Paginate -and
                    $Connection.TenantId -eq 'contoso'
                }
            }
        }

        It 'asks nothing and returns two empty arrays for no objects' {
            InModuleScope TestEnvironment {
                $split = Split-EntraOwnedObject -Object @() -Type Applications -IdentityObjectId 'me' -Connection $script:Tenant

                Should-HaveType -Actual $split.Owned -Expected ([object[]])
                Should-HaveType -Actual $split.Unowned -Expected ([object[]])
                $split.Owned.Count + $split.Unowned.Count | Should-Be 0
                Should-NotInvoke Invoke-EntraRequest
            }
        }
    }

    Context 'Error Handling' {

        It 'keeps an object whose owners cannot be read among the owned, and goes on' {
            InModuleScope TestEnvironment {
                $objects = 'unreadable', 'theirs' | ForEach-Object { [PSCustomObject]@{ id = $_; displayName = $_ } }

                $split = Split-EntraOwnedObject -Object $objects -Type Applications -IdentityObjectId 'me' -Connection $script:Tenant

                @($split.Owned.id) | Should-BeCollection @('unreadable')
                @($split.Unowned.id) | Should-BeCollection @('theirs')
            }
        }
    }
}
