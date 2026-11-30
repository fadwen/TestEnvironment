#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Nothing here installs anything: both installers are mocked.

    A host has one installer or both, and which one is not the same on PowerShell 7 and on
    Windows PowerShell. Each test therefore decides for itself what Get-Command reports, so the
    same tests run on either edition, and the two installers are declared as empty functions
    first so that Pester has a command to attach each mock to where the real one is absent.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Install-TestRequiredModule' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            # The bodies only name the parameters, so that the analyzer does not report them unused.
            function script:Install-PSResource {
                [CmdletBinding()]
                param([string]$Name, [string]$Repository, [string]$Scope, [switch]$TrustRepository)
                $null = $Name, $Repository, $Scope, $TrustRepository
            }
            function script:Install-Module {
                [CmdletBinding()]
                param([string]$Name, [string]$Repository, [string]$Scope, [switch]$Force, [switch]$AllowClobber, [switch]$SkipPublisherCheck)
                $null = $Name, $Repository, $Scope, $Force, $AllowClobber, $SkipPublisherCheck
            }
            Mock Install-PSResource { }
            Mock Install-Module { }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment {
            Remove-Item -Path 'function:script:Install-PSResource', 'function:script:Install-Module' -ErrorAction SilentlyContinue
        }
    }

    Context 'Core Functionality' {

        It 'uses Install-PSResource where the host has it' {
            InModuleScope TestEnvironment {
                Mock Get-Command { [PSCustomObject]@{ Name = 'Install-PSResource' } } -ParameterFilter { $Name -eq 'Install-PSResource' }

                Install-TestRequiredModule -Name 'Example.Module' -Scope AllUsers -Confirm:$false -ErrorAction Stop

                Should-Invoke Install-PSResource -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'Example.Module' -and $Repository -eq 'PSGallery' -and $Scope -eq 'AllUsers' -and $TrustRepository
                }
                Should-Invoke Install-Module -Times 0 -Exactly
            }
        }

        It 'falls back to Install-Module where Install-PSResource does not exist' {
            InModuleScope TestEnvironment {
                Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Install-PSResource' }

                Install-TestRequiredModule -Name 'Example.Module' -Confirm:$false -ErrorAction Stop

                Should-Invoke Install-Module -Times 1 -Exactly -ParameterFilter {
                    $Name -eq 'Example.Module' -and $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force -and
                    $AllowClobber -and
                    -not $SkipPublisherCheck
                }
                Should-Invoke Install-PSResource -Times 0 -Exactly
            }
        }

        It 'passes -SkipPublisherCheck to Install-Module only' {
            InModuleScope TestEnvironment {
                Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Install-PSResource' }

                Install-TestRequiredModule -Name 'Example.Module' -SkipPublisherCheck -Confirm:$false -ErrorAction Stop

                Should-Invoke Install-Module -Times 1 -Exactly -ParameterFilter { $SkipPublisherCheck }
            }
        }

        It 'writes nothing to the pipeline' {
            InModuleScope TestEnvironment {
                Mock Get-Command { [PSCustomObject]@{ Name = 'Install-PSResource' } } -ParameterFilter { $Name -eq 'Install-PSResource' }
                Mock Install-PSResource { 'installer output' }

                $output = @(Install-TestRequiredModule -Name 'Example.Module' -Confirm:$false -ErrorAction Stop)

                $output.Count | Should-Be 0
            }
        }

        It 'installs nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                Mock Get-Command { [PSCustomObject]@{ Name = 'Install-PSResource' } } -ParameterFilter { $Name -eq 'Install-PSResource' }

                Install-TestRequiredModule -Name 'Example.Module' -WhatIf

                Should-Invoke Install-PSResource -Times 0 -Exactly
                Should-Invoke Install-Module -Times 0 -Exactly
            }
        }
    }

    Context 'Error Handling' {

        It 'ends with the installer''s own error when the installation fails' {
            InModuleScope TestEnvironment {
                Mock Get-Command { [PSCustomObject]@{ Name = 'Install-PSResource' } } -ParameterFilter { $Name -eq 'Install-PSResource' }
                Mock Install-PSResource { throw [System.InvalidOperationException]::new('The gallery could not be reached.') }

                { Install-TestRequiredModule -Name 'Example.Module' -Confirm:$false } |
                    Should-Throw -ExceptionType ([System.InvalidOperationException]) -ExceptionMessage '*gallery could not be reached*'
            }
        }
    }

    Context 'Parameter Validation' {

        It 'rejects a scope other than CurrentUser or AllUsers' {
            InModuleScope TestEnvironment {
                { Install-TestRequiredModule -Name 'Example.Module' -Scope 'Machine' } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Install-TestRequiredModule'
            }
        }
    }
}
