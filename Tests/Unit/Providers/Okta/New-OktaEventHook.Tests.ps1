#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one piece of logic is the event list, which Okta takes as items. Okta also resolves the
    host of a hook, so the hooks point at one that exists.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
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
                $r | Should-HaveType 'OktaEventHookResult'
                @($r.Hooks)[0] | Should-HaveType 'OktaEventHook'
                $bad = @($r.Hooks | Where-Object { ([uri]$_.Uri).Host -ne 'example.com' })
                @($bad).Count | Should-Be 0
            }
        }
    }

    Context 'Error Handling' {

        BeforeEach {
            InModuleScope TestEnvironment {
                Mock Get-OktaConnection {
                    @{
                        OrgUrl = 'https://trial-1.okta.com'; Prefix = 'ZZ-TEST'; SeedMarker = '[ZZ-TEST-seed]'
                    }
                }
                Mock Get-OktaSeededGroup {
                    $groupFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaGroups.csv'
                    foreach ($row in (Import-Csv -LiteralPath $groupFile -Encoding UTF8)) {
                        [PSCustomObject]@{
                            id = "g-$($row.Name)"
                            profile = [PSCustomObject]@{ name = "ZZ-TEST-$($row.DisplayName)" }
                        }
                    }
                }
                Mock Invoke-OktaPendingCleanupRequest { }
                Mock Invoke-OktaRequest {
                    if ($Method -eq 'GET') {
                        return [PSCustomObject]@{ id = 'x1'; name = 'ZZ-TEST-Group-Watcher' }
                    }
                }
            }
        }

        It 'leaves an object of somebody else as it is and says so' {
            # Select-OktaSeededObject refuses the name. Reusing the object would make it
            # teardown's to delete, and its endpoint and events would be overwritten.
            InModuleScope TestEnvironment {
                $stepArgs = @{ HookName = 'Group-Watcher'; PassThru = $true; Confirm = $false }
                $output = @(New-OktaEventHook @stepArgs -ErrorAction Continue 2>&1)
                $failures = @($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
                $result = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] })

                Should-NotInvoke Invoke-OktaRequest -ParameterFilter { $Method -ne 'GET' }
                Should-NotInvoke Invoke-OktaPendingCleanupRequest
                $failures | Should-BeCollection -Count 1
                $failures[0].ToString() |
                    Should-BeLikeString "*'ZZ-TEST-Group-Watcher'*was not created by the seed*"
                $result | Should-BeCollection -Count 1
                @($result[0].Errors) | Should-BeCollection -Count 1
            }
        }
    }
}
