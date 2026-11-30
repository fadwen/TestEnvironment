#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The decision is a pure function so that it can be tested on both editions and without
    touching ServicePointManager, which is process-wide.

    The case that matters is SystemDefault. Its numeric value is 0, so the earlier code, which
    tested for the Tls12 bit and added it with -bor, turned "the operating system chooses" into
    "TLS 1.2 only" for the whole session on every current Windows.
#>

BeforeDiscovery {
    $script:Cases = @(
        @{ Name = 'SystemDefault'; Current = 'SystemDefault'; Expected = 'SystemDefault' }
        @{ Name = 'Ssl3, Tls'; Current = 'Ssl3, Tls'; Expected = 'Ssl3, Tls, Tls12' }
        @{ Name = 'Tls'; Current = 'Tls'; Expected = 'Tls, Tls12' }
        @{ Name = 'Tls, Tls11'; Current = 'Tls, Tls11'; Expected = 'Tls, Tls11, Tls12' }
        @{ Name = 'Tls12'; Current = 'Tls12'; Expected = 'Tls12' }
        @{ Name = 'Tls11, Tls12'; Current = 'Tls11, Tls12'; Expected = 'Tls11, Tls12' }
        # A session restricted to something newer already reaches the providers and is not loosened.
        @{ Name = 'Tls13'; Current = 'Tls13'; Expected = 'Tls13' }
        @{ Name = 'Tls11, Tls13'; Current = 'Tls11, Tls13'; Expected = 'Tls11, Tls13' }
        @{ Name = 'Tls12, Tls13'; Current = 'Tls12, Tls13'; Expected = 'Tls12, Tls13' }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Resolve-TestSecurityProtocol' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'resolves <Name> to <Expected>' -ForEach $script:Cases {
            InModuleScope TestEnvironment -Parameters @{ Current = $Current; Expected = $Expected } {
                $result = Resolve-TestSecurityProtocol -Current ([System.Net.SecurityProtocolType]$Current)

                $result | Should-HaveType ([System.Net.SecurityProtocolType])
                $result | Should-Be ([System.Net.SecurityProtocolType]$Expected)
            }
        }

        It 'returns SystemDefault as the value 0, not as Tls12' {
            InModuleScope TestEnvironment {
                $result = Resolve-TestSecurityProtocol -Current ([System.Net.SecurityProtocolType]::SystemDefault)

                [int]$result | Should-Be 0
            }
        }

        It 'does not change ServicePointManager' {
            $before = [System.Net.ServicePointManager]::SecurityProtocol

            InModuleScope TestEnvironment {
                $null = Resolve-TestSecurityProtocol -Current ([System.Net.SecurityProtocolType]'Ssl3, Tls')
            }

            [System.Net.ServicePointManager]::SecurityProtocol | Should-Be $before
        }
    }

    Context 'Parameter Validation' {

        It 'requires -Current' {
            InModuleScope TestEnvironment {
                $command = Get-Command -Name Resolve-TestSecurityProtocol
                $attribute = $command.Parameters['Current'].Attributes |
                    Where-Object -FilterScript { $_ -is [System.Management.Automation.ParameterAttribute] }

                $attribute.Mandatory | Should-BeTrue
            }
        }

        It 'rejects a value that is not a security protocol' {
            InModuleScope TestEnvironment {
                { Resolve-TestSecurityProtocol -Current 'NotAProtocol' } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentTransformationError,Resolve-TestSecurityProtocol'
            }
        }
    }
}
