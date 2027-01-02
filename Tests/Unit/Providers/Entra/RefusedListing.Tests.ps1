#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A listing that Graph refused, in the Entra seed steps that look before they create, and in the
    teardown. Entra does not require a display name to be unique, so a step that takes the refused listing
    for an empty tenant creates everything a second time, and a teardown that does reports a clean tenant.

    The caller passes -ErrorAction SilentlyContinue and has no try, where PowerShell steps over a throw and
    goes on with the next statement. Pester runs every test inside a try, where that cannot show, so the
    calls are made in a runspace. A mock does not reach it, so the functions that reach Graph are replaced
    in its own copy of the module. The seed steps share one runspace and the teardown's cases another,
    because the two replace different functions and an import takes most of a case's time. Each case sets
    the state that it reads.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path $PSScriptRoot -Parent
    foreach ($level in 1..3) { $script:ModuleRoot = Split-Path -Path $script:ModuleRoot -Parent }

    $script:NewRunner = {
        $runner = [powershell]::Create()
        $manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
        $null = $runner.AddCommand('Import-Module').AddParameter('Name', $manifest)
        $null = $runner.Invoke()
        $runner.Commands.Clear()
        $runner
    }
    $script:StepRunner = & $script:NewRunner
    $script:TeardownRunner = & $script:NewRunner
}

AfterAll {
    $script:StepRunner.Dispose()
    $script:TeardownRunner.Dispose()
}

