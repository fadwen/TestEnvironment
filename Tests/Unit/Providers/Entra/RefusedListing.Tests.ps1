#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A listing that Graph refused, in the Entra seed steps that look before they create. Entra does not
    require a display name to be unique, so a step that takes the refused listing for an empty tenant
    creates everything a second time.

    The caller passes -ErrorAction SilentlyContinue and has no try, where PowerShell steps over a throw and
    goes on with the next statement. Pester runs every test inside a try, where that cannot show, so each
    call has a runspace of its own. A mock does not reach it, so the functions that reach Graph are
    replaced in its own copy of the module.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path $PSScriptRoot -Parent
    foreach ($level in 1..3) { $script:ModuleRoot = Split-Path -Path $script:ModuleRoot -Parent }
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
        $manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
        $runner = [powershell]::Create()
        try {
            $null = $runner.AddScript({
                    param($Manifest, $Step, $Refused, $From)
                    Import-Module -Name $Manifest
                    & (Get-Module -Name TestEnvironment) {
                        param($Step, $Refused, $From)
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
                }).AddArgument($manifest).AddArgument($Step).AddArgument($Refused).AddArgument($From)
            $output = @($runner.Invoke())

            $output | Should-BeCollection @('written: 0')
            $runner.Streams.Error | Should-BeCollection -Count 1
            "$($runner.Streams.Error[0])" | Should-Be 'Graph refused the listing: HTTP 503'
        } finally {
            $runner.Dispose()
        }
    }
}
