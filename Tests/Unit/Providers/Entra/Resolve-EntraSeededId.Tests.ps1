#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the function that turns a key of the seed data into an object id. Its $null means that Graph
    said the object is not there. A read that Graph refused once gave the same $null for a user, and the
    steps then left the user out of a policy, a licence or an assignment and warned that it did not exist.
#>

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'TestStatus', 'TestAnswer'
    }
}


Describe 'Resolve-EntraSeededId' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ENTRALAB-'; UpnSuffix = 'contoso.onmicrosoft.com' }
            }
            Mock Get-EntraSeedData {
                [PSCustomObject]@{ Key = 'dept-sales'; DisplayName = "Sales 'East'" }
            }
            # The answer of Graph, or the status it fails with: 0 for a connection that dropped.
            Mock Select-EntraLiveObject { $InputObject }
            $script:TestStatus = $null
            $script:TestAnswer = [PSCustomObject]@{ id = 'id-1' }
            Mock Invoke-EntraRequest {
                if ($null -eq $script:TestStatus) { return $script:TestAnswer }
                $failure = [System.Exception]::new("Graph GET failed with HTTP $($script:TestStatus)")
                $failure.Data['EntraStatusCode'] = $script:TestStatus
                throw $failure
            }
        }
    }

    Context 'Core Functionality' {

        It 'asks for a <Kind> once and answers from the cache after that' -ForEach @(
            @{ Kind = 'User'; Key = 'jnino'; Path = '/users/ENTRALAB-jnino%40contoso.onmicrosoft.com' }
            @{ Kind = 'Group'; Key = 'dept-sales'; Path = '/groups' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Kind = $Kind; Key = $Key; ExpectedPath = $Path } {
                param($Kind, $Key, $ExpectedPath)
                $lookupArgs = @{ Key = $Key; Kind = $Kind; Cache = @{}; ErrorAction = 'Stop' }
                $onlyPath = $ExpectedPath

                Resolve-EntraSeededId @lookupArgs | Should-Be 'id-1'
                Resolve-EntraSeededId @lookupArgs | Should-Be 'id-1'

                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ExclusiveFilter { $Path -eq $onlyPath }
            }
        }

        It 'gives nothing for a user Graph answers 404 for, and remembers it' {
            InModuleScope TestEnvironment {
                $script:TestStatus = 404
                $lookupArgs = @{ Key = 'jnino'; Kind = 'User'; Cache = @{}; ErrorAction = 'Stop' }

                Resolve-EntraSeededId @lookupArgs | Should-BeNull
                Resolve-EntraSeededId @lookupArgs | Should-BeNull

                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly
            }
        }

        It 'gives nothing for a group the filter does not find, and remembers it' {
            InModuleScope TestEnvironment {
                $script:TestAnswer = $null
                Mock Invoke-EntraRequest { @() }
                $lookupArgs = @{ Key = 'dept-sales'; Kind = 'Group'; Cache = @{}; ErrorAction = 'Stop' }

                Resolve-EntraSeededId @lookupArgs | Should-BeNull
                Resolve-EntraSeededId @lookupArgs | Should-BeNull

                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly
            }
        }

        It 'takes the group that exists when a deleted one of the same name is still listed' {
            InModuleScope TestEnvironment {
                $script:TestAnswer = @([PSCustomObject]@{ id = 'deleted' }, [PSCustomObject]@{ id = 'new' })
                Mock Select-EntraLiveObject { $InputObject | Where-Object { $_.id -ne 'deleted' } }

                Resolve-EntraSeededId -Key 'dept-sales' -Kind Group | Should-Be 'new'

                Should-Invoke Select-EntraLiveObject -Times 1 -Exactly -ExclusiveFilter { $Type -eq 'Groups' }
            }
        }

        It 'gives no <Kind> that was deleted, and asks again for the next row' -ForEach @(
            @{ Kind = 'User'; Key = 'jnino' }
            @{ Kind = 'Group'; Key = 'dept-sales' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Kind = $Kind; Key = $Key } {
                param($Kind, $Key)
                $script:TestAnswer = [PSCustomObject]@{ id = 'deleted' }
                Mock Select-EntraLiveObject { $InputObject | Where-Object { $_.id -ne 'deleted' } }
                $lookupArgs = @{ Key = $Key; Kind = $Kind; Cache = @{}; ErrorAction = 'Stop' }

                Resolve-EntraSeededId @lookupArgs | Should-BeNull

                # The new object can be read by now.
                $script:TestAnswer = [PSCustomObject]@{ id = 'new' }
                Resolve-EntraSeededId @lookupArgs | Should-Be 'new'

                $expectedType = "${Kind}s"
                Should-Invoke Select-EntraLiveObject -Times 2 -Exactly -ExclusiveFilter { $Type -eq $expectedType }
            }
        }

        It 'asks nothing for a group key that the data does not have' {
            InModuleScope TestEnvironment {
                Resolve-EntraSeededId -Key 'no-such-group' -Kind Group -Cache @{} | Should-BeNull

                Should-Invoke Invoke-EntraRequest -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the error of Graph for a <Kind> it answers <Status> for, and asks again later' -ForEach @(
            @{ Kind = 'User'; Key = 'jnino'; Status = 503 }
            @{ Kind = 'User'; Key = 'jnino'; Status = 403 }
            @{ Kind = 'User'; Key = 'jnino'; Status = 0 }
            @{ Kind = 'Group'; Key = 'dept-sales'; Status = 503 }
            @{ Kind = 'Group'; Key = 'dept-sales'; Status = 404 }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Kind = $Kind; Key = $Key; Status = $Status } {
                param($Kind, $Key, $Status)
                $script:TestStatus = $Status
                $cache = @{}
                $lookupArgs = @{ Key = $Key; Kind = $Kind; Cache = $cache }

                { Resolve-EntraSeededId @lookupArgs } | Should-Throw -ExceptionMessage "*HTTP $Status"
                $cache.Count | Should-Be 0

                $script:TestStatus = $null
                Resolve-EntraSeededId @lookupArgs | Should-Be 'id-1'
            }
        }

        It 'caches nothing for a <Kind> also for a caller without a try' -ForEach @(
            @{ Kind = 'User'; Key = 'jnino' }
            @{ Kind = 'Group'; Key = 'dept-sales' }
        ) {
            # Pester runs every test inside a try, where a stepped-over error cannot show. A runspace of its
            # own has none, and there an error that ends only one statement would let the function go on.
            $manifest = (Get-Module -Name TestEnvironment).Path -replace '\.psm1$', '.psd1'
            $runner = [powershell]::Create()
            try {
                $null = $runner.AddScript({
                        param($Manifest, $Kind, $Key)
                        Import-Module -Name $Manifest
                        & (Get-Module -Name TestEnvironment) {
                            param($Kind, $Key)
                            function Get-EntraConnection { @{ TenantId = 'tenant-1' } }
                            function Get-EntraSeedMarker { [PSCustomObject]@{ Prefix = 'X-'; UpnSuffix = 'y.z' } }
                            function Get-EntraSeedData {
                                [PSCustomObject]@{ Key = 'dept-sales'; DisplayName = 'S' }
                            }
                            function Invoke-EntraRequest {
                                $failure = [System.Exception]::new('HTTP 503')
                                $failure.Data['EntraStatusCode'] = 503
                                throw $failure
                                return
                            }
                            $cache = @{}
                            $null = Resolve-EntraSeededId -Key $Key -Kind $Kind -Cache $cache -ErrorAction Continue
                            $cache.Count
                        } $Kind $Key
                    }).AddArgument($manifest).AddArgument($Kind).AddArgument($Key)
                $output = @($runner.Invoke())

                $output | Should-BeCollection @(0)
                $runner.Streams.Error | Should-BeCollection -Count 1
                "$($runner.Streams.Error[0])" | Should-BeLikeString '*HTTP 503*'
            } finally {
                $runner.Dispose()
            }
        }
    }
}
