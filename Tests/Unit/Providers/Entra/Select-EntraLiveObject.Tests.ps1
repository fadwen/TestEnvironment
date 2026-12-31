#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the function that tells the objects Entra lists from those that are there. A seed right after
    a teardown reused deleted applications, because the listing still had them, and ended without an error.
#>

BeforeAll {
    $moduleRoot = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '../../../..')).Path
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestBin', 'TestById', 'TestAnswer', 'TestListed', 'TestWaited'
        )
        $script:EntraDeletedObject.Clear()
    }
}


Describe 'Select-EntraLiveObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1' } }
            $script:EntraDeletedObject.Clear()
            $script:TestListed = @('a', 'b', 'c' | ForEach-Object { [PSCustomObject]@{ id = $_; displayName = "Name $_" } })
            # What each of the three questions is answered with. The last holds one status for each pass.
            $script:TestBin = @()
            $script:TestById = @('a', 'b', 'c')
            $script:TestAnswer = @{}
            $script:TestWaited = [System.Collections.Generic.List[int]]::new()
            Mock Start-Sleep { $script:TestWaited.Add($Seconds) }
            Mock Invoke-EntraRequest {
                if ($Path -like '/directory/deletedItems/*') {
                    return @($script:TestBin | ForEach-Object { [PSCustomObject]@{ id = $_ } })
                }
                if ($Path -eq '/directoryObjects/getByIds') {
                    $known = @($Body.ids | Where-Object { $script:TestById -contains $_ })
                    return [PSCustomObject]@{ value = @($known | ForEach-Object { [PSCustomObject]@{ id = $_ } }) }
                }
                throw "Unexpected request $Method $Path"
            }
            Mock Invoke-EntraBatch {
                foreach ($item in $Request) {
                    $left = $script:TestAnswer[$item.Reference]
                    $status = $left[0]
                    if ($left.Count -gt 1) { $script:TestAnswer[$item.Reference] = @($left | Select-Object -Skip 1) }
                    [PSCustomObject]@{
                        Reference = $item.Reference; Success = $status -eq 200; Status = $status; Error = "HTTP $status"
                    }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'passes on every object that exists, unchanged and in order, with two requests' {
            InModuleScope TestEnvironment {
                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Users)

                $live.displayName | Should-BeCollection @('Name a', 'Name b', 'Name c')
                Should-Invoke Invoke-EntraRequest -Times 2 -Exactly
                Should-NotInvoke Invoke-EntraBatch
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/directory/deletedItems/microsoft.graph.user' -and $Paginate -and $ConsistencyLevel -and
                    $Query['$filter'] -match '^deletedDateTime ge \d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$'
                }
            }
        }

        It 'leaves out what is in the recycle bin, also when another answer still has it' {
            InModuleScope TestEnvironment {
                $script:TestBin = @('B')

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Applications)

                $live.id | Should-BeCollection @('a', 'c')
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/directoryObjects/getByIds' -and ($Body.ids -join ',') -eq 'a,c' -and
                    ($Body.types -join ',') -eq 'application'
                }
            }
        }

        It 'leaves out what this session deleted, although every answer still has it: <Type>' -ForEach @(
            @{ Type = 'AdministrativeUnits' }
            @{ Type = 'Users' }
            @{ Type = 'NamedLocations' }
            @{ Type = 'DirectoryRoles' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type } {
                param($Type)
                $script:EntraDeletedObject['B'] = [datetime]::UtcNow
                # Longer ago than an answer can be behind: it is one that somebody restored.
                $script:EntraDeletedObject['c'] = [datetime]::UtcNow.AddMinutes(-11)

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type $Type)

                $live.id | Should-BeCollection @('a', 'c')
            }
        }

        It 'asks nothing about <Type>, which a teardown deletes early' -ForEach @(
            @{ Type = 'NamedLocations' }
            @{ Type = 'ConditionalAccessPolicies' }
            @{ Type = 'DirectoryRoles' }
            @{ Type = 'RoleEligibilities' }
            @{ Type = 'AuthenticationStrengths' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Type = $Type } {
                param($Type)
                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type $Type)

                $live | Should-BeCollection -Count 3
                Should-NotInvoke Invoke-EntraRequest
                Should-NotInvoke Invoke-EntraBatch
            }
        }

        It 'asks for an administrative unit under its own type and address' {
            InModuleScope TestEnvironment {
                $script:TestById = @('a', 'c')
                $script:TestAnswer['b'] = @(200)

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type AdministrativeUnits)

                $live | Should-BeCollection -Count 3
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    $Path -eq '/directory/deletedItems/microsoft.graph.administrativeUnit'
                }
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter {
                    ($Body.types -join ',') -eq 'administrativeUnit'
                }
                Should-Invoke Invoke-EntraBatch -Times 1 -Exactly -ExclusiveFilter {
                    $Request[0].Url -eq '/directory/administrativeUnits/b?$select=id'
                }
            }
        }

        It 'keeps an object made a moment ago, which <Case>' -ForEach @(
            @{ Case = 'answers when it is asked for by itself'; Answer = @(200); Waited = @() }
            @{ Case = 'answers after the first pause'; Answer = @(404, 200); Waited = @(5) }
            @{ Case = 'answers after the second pause'; Answer = @(404, 404, 200); Waited = @(5, 10) }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Answer = $Answer; Waited = $Waited } {
                param($Answer, $Waited)
                $script:TestById = @('a', 'c')
                $script:TestAnswer['b'] = $Answer

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Groups)

                $live.id | Should-BeCollection @('a', 'b', 'c')
                $script:TestWaited.ToArray() -join ',' | Should-Be ($Waited -join ',')
                Should-Invoke Invoke-EntraBatch -Times ($Waited.Count + 1) -Exactly -ExclusiveFilter {
                    @($Request).Count -eq 1 -and $Request[0].Url -eq '/groups/b?$select=id'
                }
            }
        }

        It 'leaves out one that was deleted for good, which no answer has' {
            InModuleScope TestEnvironment {
                $script:TestById = @('a', 'c')
                $script:TestAnswer['b'] = @(404)

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Users)

                $live.id | Should-BeCollection @('a', 'c')
                Should-Invoke Invoke-EntraBatch -Times 3 -Exactly
            }
        }

        It 'asks no recycle bin about devices, which have none' {
            InModuleScope TestEnvironment {
                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Devices)

                $live | Should-BeCollection -Count 3
                Should-NotInvoke Invoke-EntraRequest -ParameterFilter { $Path -like '/directory/deletedItems/*' }
            }
        }

        It 'asks for a thousand objects at a time, and for nothing when nothing is listed' {
            InModuleScope TestEnvironment {
                $many = @(1..1500 | ForEach-Object { [PSCustomObject]@{ id = "id-$_" } })
                $script:TestById = @($many.id)

                @(Select-EntraLiveObject -InputObject $many -Type Devices) | Should-BeCollection -Count 1500
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Body.ids.Count -eq 1000 }
                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Body.ids.Count -eq 500 }

                @(Select-EntraLiveObject -InputObject @() -Type Users) | Should-BeCollection -Count 0
                Should-Invoke Invoke-EntraRequest -Times 2 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'says so when the recycle bin was refused, and still asks for the objects' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest { throw 'HTTP 403' } -ParameterFilter { $Path -like '/directory/deletedItems/*' }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Users @quiet)

                $live | Should-BeCollection -Count 3
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" |
                    Should-BeLikeString '*deleted in the last hour*may be taken for an existing one: HTTP 403'
            }
        }

        It 'asks for each object by itself when the request for all of them was refused' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest { throw 'HTTP 403' } -ParameterFilter { $Path -eq '/directoryObjects/getByIds' }
                $script:TestAnswer = @{ a = @(200); b = @(404); c = @(200) }

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Users)

                $live.id | Should-BeCollection @('a', 'c')
            }
        }

        It 'keeps an object whose own read was refused, and says why' {
            InModuleScope TestEnvironment {
                $script:TestById = @('a')
                $script:TestAnswer = @{ b = @(403); c = @(404) }
                $quiet = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }

                $live = @(Select-EntraLiveObject -InputObject $script:TestListed -Type Users @quiet)

                $live.id | Should-BeCollection @('a', 'b')
                $warnings | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString 'Could not check whether 1 of the listed users*: HTTP 403'
            }
        }
    }
}
