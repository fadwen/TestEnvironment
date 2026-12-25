#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A rule names its transports by primary key, so the transport has to exist first and a
    re-run has to find it rather than make another. Both are pinned, with the flags a report
    has to show.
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

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Bodies', 'TestOrder'
        )
    }
}


Describe 'New-AuthentikNotificationRule' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Get-AuthentikSeededObject { @() }

            $script:TestOrder = [System.Collections.Generic.List[string]]::new()
            $script:Bodies = @{}
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'POST') {
                    $script:TestOrder.Add($Path)
                    $script:Bodies[$Body.name] = $Body
                    return [PSCustomObject]@{ pk = "pk-$($Body.name)"; name = $Body.name }
                }
                return $null
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the transport before the rule that references it' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikNotificationRule -RuleName 'Alert Relay' -PassThru -Confirm:$false

                $r.CreatedRules | Should-Be 1
                $r.TransportsCreated | Should-Be 1
                $script:TestOrder | Should-BeCollection @('/events/transports/', '/events/rules/')
                $script:Bodies['ZZ-TEST-Alert Relay'].transports | Should-BeCollection @('pk-ZZ-TEST-Alert Webhook')
                $script:Bodies['ZZ-TEST-Alert Relay'].severity | Should-Be 'alert'
                $script:Bodies['ZZ-TEST-Alert Webhook'].send_once | Should-BeTrue
                $script:Bodies['ZZ-TEST-Alert Webhook'].mode | Should-Be 'webhook'
            }
        }

        It 'reuses a transport that already exists' {
            InModuleScope TestEnvironment {
                Mock Get-AuthentikSeededObject {
                    if ($Type -eq 'NotificationTransports') { return @([PSCustomObject]@{ pk = 'existing-t'; name = 'ZZ-TEST-Lifecycle Webhook' }) }
                    @()
                }

                $r = New-AuthentikNotificationRule -RuleName 'Lifecycle Watcher' -PassThru -Confirm:$false

                $r.TransportsCreated | Should-Be 0
                $script:Bodies['ZZ-TEST-Lifecycle Watcher'].transports | Should-BeCollection @('existing-t')
            }
        }

        It 'creates both rules and both transports by default' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikNotificationRule -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikNotificationRuleResult'
                @($r.Rules) | Should-All { $_ | Should-HaveType 'AuthentikNotificationRule' }
                $r.CreatedRules | Should-Be 2
                $r.TransportsCreated | Should-Be 2
            }
        }
    }
}