Describe 'A listing that Graph refused' -Tag 'Unit', 'Safety' {

    It '<Step> creates nothing when the listing of <Refused> is refused from read <From> on' -ForEach @(
        @{ Step = 'New-EntraAdministrativeUnit'; Refused = 'AdministrativeUnits'; From = 1 }
        @{ Step = 'New-EntraApplication'; Refused = 'Applications'; From = 1 }
        @{ Step = 'New-EntraAuthenticationStrength'; Refused = 'AuthenticationStrengths'; From = 1 }
        @{ Step = 'New-EntraConditionalAccessPolicy'; Refused = 'NamedLocations'; From = 1 }
        @{ Step = 'New-EntraConditionalAccessPolicy'; Refused = 'NamedLocations'; From = 2 }
        @{ Step = 'New-EntraConditionalAccessPolicy'; Refused = 'Applications'; From = 1 }
        @{ Step = 'New-EntraConditionalAccessPolicy'; Refused = 'ConditionalAccessPolicies'; From = 1 }
        @{ Step = 'New-EntraDevice'; Refused = 'Devices'; From = 1 }
        @{ Step = 'New-EntraDirectoryExtension'; Refused = 'Applications'; From = 1 }
        @{ Step = 'New-EntraDirectoryRole'; Refused = 'DirectoryRoles'; From = 1 }
        @{ Step = 'New-EntraGroup'; Refused = 'Groups'; From = 1 }
        @{ Step = 'New-EntraNamedLocation'; Refused = 'NamedLocations'; From = 1 }
        @{ Step = 'New-EntraRoleEligibility'; Refused = 'DirectoryRoles'; From = 1 }
        @{ Step = 'New-EntraRoleEligibility'; Refused = 'AdministrativeUnits'; From = 1 }
        @{ Step = 'Set-EntraLicense'; Refused = '/subscribedSkus'; From = 1 }
        @{ Step = 'Update-EntraContainment'; Refused = 'AdministrativeUnits'; From = 1 }
    ) {
        $runner = $script:StepRunner
        try {
            $null = $runner.AddScript({
                    param($Step, $Refused, $From)
                    & (Get-Module -Name TestEnvironment) {
                        param($Step, $Refused, $From)
                        $script:EntraDeletedObject.Clear()
                        $script:Refused = $Refused
                        $script:RefusedFrom = $From
                        $script:RefusedReads = 0
                        $script:Written = 0
                        function script:Start-Sleep { }
                        function script:Get-EntraConnection { @{ TenantId = 'tenant-1' } }
                        function script:Resolve-EntraSeededId { 'id-1' }
                        # Raised as Invoke-EntraRequest raises its own failure.
                        function script:Assert-NotRefused {
                            param($Name)
                            if ($Name -ne $script:Refused) { return }
                            $script:RefusedReads++
                            if ($script:RefusedReads -ge $script:RefusedFrom) {
                                throw 'Graph refused the listing: HTTP 503'
                                return
                            }
                        }
                        # Every other listing is empty, so a step that goes on has something to create.
                        function script:Get-EntraSeededObject {
                            param($Type)
                            Assert-NotRefused -Name $Type
                            if ($Type -eq 'DirectoryRoles') {
                                foreach ($row in Get-EntraSeedData -Name 'EntraDirectoryRoles') {
                                    [PSCustomObject]@{ id = $row.Key; displayName = "ZZ-TEST-$($row.DisplayName)" }
                                }
                            }
                        }
                        function script:Invoke-EntraBatch { param($Request) $script:Written += @($Request).Count }
                        function script:Invoke-EntraRequest {
                            param($Method, $Path)
                            if ($Method -ne 'GET') { $script:Written++ }
                            Assert-NotRefused -Name $Path
                            [PSCustomObject]@{ id = 'new-1'; appId = 'app-1'; value = @() }
                        }
                        & $Step -Confirm:$false -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
                        "written: $script:Written"
                    } $Step $Refused $From
                }).AddArgument($Step).AddArgument($Refused).AddArgument($From)
            $output = @($runner.Invoke())

            $output | Should-BeCollection @('written: 0')
            $runner.Streams.Error | Should-BeCollection -Count 1
            "$($runner.Streams.Error[0])" | Should-Be 'Graph refused the listing: HTTP 503'
        } finally {
            $runner.Commands.Clear()
            $runner.Streams.ClearStreams()
        }
    }

    It 'the teardown leaves <Stays> when the listing of <Refused> is refused, says so, and removes the rest' -ForEach @(
        @{ Refused = 'nothing'; Stays = @() }
        @{ Refused = 'ConditionalAccessPolicies'; Stays = @('ConditionalAccessPolicies') }
        @{ Refused = 'AuthenticationStrengths'; Stays = @('AuthenticationStrengths') }
        # An eligibility is identified by its role alone, so the roles stay with it.
        @{ Refused = 'RoleEligibilities'; Stays = @('DirectoryRoles', 'RoleEligibilities') }
        @{ Refused = 'DirectoryRoles'; Stays = @('DirectoryRoles') }
        @{ Refused = 'NamedLocations'; Stays = @('NamedLocations') }
        @{ Refused = 'ServicePrincipals'; Stays = @('ServicePrincipals') }
        @{ Refused = 'Applications'; Stays = @('Applications') }
        @{ Refused = 'Devices'; Stays = @('Devices') }
        @{ Refused = 'Groups'; Stays = @('Groups') }
        @{ Refused = 'Users'; Stays = @('Users') }
        @{ Refused = 'AdministrativeUnits'; Stays = @('AdministrativeUnits') }
    ) {
        $runner = $script:TeardownRunner
        try {
            $null = $runner.AddScript({
                    param($Refused)
                    & (Get-Module -Name TestEnvironment) {
                        param($Refused)
                        $script:EntraDeletedObject.Clear()
                        $script:Refused = $Refused
                        $script:Gone = [System.Collections.Generic.List[string]]::new()
                        function script:Start-Sleep { }
                        function script:Get-EntraConnection {
                            @{ TenantId = 'tenant-1'; TenantName = 'Contoso'; Prefix = 'ZZ-TEST-'; UpnSuffix = 'example.test' }
                        }
                        # One object of each type, with an id that names the type.
                        function script:Get-EntraSeededObject {
                            param($Type)
                            if ($Type -eq $script:Refused) {
                                throw 'Graph refused the listing: HTTP 503'
                                return
                            }
                            [PSCustomObject]@{
                                id = "$Type-1"; appId = "$Type-app"; displayName = "ZZ-TEST-$Type"
                                userPrincipalName = "ZZ-TEST-$Type@example.test"; principalId = 'principal-1'
                                roleDefinitionId = 'role-1'; directoryScopeId = '/'; tags = @(); state = 'disabled'
                                assignedLicenses = @(); isAssignableToRole = $false; servicePrincipalType = 'Application'
                            }
                        }
                        function script:Invoke-EntraBatch {
                            param($Request)
                            foreach ($item in $Request) {
                                $script:Gone.Add($item.Url)
                                [PSCustomObject]@{ Reference = $item.Reference; Success = $true; Error = $null }
                            }
                        }
                        function script:Invoke-EntraRequest {
                            param($Method, $Path)
                            if ($Method -eq 'DELETE') { $script:Gone.Add($Path) }
                            if ($Method -eq 'POST' -and $Path -like '*roleEligibilityScheduleRequests') {
                                $script:Gone.Add('RoleEligibilities-1')
                            }
                        }
                        $how = @{ ErrorAction = 'SilentlyContinue'; WarningAction = 'Continue' }
                        $result = Remove-EntraEnvironment -Force -SkipPermissionCheck -PassThru @how
                        [PSCustomObject]@{
                            Gone = @($script:Gone | ForEach-Object { ($_ -split '/')[-1] -replace '-1$' } |
                                    Sort-Object -Unique)
                            HasResult = $null -ne $result
                            Named = @($result.Skipped | Where-Object {
                                    $_.Outcome -eq 'Failed' -and "$($_.Detail)" -like '*HTTP 503*'
                                }).Count
                        }
                    } $Refused
                }).AddArgument($Refused)
            $output = @($runner.Invoke())[-1]

            $all = 'AdministrativeUnits', 'Applications', 'AuthenticationStrengths', 'ConditionalAccessPolicies',
            'Devices', 'DirectoryRoles', 'Groups', 'NamedLocations', 'RoleEligibilities', 'ServicePrincipals', 'Users'
            $output.HasResult | Should-BeTrue
            $output.Gone | Should-BeCollection @($all | Where-Object { $Stays -notcontains $_ })
            $warned = @($runner.Streams.Warning | Where-Object { "$_" -like '*HTTP 503*' })
            if ($Refused -eq 'nothing') {
                $warned | Should-BeCollection -Count 0
            } else {
                $warned.Count | Should-BeGreaterThan 0
                $output.Named | Should-BeGreaterThan 0
            }
        } finally {
            $runner.Commands.Clear()
            $runner.Streams.ClearStreams()
        }
    }
}
