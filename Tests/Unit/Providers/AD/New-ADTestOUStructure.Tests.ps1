#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    New-ADTestOUStructure creates the tree everything else is placed in. A part of it that failed
    has to reach New-ADEnvironment under the name every step uses for its failures.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-ADTestOUStructure' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Get-ADTestDomain { @{ DNSName = 'lab.local'; DomainName = 'lab.local'; DomainDN = 'DC=lab,DC=local' } }
            Mock New-ADTestOU { [PSCustomObject]@{ Action = 'Created'; Message = '' } }
        }
    }

    Context 'Core Functionality' {

        It 'reports no error for a tree that was created' {
            InModuleScope TestEnvironment {
                $r = New-ADTestOUStructure -PassThru -Confirm:$false
                $r | Should-HaveType 'ADTestOUStructureResult'

                $r.Created | Should-ContainCollection @('Devices\Printers')
                @($r.Errors) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'passes on an error from further down the pipeline as that error, not as its own' {
            InModuleScope TestEnvironment {
                $caught = $null
                try {
                    New-ADTestOUStructure -PassThru -Confirm:$false | ForEach-Object { throw 'consumer failed' }
                } catch {
                    $caught = $_
                }

                $caught | Should-NotBeNull
                $caught.Exception.Message | Should-Be 'consumer failed'
            }
        }

        It 'returns an OU that failed in Errors as well as in Failed' {
            InModuleScope TestEnvironment {
                Mock New-ADTestOU -ParameterFilter { $Name -eq 'Printers' } { [PSCustomObject]@{ Action = 'Failed'; Message = 'access denied' } }

                $r = New-ADTestOUStructure -PassThru -Confirm:$false

                @($r.Errors) | Should-BeCollection @('Devices\Printers: access denied')
                @($r.Failed) | Should-BeCollection @('Devices\Printers: access denied')
            }
        }

        It 'names the root OU and the reason when the root cannot be created' {
            InModuleScope TestEnvironment {
                Mock New-ADTestOU -ParameterFilter { $Path -eq 'DC=lab,DC=local' } {
                    [PSCustomObject]@{ Action = 'Failed'; Message = 'access denied' }
                }

                $r = New-ADTestOUStructure -PassThru -Confirm:$false

                @($r.Failed) | Should-ContainCollection @("$($script:ADTestRootName): access denied")
            }
        }
    }
}
