#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Stubs/Add-ADTestStubPath.ps1')

    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'FoundDN'
        )
    }
}


Describe 'Get-ADTestEdgeObject' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
        }
    }

    Context 'Core Functionality' {

        It 'returns the object <DN>' -ForEach @(
            @{ DN = 'CN=One,OU=EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
            @{ DN = 'CN=One,OU=Kerberos,ou=edgecases,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ DN = $DN } {
                param($DN)
                $script:FoundDN = $DN
                Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = $script:FoundDN } }

                (Get-ADTestEdgeObject -SamAccountName 'One').DistinguishedName | Should-Be $DN
                Should-Invoke Get-ADObject -Times 1 -Exactly -ParameterFilter {
                    $Filter -eq "SamAccountName -eq 'One'" -and -not $SearchBase
                }
            }
        }

        It 'returns nothing when no object has the name' {
            InModuleScope TestEnvironment {
                Mock Get-ADObject { }

                @(Get-ADTestEdgeObject -SamAccountName 'One') | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses the object <DN>' -ForEach @(
            @{ DN = 'CN=One,CN=Users,DC=contoso,DC=com' }
            @{ DN = 'CN=One,OU=Groups,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
            @{ DN = 'CN=One,OU=My EdgeCases,OU=ZZ-TEST-TestData,DC=contoso,DC=com' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ DN = $DN } {
                param($DN)
                $script:FoundDN = $DN
                Mock Get-ADObject { [PSCustomObject]@{ DistinguishedName = $script:FoundDN } }

                { Get-ADTestEdgeObject -SamAccountName 'One' } |
                    Should-Throw -FullyQualifiedErrorId 'ADTestEdgeObjectNotOwned,*' -ExceptionMessage "*'$DN'*"
            }
        }

        It 'passes on the failure of the search' {
            InModuleScope TestEnvironment {
                Mock Get-ADObject { Write-Error 'The server is not operational.' }

                { Get-ADTestEdgeObject -SamAccountName 'One' -ErrorAction SilentlyContinue } |
                    Should-Throw -ExceptionMessage 'The server is not operational.'
            }
        }
    }
}
