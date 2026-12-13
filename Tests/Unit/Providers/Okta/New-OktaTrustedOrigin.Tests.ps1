#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The one piece of logic is the scope list. One that did not split would be a single scope Okta
    does not know. Every origin stays under a reserved domain.
#>

BeforeAll {
    $script:ModuleRoot = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))))
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'New-OktaTrustedOrigin' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'tos1'; name = $Body.name }
            }
        }
    }

    Context 'Core Functionality' {

        It 'splits the scope list into separate scope objects' {
            # One origin has both scopes and one has only CORS, so a split that silently produced
            # one scope for both would still look plausible.
            InModuleScope TestEnvironment {
                $null = New-OktaTrustedOrigin -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and @($Body.scopes).Count -eq 2 -and
                    @($Body.scopes | ForEach-Object { $_.type }) -contains 'REDIRECT'
                }
                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and @($Body.scopes).Count -eq 1
                }
            }
        }

        It 'keeps origins under a reserved domain' -Tag 'Safety' {
            # A trusted origin naming a domain somebody else controls is a real security finding.
            InModuleScope TestEnvironment {
                $r = New-OktaTrustedOrigin -PassThru -Confirm:$false
                $bad = @($r.Origins | Where-Object { ([uri]$_.Origin).Host -notlike '*example.com' })
                @($bad).Count | Should-Be 0
            }
        }
    }
}
