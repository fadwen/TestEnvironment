#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The orchestrator's job is ordering and honesty. Groups must exist before users join
    them and applications before policies bind to them, so the order is asserted rather than
    assumed. And a step that returned an object full of errors has not succeeded, whatever
    the absence of an exception suggests, so the failure count is asserted against the Errors
    property. The backstop mock is the reason this suite can never reach an instance: a step
    added later and left unmocked throws rather than calling out.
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
            'StepOrder'
        )
    }
}


Describe 'New-AuthentikEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{ BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'; Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]' }
            }
            Mock Write-TestMessage { }
            Mock Write-TestInformation { }
            Mock Test-AuthentikPrerequisite { $true }

            $script:StepOrder = [System.Collections.Generic.List[string]]::new()
            Mock New-AuthentikGroup { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ CreatedGroups = 9; UpdatedGroups = 0; Errors = @() } }
            Mock New-AuthentikUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ CreatedUsers = 10; UpdatedUsers = 0; Errors = @() } }
            Mock New-AuthentikRole { $script:StepOrder.Add('Roles'); [PSCustomObject]@{ CreatedRoles = 3; GroupsAssigned = 2; Errors = @() } }
            Mock New-AuthentikApplication { $script:StepOrder.Add('Applications'); [PSCustomObject]@{ CreatedApplications = 9; ProvidersCreated = 8; Errors = @() } }
            Mock New-AuthentikOutpost { $script:StepOrder.Add('Outposts'); [PSCustomObject]@{ CreatedOutposts = 3; Errors = @() } }
            Mock New-AuthentikFlow { $script:StepOrder.Add('Flows'); [PSCustomObject]@{ CreatedFlows = 3; StagesCreated = 6; ProvidersUpdated = 3; Errors = @() } }
            Mock New-AuthentikScopeMapping { $script:StepOrder.Add('ScopeMappings'); [PSCustomObject]@{ CreatedMappings = 3; ProvidersUpdated = 2; Errors = @() } }
            Mock New-AuthentikEntitlement { $script:StepOrder.Add('Entitlements'); [PSCustomObject]@{ CreatedEntitlements = 6; Errors = @() } }
            Mock New-AuthentikPolicy { $script:StepOrder.Add('Policies'); [PSCustomObject]@{ CreatedPolicies = 7; BindingsCreated = 5; Errors = @() } }
            Mock New-AuthentikNotificationRule { $script:StepOrder.Add('NotificationRules'); [PSCustomObject]@{ CreatedRules = 2; TransportsCreated = 2; Errors = @() } }
            Mock New-AuthentikBinding { $script:StepOrder.Add('Bindings'); [PSCustomObject]@{ CreatedBindings = 11; ExistingBindings = 0; Errors = @() } }
            Mock New-AuthentikToken { $script:StepOrder.Add('Tokens'); [PSCustomObject]@{ CreatedTokens = 3; Errors = @() } }
            Mock New-AuthentikInvitation { $script:StepOrder.Add('Invitations'); [PSCustomObject]@{ CreatedInvitations = 3; Errors = @() } }

            # The backstop. A step added later and not mocked here throws rather than reaching
            # whatever instance the developer is pointed at.
            Mock Invoke-AuthentikRequest { throw "A network call escaped the mocks: $Method $Path" }
        }
    }

    Context 'Core Functionality' {

        It 'runs the steps in dependency order' {
            InModuleScope TestEnvironment {
                $null = New-AuthentikEnvironment -Confirm:$false
                $script:StepOrder | Should-BeCollection @('Groups', 'Users', 'Roles', 'Applications', 'Outposts', 'Flows', 'ScopeMappings', 'Entitlements', 'Policies', 'NotificationRules', 'Bindings', 'Tokens', 'Invitations')
            }
        }

        It 'skips what it is told to and attempts the rest' {
            InModuleScope TestEnvironment {
                $r = New-AuthentikEnvironment -Skip Policies, NotificationRules -PassThru -Confirm:$false
                $r | Should-HaveType 'AuthentikEnvironmentResult'

                $script:StepOrder | Should-BeCollection @('Groups', 'Users', 'Roles', 'Applications', 'Outposts', 'Flows', 'ScopeMappings', 'Entitlements', 'Bindings', 'Tokens', 'Invitations')
                $r.Operations.Policies.Attempted | Should-BeFalse
                $r.Summary.TotalOperations | Should-Be 11
                $r.Summary.SuccessfulOperations | Should-Be 11
            }
        }

        It 'passes the account password through to the users step only' {
            InModuleScope TestEnvironment {
                $password = [System.Security.SecureString]::new()
                foreach ($c in 'Lab-Pass-1'.ToCharArray()) { $password.AppendChar($c) }

                $null = New-AuthentikEnvironment -AccountPassword $password -Confirm:$false

                Should-Invoke New-AuthentikUser -Times 1 -Exactly -ParameterFilter { $null -ne $AccountPassword }
            }
        }

        Context 'The suite reaches no instance' {

            It 'makes no HTTP call, whatever steps the orchestrator gains later' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest { throw 'A unit test attempted a real HTTP request.' }
                    Mock Invoke-RestMethod { throw 'A unit test attempted a real HTTP request.' }

                    New-AuthentikEnvironment -PassThru -Confirm:$false | Out-Null

                    Should-NotInvoke Invoke-WebRequest
                    Should-NotInvoke Invoke-RestMethod
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'closes <Case>' -ForEach @(
            @{
                Case = 'a preview by saying that nothing was created'; Preview = $true; Refused = $false
                Said = 'This was a preview. Nothing was created.'
            }
            @{
                Case = 'a run with a failed step by counting it'; Preview = $false; Refused = $true
                Said = 'Test environment creation finished with 1 failed step(s).'
            }
            @{
                Case = 'a run without one as complete'; Preview = $false; Refused = $false
                Said = 'Test environment creation complete.'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preview = $Preview; Refused = $Refused; Said = $Said } {
                param($Preview, $Refused, $Said)
                if ($Refused) {
                    Mock New-AuthentikGroup { [PSCustomObject]@{ CreatedGroups = 0; UpdatedGroups = 0; Errors = @('refused') } }
                }

                $runArgs = @{ WhatIf = $Preview; Confirm = $false; WarningAction = 'SilentlyContinue' }
                $closing = $Said
                $null = New-AuthentikEnvironment @runArgs -ErrorAction Continue 2>&1

                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Message -eq $closing }
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                    $Message -like 'Test environment creation *' -or $Message -like 'This was a preview*'
                }
            }
        }

        It 'counts a step that returned errors as failed, even though it did not throw' {
            InModuleScope TestEnvironment {
                Mock New-AuthentikUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ CreatedUsers = 8; Errors = @('two users failed') } }

                $r = New-AuthentikEnvironment -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                $r.Operations.Users.Success | Should-BeFalse
                $r.Summary.FailedOperations | Should-Be 1
                $r.Summary.SuccessfulOperations | Should-Be 12
            }
        }

        It 'runs every step under <Preference>, and writes the result before the errors' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-AuthentikGroup { $script:StepOrder.Add('Groups'); [PSCustomObject]@{ Errors = @('one was refused') } }
                Mock New-AuthentikUser { $script:StepOrder.Add('Users'); throw 'the listing was refused' }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    $seedArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
                    New-AuthentikEnvironment @seedArgs -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $script:StepOrder.Count | Should-Be 13
                $received[0].Summary.FailedOperations | Should-Be 2
                $received[0].Operations.Users.Results | Should-Be 'Step Users failed: the listing was refused'
                $first = "Step Groups: one was refused"
                $second = "Step Users failed: the listing was refused"
                if ($Preference -eq 'Stop') {
                    $received | Should-BeCollection -Count 1
                    $caught.Exception.Message | Should-Be $first
                } else {
                    $caught | Should-BeNull
                    @($received | Select-Object -Skip 1 | ForEach-Object { $_.Exception.Message }) |
                        Should-BeCollection @($first, $second)
                }
            }
        }

        It 'keeps going when a step throws' {
            InModuleScope TestEnvironment {
                Mock New-AuthentikApplication { throw 'flows missing' }

                $r = New-AuthentikEnvironment -WarningAction SilentlyContinue -PassThru -Confirm:$false -ErrorAction SilentlyContinue

                $r.Operations.Applications.Results | Should-MatchString 'flows missing'
                $script:StepOrder | Should-ContainCollection @('Policies', 'NotificationRules')
            }
        }
    }
}
