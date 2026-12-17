#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The directory clears managedBy and manager when the account they name is deleted. These cover the
    function that writes them back on objects that exist: which objects it writes, that it never
    writes one the seed did not make, and that a failure comes back as data whatever the preference.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Root', 'Rows', 'UpdateArgs', 'Written'
        )
    }
}

Describe 'Update-ADTestOwner' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Root = 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            Mock Get-ADUser {
                [PSCustomObject]@{ Name = 'Ada Byron'; DistinguishedName = "CN=Ada Byron,OU=Users,$($script:Root)"; adminDescription = 'ZZ-TEST-seed' }
                [PSCustomObject]@{ Name = 'Real Person'; DistinguishedName = "CN=Real Person,OU=Users,$($script:Root)"; adminDescription = $null }
            }
            Mock Get-ADObject {
                $object = {
                    param($Name, $Owner, $Tag)
                    [PSCustomObject]@{
                        Name = $Name; DistinguishedName = "CN=$Name,OU=Devices,$($script:Root)"
                        managedBy = $Owner; manager = $Owner; adminDescription = $Tag
                    }
                }
                & $object 'ZZ-TEST-WS-01' $null 'ZZ-TEST-seed'
                & $object 'ZZ-TEST-WS-02' "CN=Ada Byron,OU=Users,$($script:Root)" 'ZZ-TEST-seed'
                & $object 'ZZ-TEST-WS-03' "CN=Somebody,OU=Users,$($script:Root)" 'ZZ-TEST-seed'
                & $object 'ZZ-TEST-WS-04' $null $null
                & $object 'ZZ-TEST-WS-05' $null 'ZZ-TEST-seed'
                & $object 'ZZ-TEST-WS-06' $null 'ZZ-TEST-seed'
                & $object 'ZZ-TEST-WS-07' $null 'ZZ-TEST-seed'
            }
            $script:Written = [System.Collections.Generic.List[string]]::new()
            Mock Set-ADObject {
                $attribute = @($Replace.Keys)[0]
                $script:Written.Add("$Identity|$attribute|$($Replace[$attribute])")
            }
            $script:Rows = @(
                # None, the right one, another one, not the seed's, no owner in the data, an owner
                # who is not seeded, an owner without the tag, and an object that does not exist.
                [PSCustomObject]@{ Label = 'WS-01'; Name = 'ZZ-TEST-WS-01'; Owner = 'CN=Ada Byron' }
                [PSCustomObject]@{ Label = 'WS-02'; Name = 'ZZ-TEST-WS-02'; Owner = 'Ada Byron' }
                [PSCustomObject]@{ Label = 'WS-03'; Name = 'ZZ-TEST-WS-03'; Owner = 'Ada Byron' }
                [PSCustomObject]@{ Label = 'WS-04'; Name = 'ZZ-TEST-WS-04'; Owner = 'Ada Byron' }
                [PSCustomObject]@{ Label = 'WS-05'; Name = 'ZZ-TEST-WS-05'; Owner = '' }
                [PSCustomObject]@{ Label = 'WS-06'; Name = 'ZZ-TEST-WS-06'; Owner = 'Nobody' }
                [PSCustomObject]@{ Label = 'WS-07'; Name = 'ZZ-TEST-WS-07'; Owner = 'Real Person' }
                [PSCustomObject]@{ Label = 'WS-08'; Name = 'ZZ-TEST-WS-08'; Owner = 'Ada Byron' }
            )
            $script:UpdateArgs = @{ Row = $script:Rows; ObjectClass = 'computer'; Container = 'Devices' }
        }
    }

    Context 'Core Functionality' {

        It 'writes only the seeded objects whose owner differs from the data, under <Attribute>' -ForEach @(
            @{ Attribute = 'managedBy' }
            @{ Attribute = 'manager' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Attribute = $Attribute } {
                param($Attribute)
                $ownerUpdate = Update-ADTestOwner @UpdateArgs -Attribute $Attribute

                $ownerUpdate | Should-HaveType 'ADTestOwnerUpdate'
                $ownerUpdate.Updated -join ',' | Should-Be 'WS-01,WS-03'
                $ownerUpdate.Failures | Should-BeCollection -Count 0
                $script:Written | Should-BeCollection -Count 2
                $script:Written[0] | Should-Be ("CN=ZZ-TEST-WS-01,OU=Devices,$($script:Root)|$Attribute|" +
                    "CN=Ada Byron,OU=Users,$($script:Root)")
            }
        }

        It 'searches under the seed OU only, once for the objects and once for the people' {
            InModuleScope TestEnvironment {
                $null = Update-ADTestOwner @UpdateArgs

                Should-Invoke Get-ADObject -Times 1 -Exactly -ParameterFilter {
                    $SearchBase -eq "OU=Devices,$($script:Root)" -and $LDAPFilter -eq '(objectClass=computer)'
                }
                Should-Invoke Get-ADObject -Times 1 -Exactly
                Should-Invoke Get-ADUser -Times 1 -Exactly -ParameterFilter { $SearchBase -eq "OU=Users,$($script:Root)" }
                Should-Invoke Get-ADUser -Times 1 -Exactly
            }
        }

        It 'writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $ownerUpdate = Update-ADTestOwner @UpdateArgs -WhatIf

                $ownerUpdate.Updated | Should-BeCollection -Count 0
                Should-NotInvoke Set-ADObject
            }
        }
    }

    Context 'Error Handling' {

        It 'says nothing when the OU does not exist yet' {
            InModuleScope TestEnvironment {
                Mock Get-ADObject {
                    throw [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new('Directory object not found'), 'NoBase',
                        [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                }

                $ownerUpdate = Update-ADTestOwner @UpdateArgs -ErrorAction Stop

                $ownerUpdate.Updated | Should-BeCollection -Count 0
                $ownerUpdate.Failures | Should-BeCollection -Count 0
            }
        }

        It 'gives back one failure and writes nothing when the search for <Of> failed' -ForEach @(
            @{ Of = 'objects'; Command = 'Get-ADObject' }
            @{ Of = 'people'; Command = 'Get-ADUser' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command } {
                param($Command)
                Mock $Command { throw 'The server is not operational' }

                $ownerUpdate = Update-ADTestOwner @UpdateArgs -ErrorAction Stop

                $ownerUpdate.Failures | Should-BeCollection -Count 1
                $ownerUpdate.Failures[0].Exception.Message | Should-BeLikeString '*OU=Devices: The server is not operational'
                Should-NotInvoke Set-ADObject
            }
        }

        It 'goes on with the next object when one is refused, under <Preference>' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Set-ADObject { throw 'Access is denied' } -ParameterFilter { $Identity -like 'CN=ZZ-TEST-WS-01,*' }

                $output = @(Update-ADTestOwner @UpdateArgs -ErrorAction $Preference 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Updated -join ',' | Should-Be 'WS-03'
                $output[0].Failures | Should-BeCollection -Count 1
                $output[0].Failures[0].Exception.Message | Should-Be 'Managed by error for WS-01: Access is denied'
            }
        }
    }
}
