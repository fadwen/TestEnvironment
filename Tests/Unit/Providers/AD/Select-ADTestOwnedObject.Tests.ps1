#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Select-ADTestOwnedObject is the ownership proof every AD teardown sweep and the verifier
    pipe their directory reads through: it keeps the objects that carry the seed tag in
    adminDescription and names each one it leaves alone. Its callers pipe Get-ADUser,
    Get-ADComputer and Get-ADGroup into it, one object at a time, so the piped call and a
    call that passes the same objects as -InputObject have to give the same answer (TST-44).
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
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
            'Read'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}

Describe 'Select-ADTestOwnedObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The default prefix, as a connection made without -Prefix would leave it.
            $script:ADConnection = $null
            $tag = (Get-ADTestSeedMarker).Tag
            # What Get-ADGroup -Properties adminDescription emits: one object per group.
            $script:Read = @(
                [PSCustomObject]@{ Name = 'ZZ-TEST-Sales'; DistinguishedName = 'CN=ZZ-TEST-Sales,OU=Groups'; adminDescription = $tag }
                [PSCustomObject]@{
                    Name = 'ZZ-TEST-By Hand'
                    DistinguishedName = 'CN=ZZ-TEST-By Hand,OU=Groups'
                    adminDescription = $null
                }
                [PSCustomObject]@{ Name = 'ZZ-TEST-Finance'; DistinguishedName = 'CN=ZZ-TEST-Finance,OU=Groups'; adminDescription = $tag }
                [PSCustomObject]@{ Name = 'Other Tag'; DistinguishedName = 'CN=Other Tag,OU=Groups'; adminDescription = 'CONTOSO-seed' }
            )
        }
    }

    Context 'Core Functionality' {

        It 'keeps the tagged objects, in order, whether they are piped or passed by parameter' {
            InModuleScope TestEnvironment {
                $piped = @($script:Read | Select-ADTestOwnedObject -Kind group -WarningAction SilentlyContinue)
                $byParameter = @(Select-ADTestOwnedObject -InputObject $script:Read -Kind group -WarningAction SilentlyContinue)

                $piped | Should-BeCollection -Count 2
                $piped[0].Name | Should-Be 'ZZ-TEST-Sales'
                $piped[1].Name | Should-Be 'ZZ-TEST-Finance'
                $byParameter | Should-BeCollection -Count 2
                $byParameter[0].Name | Should-Be 'ZZ-TEST-Sales'
                $byParameter[1].Name | Should-Be 'ZZ-TEST-Finance'
            }
        }

        It 'names each object it leaves alone, once, whether they are piped or passed by parameter' {
            InModuleScope TestEnvironment {
                $pipedWarnings = $null
                $null = $script:Read | Select-ADTestOwnedObject -Kind group -WarningVariable pipedWarnings -WarningAction SilentlyContinue
                $parameterWarnings = $null
                $null = Select-ADTestOwnedObject -InputObject $script:Read -Kind group -WarningVariable parameterWarnings -WarningAction SilentlyContinue

                @($pipedWarnings) | Should-BeCollection -Count 2
                "$(@($pipedWarnings)[0])" | Should-BeLikeString "*group 'ZZ-TEST-By Hand'*"
                "$(@($pipedWarnings)[1])" | Should-BeLikeString "*group 'Other Tag'*"
                @($parameterWarnings) | Should-BeCollection -Count 2
                "$(@($parameterWarnings)[0])" | Should-BeLikeString "*group 'ZZ-TEST-By Hand'*"
                "$(@($parameterWarnings)[1])" | Should-BeLikeString "*group 'Other Tag'*"
            }
        }

        It 'passes over a null where a read returned nothing' {
            InModuleScope TestEnvironment {
                @($null | Select-ADTestOwnedObject -Kind group) | Should-BeCollection -Count 0
                @(Select-ADTestOwnedObject -InputObject $null -Kind group) | Should-BeCollection -Count 0
            }
        }
    }
}
