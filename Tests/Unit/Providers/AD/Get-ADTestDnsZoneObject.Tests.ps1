#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Tests for the lookup of the directory object behind a DNS zone. Its tag is what proves a zone is
    the seed's, so "there is no such zone" and "nobody could look" must not be confused: the first
    lets a teardown finish clean, the second may have left a zone behind.

    The errors below are the ones the real cmdlet gives on a domain controller.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Answers', 'Lookup', 'NewAnswer'
        )
    }
}


Describe 'Get-ADTestDnsZoneObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # What each partition answers with: nothing, a zone, or an error.
            $script:Answers = @{}
            Mock Get-ADObject {
                $answer = $script:Answers[($SearchBase -split ',')[0]]
                if ($answer -is [System.Management.Automation.ErrorRecord]) { throw $answer }
                $answer
            }
            $script:NewAnswer = {
                param([string]$Category, [string]$ErrorId)
                # The cmdlet's own name is part of the ID the real error carries.
                $fullId = "$ErrorId,Microsoft.ActiveDirectory.Management.Commands.GetADObject"
                [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new("Answered $Category"), $fullId, $Category, $null)
            }
            $script:Lookup = @{ ZoneName = 'zz-test-lab.contoso.com'; DomainDN = 'DC=contoso,DC=com'; ForestDN = 'DC=contoso,DC=com' }
        }
    }

    Context 'Core Functionality' {

        It 'finds the zone in <Partition>' -ForEach @(
            @{ Partition = 'DC=DomainDnsZones' }
            @{ Partition = 'DC=ForestDnsZones' }
            @{ Partition = 'CN=MicrosoftDNS' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Partition = $Partition } {
                param($Partition)
                $script:Answers[$Partition] = [PSCustomObject]@{ adminDescription = "Found in $Partition" }
                $lookup = $script:Lookup

                (Get-ADTestDnsZoneObject @lookup).adminDescription | Should-Be "Found in $Partition"
            }
        }

        It 'returns nothing when the controller holds <Case>' -ForEach @(
            @{ Case = 'every partition and none has the zone'; Category = ''; ErrorId = '' }
            @{ Case = 'no such partition'; Category = 'ObjectNotFound'; ErrorId = 'ActiveDirectoryCmdlet:ADIdentityNotFoundException' }
            @{ Case = 'no partition the search base belongs to'; Category = 'InvalidArgument'; ErrorId = 'ActiveDirectoryCmdlet:System.ArgumentException' }
            @{ Case = 'a referral to another server'; Category = 'ResourceUnavailable'; ErrorId = 'ActiveDirectoryServer:8235' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Category = $Category; ErrorId = $ErrorId } {
                param($Category, $ErrorId)
                if ($Category) {
                    foreach ($partition in 'DC=DomainDnsZones', 'DC=ForestDnsZones', 'CN=MicrosoftDNS') {
                        $script:Answers[$partition] = & $script:NewAnswer $Category $ErrorId
                    }
                }
                $lookup = $script:Lookup

                @(Get-ADTestDnsZoneObject @lookup) | Should-BeNull
                Should-Invoke Get-ADObject -Times 3 -Exactly
            }
        }

        It 'returns a zone that another partition holds when one could not be searched' {
            InModuleScope TestEnvironment {
                $script:Answers['DC=DomainDnsZones'] = & $script:NewAnswer 'ResourceUnavailable' 'ActiveDirectoryServer:0'
                $script:Answers['DC=ForestDnsZones'] = [PSCustomObject]@{ adminDescription = 'Found' }
                $lookup = $script:Lookup

                (Get-ADTestDnsZoneObject @lookup).adminDescription | Should-Be 'Found'
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the first error when <Partition> could not be searched and the others hold no such zone' -ForEach @(
            @{ Partition = 'DC=DomainDnsZones' }
            @{ Partition = 'DC=ForestDnsZones' }
            @{ Partition = 'CN=MicrosoftDNS' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Partition = $Partition } {
                param($Partition)
                $script:Answers[$Partition] = & $script:NewAnswer 'ResourceUnavailable' 'ActiveDirectoryServer:0'
                $lookup = $script:Lookup

                { Get-ADTestDnsZoneObject @lookup } | Should-Throw -ExceptionMessage 'Answered ResourceUnavailable'
                Should-Invoke Get-ADObject -Times 3 -Exactly
            }
        }
    }
}
