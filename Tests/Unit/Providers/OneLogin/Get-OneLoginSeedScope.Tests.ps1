#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Which roles and groups the chosen tiers will hold, so that the seed creates no role or group
    that nobody is in: an empty one could never be proved afterwards.

    Nothing is mocked. The function reads the module's own seed files and makes no request, so a
    role in the data that has no Core member fails here. SeedData.Tests.ps1 holds both roles and
    groups to that.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OneLoginSeedScope' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'with every tier, covers every role and group the data declares; with Bulk alone, none' {
            # Bulk people are unlicensed and hold no roles, and every role and group has a Core member,
            # so a Bulk-only seed creates no role at all rather than creating one it could never prove.
            InModuleScope TestEnvironment {
                $data = Get-OneLoginDataPath
                $roles = @(Import-Csv -LiteralPath (Join-Path -Path $data -ChildPath 'OneLoginRoles.csv') -Encoding UTF8).Key
                $groups = @(Import-Csv -LiteralPath (Join-Path -Path $data -ChildPath 'OneLoginGroups.csv') -Encoding UTF8).Key

                $all = Get-OneLoginSeedScope
                $all | Should-HaveType 'OneLoginSeedScope'
                @($roles | Where-Object { -not $all.Roles.Contains($_) }) | Should-BeCollection -Count 0
                @($groups | Where-Object { -not $all.Groups.Contains($_) }) | Should-BeCollection -Count 0

                $core = Get-OneLoginSeedScope -Tier Core
                $core.Roles.Count | Should-Be $roles.Count

                (Get-OneLoginSeedScope -Tier Bulk).Roles.Count | Should-Be 0
            }
        }
    }
}
