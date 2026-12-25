#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Connect-ADEnvironment checks -Server before it does anything else. Once the check lived only
    in Select-ADTestServer, a value of only whitespace got past the RSAT import and the elevation
    check and dropped the connection already in place, and the refusal reached the caller
    rewrapped as "Could not reach a domain". These tests pin that it is refused first, with its
    own error, and that only the trimmed name is passed on.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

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
            'TestExistingConnection', 'TestSavedADRootName'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'Connect-ADEnvironment' -Tag 'Unit', 'Public', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestSavedADRootName = $script:ADTestRootName
            $script:TestExistingConnection = [PSCustomObject]@{ PSTypeName = 'ADEnvironmentConnection'; Server = 'dc00.contoso.com' }
            $script:ADConnection = $script:TestExistingConnection

            Mock Write-Verbose { }
            Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Windows' } }
            Mock Get-Module { [PSCustomObject]@{ Name = 'Loaded' } }
            Mock Import-Module { }
            Mock Install-ADTestRsatFeature { $true }
            Mock Test-ADTestAdministrator { $true }
            Mock Select-ADTestServer { 'dc01.contoso.com' }
            Mock Get-ADDomain {
                [PSCustomObject]@{
                    DNSRoot = 'contoso.com'
                    DistinguishedName = 'DC=contoso,DC=com'
                    Forest = 'contoso.com'
                    NetBIOSName = 'CONTOSO'
                }
            }
            Mock Get-ADTestDataPath { 'C:\Data' }
            Mock Set-ADTestServerPin { }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment {
            $script:ADTestRootName = $script:TestSavedADRootName
        }
    }

    Context 'Parameter Validation' {
        It 'refuses a -Server of only whitespace before RSAT, elevation or the domain is touched' {
            InModuleScope TestEnvironment {
                { Connect-ADEnvironment -Server '   ' -InstallRsat } |
                    Should-Throw -FullyQualifiedErrorId 'ServerIsWhitespace,Connect-ADEnvironment'

                Should-Invoke -CommandName Get-TestRuntime -Times 0 -Exactly
                Should-Invoke -CommandName Get-Module -Times 0 -Exactly
                Should-Invoke -CommandName Import-Module -Times 0 -Exactly
                Should-Invoke -CommandName Install-ADTestRsatFeature -Times 0 -Exactly
                Should-Invoke -CommandName Test-ADTestAdministrator -Times 0 -Exactly
                Should-Invoke -CommandName Select-ADTestServer -Times 0 -Exactly
                Should-Invoke -CommandName Get-ADDomain -Times 0 -Exactly
            }
        }

        It 'leaves the existing connection in place when it refuses a -Server of only whitespace' {
            InModuleScope TestEnvironment {
                { Connect-ADEnvironment -Server "`t " } |
                    Should-Throw -FullyQualifiedErrorId 'ServerIsWhitespace,Connect-ADEnvironment'

                $script:ADConnection | Should-BeSame $script:TestExistingConnection
            }
        }
    }

    Context 'Core Functionality' {
        It 'passes a named server on without the whitespace around it' {
            InModuleScope TestEnvironment {
                $connection = Connect-ADEnvironment -Server '  dc01.contoso.com ' -PassThru

                Should-Invoke -CommandName Select-ADTestServer -Times 1 -Exactly -ParameterFilter {
                    [string]::Equals($Server, 'dc01.contoso.com', [System.StringComparison]::Ordinal)
                }
                $connection.Server | Should-Be 'dc01.contoso.com'
            }
        }

        It 'passes no name on when -Server is omitted, so the provider chooses' {
            InModuleScope TestEnvironment {
                $null = Connect-ADEnvironment

                Should-Invoke -CommandName Select-ADTestServer -Times 1 -Exactly -ParameterFilter {
                    [string]::IsNullOrEmpty($Server)
                }
            }
        }
    }
}
