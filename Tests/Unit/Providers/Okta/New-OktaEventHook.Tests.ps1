#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The one piece of logic is the event list, which Okta takes as items. Okta also resolves the
    host of a hook, so the hooks point at one that exists.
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

Describe 'New-OktaEventHook' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection { @{ OrgUrl = 'https://trial-1.okta.com'; Prefix = 'OKTALAB' } }
            Mock Invoke-OktaRequest {
                if ($Method -eq 'GET') { return @() }
                return [PSCustomObject]@{ id = 'who1'; name = $Body.name; status = 'ACTIVE' }
            }
        }
    }

    Context 'Core Functionality' {

        It 'splits the event list and sends it as EVENT_TYPE items' {
            InModuleScope TestEnvironment {
                $null = New-OktaEventHook -HookName Lifecycle-Watcher -PassThru -Confirm:$false

                Should-Invoke Invoke-OktaRequest -Times 1 -Exactly -ParameterFilter {
                    $Method -eq 'POST' -and $Body.events.type -eq 'EVENT_TYPE' -and
                    @($Body.events.items).Count -eq 3
                }
            }
        }

        It 'points the hooks at a resolvable host, which Okta requires' {
            # Okta validates the hook URL and rejects a hostname that does not resolve, so the lab
            # domain cannot be used here even though everything else uses it.
            InModuleScope TestEnvironment {
                $r = New-OktaEventHook -PassThru -Confirm:$false
                $bad = @($r.Hooks | Where-Object { ([uri]$_.Uri).Host -ne 'example.com' })
                @($bad).Count | Should-Be 0
            }
        }
    }
}
