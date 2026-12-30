#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The four small Entra steps make their objects one by one, and wrote an error where one failed. Under
    -ErrorAction Stop the step ended there, and the objects after it were not made. Each test runs under
    Continue and under Stop and asks for the same work.
#>

BeforeDiscovery {
    $script:Step = @(
        @{ Step = 'New-EntraAdministrativeUnit'; Path = '/directory/administrativeUnits'; Data = $null
            ErrorId = 'EntraUnitNotCreated'; FirstKey = 'Users'
        }
        @{ Step = 'New-EntraNamedLocation'; Path = '/identity/conditionalAccess/namedLocations'
            Data = 'EntraNamedLocations'; ErrorId = 'EntraLocationNotCreated'; FirstKey = 'loc-corporate'
        }
        @{ Step = 'New-EntraDirectoryRole'; Path = '/roleManagement/directory/roleDefinitions'
            Data = 'EntraDirectoryRoles'; ErrorId = 'EntraRoleNotCreated'; FirstKey = 'role-groupreader'
        }
        @{ Step = 'New-EntraAuthenticationStrength'; Data = 'EntraAuthenticationStrengths'
            Path = '/identity/conditionalAccess/authenticationStrength/policies'
            ErrorId = 'EntraStrengthNotCreated'; FirstKey = 'strength-phishres'
        }
    )
    $script:Preference = @(@{ Preference = 'Continue' }, @{ Preference = 'Stop' })
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path $PSScriptRoot -Parent
    foreach ($level in 1..3) { $script:ModuleRoot = Split-Path -Path $script:ModuleRoot -Parent }
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    # What the step wrote, in order, also when an error ended it.
    function Invoke-TestStep {
        param($Step, $Preference)
        InModuleScope TestEnvironment -Parameters @{ Step = $Step; Preference = $Preference } {
            param($Step, $Preference)
            $written = [System.Collections.Generic.List[object]]::new()
            try {
                & $Step -PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                    ForEach-Object { $written.Add($_) }
            } catch {
                $written.Add($_)
            }
            $written.ToArray()
        }
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -Name 'Posted', 'RefusedAt', 'Rows' -ErrorAction SilentlyContinue
    }
}

Describe 'An object that Graph refuses' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Posted = [System.Collections.Generic.List[object]]::new()
            $script:RefusedAt = 0
            Mock Get-EntraConnection { @{ TenantId = 'tenant-1' } }
            Mock Get-EntraSeedMarker {
                [PSCustomObject]@{ Prefix = 'ZZ-TEST-'; Tag = 'ZZ-TEST-seed'; Description = '[ZZ-TEST-seed]' }
            }
            Mock Get-EntraSeededObject { }
            Mock Invoke-EntraRequest {
                $script:Posted.Add([PSCustomObject]@{ Path = $Path; Name = $Body.displayName })
                if ($script:Posted.Count -eq $script:RefusedAt) { throw 'HTTP 400: Graph said no' }
                [PSCustomObject]@{ id = "id-$($script:Posted.Count)" }
            }
        }
    }

    Context 'Under -ErrorAction <Preference>' -ForEach $script:Preference {

        It 'costs <Step> that object alone, and the error comes last' -ForEach $script:Step {
            # The units are named in the step itself, one for each kind of object it places.
            $count = 4
            if ($Data) {
                $count = InModuleScope TestEnvironment -Parameters @{ Data = $Data } {
                    param($Data)
                    @(Get-EntraSeedData -Name $Data).Count
                }
            }
            InModuleScope TestEnvironment { $script:RefusedAt = 1 }

            $written = @(Invoke-TestStep -Step $Step -Preference $Preference)

            $posted = @(InModuleScope TestEnvironment { $script:Posted })
            $count | Should-BeGreaterThan 1
            $posted.Count | Should-Be $count
            @($posted.Path | Sort-Object -Unique) | Should-BeCollection @($Path)
            $written.Count | Should-Be $count
            $made = @($written | Select-Object -First ($count - 1))
            $made.DisplayName | Should-BeCollection @($posted.Name | Select-Object -Skip 1)
            $written[-1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            $written[-1].FullyQualifiedErrorId | Should-Be "$ErrorId,$Step"
            # The key is what the parameter that names the rows takes.
            $written[-1].TargetObject | Should-Be $FirstKey
            "$($written[-1])" | Should-BeLikeString "*$($posted[0].Name)*Graph said no*"
        }

        It 'costs <Step> only the row that <Case>' -ForEach @(
            @{ Step = 'New-EntraDirectoryRole'; Case = 'lists no action'; ErrorId = 'EntraRoleActionsMissing'
                Row = @{ Key = 'bad'; DisplayName = 'Bad'; ResourceActions = ''; Purpose = '' }
                Good = @{ Key = 'good'; DisplayName = 'Good'; ResourceActions = 'x/read'; Purpose = '' }
            }
            @{ Step = 'New-EntraAuthenticationStrength'; Case = 'lists no combination'
                ErrorId = 'EntraStrengthCombinationsMissing'
                Row = @{ Key = 'bad'; DisplayName = 'Bad'; AllowedCombinations = ''; Purpose = '' }
                Good = @{ Key = 'good'; DisplayName = 'Good'; AllowedCombinations = 'fido2'; Purpose = '' }
            }
            @{ Step = 'New-EntraAuthenticationStrength'; Case = 'has a name of 31 characters'
                ErrorId = 'EntraStrengthNameTooLong'
                Row = @{ Key = 'bad'; DisplayName = 'x' * 23; AllowedCombinations = 'fido2'; Purpose = '' }
                Good = @{ Key = 'good'; DisplayName = 'x' * 22; AllowedCombinations = 'fido2'; Purpose = '' }
            }
            @{ Step = 'New-EntraNamedLocation'; Case = 'has a flag that is neither TRUE nor FALSE'
                ErrorId = 'EntraLocationFlagInvalid'
                Row = @{
                    Key = 'bad'; DisplayName = 'Bad'; LocationType = 'Ip'; Value = '192.0.2.0/24'
                    IsTrusted = 'yes'; IncludeUnknown = 'FALSE'; Purpose = ''
                }
                Good = @{
                    Key = 'good'; DisplayName = 'Good'; LocationType = 'Country'; Value = 'US'
                    IsTrusted = 'FALSE'; IncludeUnknown = 'TRUE'; Purpose = ''
                }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Row = $Row; Good = $Good } {
                param($Row, $Good)
                $script:Rows = @([PSCustomObject]$Row, [PSCustomObject]$Good)
                Mock Get-EntraSeedData { $script:Rows }
            }

            $written = @(Invoke-TestStep -Step $Step -Preference $Preference)

            $written.Count | Should-Be 2
            $written[0].Key | Should-Be 'good'
            $written[1].FullyQualifiedErrorId | Should-Be "$ErrorId,$Step"
            $written[1].TargetObject | Should-Be 'bad'
        }
    }
}
