#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The safeguards that exist because of a real run. A lab domain had two domain controllers
    registered and one of them had been switched off for three weeks. Automatic discovery
    handed back the dead one part way through a seed, so the first three steps succeeded and
    every step after them failed with the same error, twenty-five times for the service
    accounts alone, and the directory was left half built.

    The connection now picks a domain controller that actually answers, which is pinned here.
    Set-ADTestServerPin aims every later call at it, and Test-ADTestDirectoryReachable is how
    a run notices that it stopped answering.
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
            'Alive'
        )
    }
}


Describe 'Select-ADTestServer' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        # The process keeps an environment variable after the test, the file and the run.
        $script:SavedDnsDomain = $env:USERDNSDOMAIN
        InModuleScope TestEnvironment {
            # Only these two answer. The domain also registers a third that is switched off,
            # which is the case the whole function exists for.
            $script:Alive = @('pdc.contoso.com', 'dc03.contoso.com')
            Mock Get-ADDomain {
                if ($Server -and $script:Alive -notcontains $Server) {
                    throw 'Unable to find a default server with Active Directory Web Services running.'
                }
                [PSCustomObject]@{
                    DNSRoot = 'contoso.com'
                    PDCEmulator = 'pdc.contoso.com'
                    ReplicaDirectoryServers = @('dead.contoso.com', 'pdc.contoso.com', 'dc03.contoso.com')
                    ReadOnlyReplicaDirectoryServers = @()
                }
            }
        }
    }

    AfterEach {
        $env:USERDNSDOMAIN = $script:SavedDnsDomain
    }

    Context 'Parameter Validation' {

        It 'refuses a server name of only whitespace before asking any controller' {
            InModuleScope TestEnvironment {
                { Select-ADTestServer -Server '   ' } |
                    Should-Throw -FullyQualifiedErrorId 'ServerIsWhitespace,Select-ADTestServer'
                Should-Invoke Get-ADDomain -Times 0 -Exactly
            }
        }

        It 'treats an empty server name as none, and chooses one' {
            InModuleScope TestEnvironment {
                Select-ADTestServer -Server '' | Should-Be 'pdc.contoso.com'
            }
        }
    }

    Context 'Core Functionality' {

        It 'uses the server it was given' {
            InModuleScope TestEnvironment {
                Select-ADTestServer -Server 'dc03.contoso.com' | Should-Be 'dc03.contoso.com'
            }
        }

        It 'asks for and returns the named server without the whitespace around it' {
            InModuleScope TestEnvironment {
                Select-ADTestServer -Server '  dc03.contoso.com ' | Should-Be 'dc03.contoso.com'
                Should-Invoke Get-ADDomain -Times 1 -Exactly -ParameterFilter { $Server -ceq 'dc03.contoso.com' }
            }
        }

        It 'prefers the PDC emulator when nothing was asked for' {
            InModuleScope TestEnvironment {
                Select-ADTestServer | Should-Be 'pdc.contoso.com'
            }
        }

        It 'skips a registered controller that does not answer and returns one that does' {
            InModuleScope TestEnvironment {
                # The failure this was written for: the PDC itself is the dead one.
                $script:Alive = @('dc03.contoso.com')
                Select-ADTestServer | Should-Be 'dc03.contoso.com'
            }
        }

        It 'falls back to the DNS records when discovery itself cannot answer' {
            InModuleScope TestEnvironment {
                $script:Alive = @('dc03.contoso.com')
                Mock Get-ADDomain {
                    if (-not $Server -or $script:Alive -notcontains $Server) {
                        throw 'Unable to find a default server with Active Directory Web Services running.'
                    }
                    [PSCustomObject]@{ DNSRoot = 'contoso.com' }
                }
                Mock Resolve-DnsName {
                    @(
                        [PSCustomObject]@{ NameTarget = 'dead.contoso.com' }
                        [PSCustomObject]@{ NameTarget = 'dc03.contoso.com' }
                    )
                }
                $env:USERDNSDOMAIN = 'contoso.com'
                Select-ADTestServer | Should-Be 'dc03.contoso.com'
            }
        }
    }

    Context 'Error Handling' {

        It 'treats the silence of a server it was given as fatal rather than looking elsewhere' {
            InModuleScope TestEnvironment {
                # Somebody who names a domain controller means it, so falling back would be wrong.
                { Select-ADTestServer -Server 'dead.contoso.com' } |
                    Should-Throw -ExceptionMessage '*did not answer*'
            }
        }

        It 'says which controllers it tried when none of them answer' {
            InModuleScope TestEnvironment {
                $script:Alive = @()
                Mock Resolve-DnsName { @() }
                { Select-ADTestServer } | Should-Throw -ExceptionMessage '*None of the*answered*'
            }
        }
    }
}
