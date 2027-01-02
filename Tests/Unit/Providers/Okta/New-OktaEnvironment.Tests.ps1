#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The orchestrator's only real job is ordering, and the order is not arbitrary: each step
    depends on the one before it. Users cannot carry an attribute the schema does not define,
    group rules cannot target groups that do not exist, and the service app goes last because
    it is the handover from the SSWS token everything above ran on.

    Getting that wrong produces a run that half works and reports success, so it is worth
    pinning rather than trusting to the order the steps happen to be written in.

    The step bodies are also scriptblocks stored in a hashtable and invoked with &, which only
    works because they close over the function's parameters. That is easy to break by moving
    them, so it is asserted here too.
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
            'FailingStep', 'OwnPassword', 'StepOrder'
        )
    }
}


Describe 'New-OktaEnvironment' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://trial-123456.okta.com'
                    AuthorizationHeader = 'SSWS test'
                    AuthType = 'ApiToken'
                    Prefix = 'OKTALAB'
                    EmailDomain = 'oktalab.example.com'
                    ActiveUserLimit = 10
                    SeedMarker = '[OKTALAB-seed]'
                    SeedTag = 'OKTALAB-seed'
                }
            }
            Mock Write-TestMessage { }
            # The console lines are not what these tests read, and they bury a failure in the log.
            Mock Write-TestInformation { }
            Mock Test-OktaPrerequisite { $true }

            # Recorded in a module-scoped list so the ordering can be asserted afterwards.
            $script:StepOrder = [System.Collections.Generic.List[string]]::new()

            Mock New-OktaProfileAttribute {
                $script:StepOrder.Add('Schema')
                [PSCustomObject]@{ Applied = @('labSeedTag'); Removed = @(); Errors = @() }
            }
            Mock New-OktaUser {
                $script:StepOrder.Add('Users')
                [PSCustomObject]@{ CreatedUsers = 8; UpdatedUsers = 0; Errors = @() }
            }
            Mock New-OktaGroup {
                $script:StepOrder.Add('Groups')
                [PSCustomObject]@{ CreatedGroups = 17; MembersAdded = 30; Errors = @() }
            }
            Mock New-OktaGroupRule {
                $script:StepOrder.Add('GroupRules')
                [PSCustomObject]@{ CreatedRules = 3; ActivatedRules = 3; Errors = @() }
            }
            Mock New-OktaApp {
                $script:StepOrder.Add('Apps')
                [PSCustomObject]@{ CreatedApps = 8; GroupsAssigned = 11; UsersAssigned = 2; Errors = @() }
            }
            Mock New-OktaUserType {
                $script:StepOrder.Add('UserTypes')
                [PSCustomObject]@{ CreatedTypes = 1; ExistingTypes = 0; Types = @(); Errors = @() }
            }
            Mock New-OktaLinkedObject {
                $script:StepOrder.Add('LinkedObjects')
                [PSCustomObject]@{ LinksCreated = 3; Definitions = @(); Errors = @() }
            }
            Mock New-OktaNetworkZone {
                $script:StepOrder.Add('NetworkZones')
                [PSCustomObject]@{ CreatedZones = 2; Zones = @(); Errors = @() }
            }
            Mock New-OktaPolicy {
                $script:StepOrder.Add('Policies')
                [PSCustomObject]@{ CreatedPolicies = 3; RulesCreated = 2; RulesUpdated = 0; Policies = @(); Errors = @() }
            }
            Mock New-OktaTrustedOrigin {
                $script:StepOrder.Add('TrustedOrigins')
                [PSCustomObject]@{ CreatedOrigins = 2; Origins = @(); Errors = @() }
            }
            Mock New-OktaEventHook {
                $script:StepOrder.Add('EventHooks')
                [PSCustomObject]@{ CreatedHooks = 2; Hooks = @(); Errors = @() }
            }
            Mock New-OktaServiceApp {
                $script:StepOrder.Add('ServiceApp')
                [PSCustomObject]@{ ClientId = '0oaTEST'; Protection = 'DPAPI'; Warnings = @() }
            }

            # The backstop. A step function added later and not mocked here would otherwise fall
            # through to the real REST engine and hit whatever tenant the developer happens to
            # be pointed at - which is exactly what happened when the Apps step was introduced.
            # Failing loudly beats a suite that silently makes live calls.
            Mock Invoke-OktaRequest {
                throw "A network call escaped the mocks: $Method $Path"
            }
        }
    }

    Context 'Core Functionality' {

        It 'runs the steps in dependency order' {
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -Confirm:$false

                $script:StepOrder |
                    Should-BeCollection @('UserTypes', 'Schema', 'Users', 'Groups', 'GroupRules', 'Apps',
                        'LinkedObjects', 'NetworkZones', 'Policies', 'TrustedOrigins', 'EventHooks',
                        'ServiceApp')
            }
        }

        It 'runs every step by default' {
            InModuleScope TestEnvironment {
                $result = New-OktaEnvironment -Confirm:$false -PassThru
                $result | Should-HaveType 'OktaEnvironmentResult'
                $result.Summary.SuccessfulOperations | Should-Be 12
            }
        }

        It 'skips only what -Skip names' {
            InModuleScope TestEnvironment {
                $skip = @('ServiceApp', 'Schema', 'Apps', 'UserTypes', 'LinkedObjects',
                    'NetworkZones', 'Policies', 'TrustedOrigins', 'EventHooks')
                $null = New-OktaEnvironment -Skip $skip -Confirm:$false

                $script:StepOrder | Should-BeCollection @('Users', 'Groups', 'GroupRules')
            }
        }

        It 'passes -UserCount through to the user step' {
            # The step bodies are scriptblocks in a hashtable, invoked with &. They only see
            # $UserCount because they close over the function's scope, which is easy to break by
            # moving the definitions somewhere that does not.
            InModuleScope TestEnvironment {
                $skip = @('UserTypes', 'Groups', 'GroupRules', 'Apps', 'LinkedObjects',
                    'NetworkZones', 'Policies', 'TrustedOrigins', 'EventHooks', 'ServiceApp')
                $null = New-OktaEnvironment -UserCount 3 -Skip $skip -Confirm:$false

                Should-Invoke New-OktaUser -Times 1 -Exactly -ParameterFilter { $UserCount -eq 3 }
            }
        }

        It 'passes -Tier through to the user step and nowhere else' {
            InModuleScope TestEnvironment {
                $skip = @('UserTypes', 'Apps', 'LinkedObjects', 'NetworkZones', 'Policies', 'TrustedOrigins', 'EventHooks', 'ServiceApp')
                $null = New-OktaEnvironment -Tier Core -Skip $skip -Confirm:$false

                Should-Invoke New-OktaUser -Times 1 -Exactly -ParameterFilter { @($Tier) -eq 'Core' }
                Should-Invoke New-OktaGroup -Times 1 -Exactly

                $null = New-OktaEnvironment -Skip $skip -Confirm:$false
                Should-Invoke New-OktaUser -Times 1 -Exactly -ParameterFilter { $null -eq $Tier }
            }
        }

        It 'does not ask for user headroom when users are skipped' {
            # A groups-only rebuild against a full tenant is a legitimate thing to want, and
            # demanding eight free slots for it would fail for no reason.
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -Skip Users -Confirm:$false

                Should-Invoke Test-OktaPrerequisite -Times 1 -Exactly -ParameterFilter {
                    $RequiredUserSlots -eq 0
                }
            }
        }

        It 'still runs the step functions under -WhatIf, so the preview names real objects' {
            # The orchestrator deliberately has no ShouldProcess gate of its own. Gating here made
            # -WhatIf print "would perform step 2" instead of the eight users it would create,
            # which is not a preview of anything. Each step function owns the decision, and each
            # has its own -WhatIf test proving it creates nothing.
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -WhatIf

                Should-Invoke New-OktaUser -Times 1 -Exactly
                Should-Invoke New-OktaGroup -Times 1 -Exactly
                Should-Invoke New-OktaServiceApp -Times 1 -Exactly
            }
        }

        It 'propagates -WhatIf into the step functions' {
            # The propagation is what makes the delegation safe. $WhatIfPreference is inherited by
            # child scopes, so a step function called from here sees it without being passed it.
            InModuleScope TestEnvironment {
                Mock New-OktaUser {
                    $script:StepOrder.Add("Users:WhatIf=$WhatIfPreference")
                    [PSCustomObject]@{ CreatedUsers = 0; UpdatedUsers = 0; Errors = @() }
                }

                $skip = @('UserTypes', 'Groups', 'GroupRules', 'Apps', 'LinkedObjects',
                    'NetworkZones', 'Policies', 'TrustedOrigins', 'EventHooks', 'ServiceApp')
                $null = New-OktaEnvironment -Skip $skip -WhatIf

                $script:StepOrder | Should-ContainCollection 'Users:WhatIf=True'
            }
        }

        It 'passes the file switch on only when given, and says the password is lost only when it is' -Tag 'Safety' {
            InModuleScope TestEnvironment {
                Mock New-OktaUser {
                    $file = if ($ExportPasswordFile) { 'C:\pw\run.txt' } else { $null }
                    [PSCustomObject]@{ CreatedUsers = 8; UpdatedUsers = 0; GeneratedPassword = 'stand-in'; PasswordFile = $file; Errors = @() }
                }

                $null = New-OktaEnvironment -Confirm:$false -WarningVariable lost -WarningAction SilentlyContinue
                Should-Invoke New-OktaUser -Times 1 -Exactly -ExclusiveFilter { -not $ExportPasswordFile }
                $null = New-OktaEnvironment -PassThru -Confirm:$false -WarningVariable returned -WarningAction SilentlyContinue
                $null = New-OktaEnvironment -ExportPasswordFile -Confirm:$false -WarningVariable written -WarningAction SilentlyContinue

                @($lost | Where-Object { "$_" -like 'The password generated for the seeded users was not kept*' }) |
                    Should-BeCollection -Count 1
                @($returned) | Should-BeCollection -Count 0
                @($written) | Should-BeCollection -Count 0
            }
        }

        It 'asks for headroom matching the requested user count' {
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -UserCount 4 -Confirm:$false

                Should-Invoke Test-OktaPrerequisite -Times 1 -Exactly -ParameterFilter {
                    $RequiredUserSlots -eq 4
                }
            }
        }

        It 'forwards the service app label, -Force and the token to revoke' {
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -ServiceAppLabel 'My App' -Force -RevokeApiToken bootstrap -Confirm:$false

                Should-Invoke New-OktaServiceApp -Times 1 -Exactly -ParameterFilter {
                    $Label -eq 'My App' -and $Force -and $RevokeApiToken -eq 'bootstrap'
                }
            }
        }

        It 'forwards the service app scope and credential path' {
            InModuleScope TestEnvironment {
                $environmentArgs = @{
                    ServiceAppScope = 'okta.users.read'
                    CredentialPath = 'TestDrive:/cred.json'
                    Confirm = $false
                }
                $null = New-OktaEnvironment @environmentArgs

                Should-Invoke New-OktaServiceApp -Times 1 -Exactly -ParameterFilter {
                    $Scope -contains 'okta.users.read' -and $CredentialPath -eq 'TestDrive:/cred.json'
                }
            }
        }

        It 'forwards the vault name and password only when SecretStore was asked for' {
            # The vault arguments are built conditionally, so passing -VaultName without
            # -UseSecretStore must not reach the service app as a half-configured vault request.
            InModuleScope TestEnvironment {
                # No local variable has the name of the parameter: the filter below would read it
                # when the call did not pass the password, and find the same object.
                $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'

                $environmentArgs = @{
                    UseSecretStore = $true
                    VaultName = 'MyVault'
                    VaultPassword = $script:OwnPassword
                    Confirm = $false
                }
                $null = New-OktaEnvironment @environmentArgs

                Should-Invoke New-OktaServiceApp -Times 1 -Exactly -ParameterFilter {
                    $UseSecretStore -and $VaultName -eq 'MyVault' -and
                    [object]::ReferenceEquals($VaultPassword, $script:OwnPassword)
                }
            }
        }

        It 'leaves the service app on its own defaults when nothing was supplied' {
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -Confirm:$false

                Should-Invoke New-OktaServiceApp -Times 1 -Exactly -ParameterFilter {
                    -not $Label -and -not $UseSecretStore -and -not $RevokeApiToken
                }
            }
        }

        It 'forwards the account password and the lifecycle switch to the user step' {
            InModuleScope TestEnvironment {
                # Built a character at a time rather than with ConvertTo-SecureString -AsPlainText.
                # The result is identical, but the plaintext form is the pattern security scanners
                # flag, and a test file is a poor place to demonstrate it.
                $password = [System.Security.SecureString]::new()
                foreach ($character in 'Lab-Passw0rd!'.ToCharArray()) {
                    $password.AppendChar($character)
                }
                $password.MakeReadOnly()

                $null = New-OktaEnvironment -AccountPassword $password -SkipLifecycleStates -Confirm:$false

                Should-Invoke New-OktaUser -Times 1 -Exactly -ParameterFilter {
                    $null -ne $AccountPassword -and $SkipLifecycleStates
                }
            }
        }

        It 'summarises what each step did with -ShowProgress' {
            # Each step carries its own Report scriptblock so the summary can name what that step
            # actually did. None of them run without -ShowProgress, so this is the only thing that
            # exercises them - and a report block that throws would fail the step it describes,
            # turning a reporting bug into a seeding failure.
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -ShowProgress -Confirm:$false -Verbose 4>&1 -OutVariable stream

                $verbose = @($stream | Where-Object {
                        $_ -is [System.Management.Automation.VerboseRecord] })
                $text = @($verbose.Message) -join "`n"

                $text | Should-MatchString '17 created, 30 memberships'
                $text | Should-MatchString '3 created, 3 activated'
                $text | Should-MatchString 'client_id 0oaTEST'
            }
        }

        It 'stays quiet about step detail without -ShowProgress' {
            InModuleScope TestEnvironment {
                $null = New-OktaEnvironment -Confirm:$false -Verbose 4>&1 -OutVariable stream

                $verbose = @($stream | Where-Object {
                        $_ -is [System.Management.Automation.VerboseRecord] })

                (@($verbose.Message) -join "`n") | Should-NotMatchString '17 created, 30 memberships'
            }
        }

        It 'reports the org, a correlation id and a duration' {
            InModuleScope TestEnvironment {
                $result = New-OktaEnvironment -Confirm:$false -PassThru

                $result.OrgUrl | Should-Be 'https://trial-123456.okta.com'
                $result.Prefix | Should-Be 'OKTALAB'
                $result.CorrelationId | Should-HaveType ([guid])
                $result.Duration | Should-NotBeNull
                $result.Summary.TotalOperations | Should-Be 12
                $result.Summary.FailedOperations | Should-Be 0
            }
        }

        It 'keeps each step result under its own key' {
            InModuleScope TestEnvironment {
                $result = New-OktaEnvironment -Confirm:$false -PassThru

                $result.Operations.Groups.Results.CreatedGroups | Should-Be 17
                $result.Operations.GroupRules.Results.CreatedRules | Should-Be 3
                $result.Operations.ServiceApp.Results.ClientId | Should-Be '0oaTEST'
            }
        }

        It 'returns nothing without -PassThru' {
            InModuleScope TestEnvironment {
                $result = New-OktaEnvironment -Confirm:$false
                $result | Should-BeNull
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
                    Mock New-OktaGroup { [PSCustomObject]@{ CreatedGroups = 0; MembersAdded = 0; Errors = @('refused') } }
                }

                $runArgs = @{ WhatIf = $Preview; Confirm = $false; WarningAction = 'SilentlyContinue' }
                $closing = $Said
                $null = New-OktaEnvironment @runArgs -ErrorAction Continue 2>&1

                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter { $Message -eq $closing }
                Should-Invoke Write-TestMessage -Times 1 -Exactly -ParameterFilter {
                    $Message -like 'Test environment creation *' -or $Message -like 'This was a preview*'
                }
            }
        }

        It 'says the password is lost under <Preference> with -PassThru <PassThru>: <Lost>, when <Case>' -Tag 'Safety' -ForEach @(
            foreach ($case in @(
                    @{ Case = 'one user was refused'; FailingStep = 'Users' }
                    @{ Case = 'a later step fails'; FailingStep = 'Groups' }
                )) {
                foreach ($preference in 'Stop', 'Continue') {
                    foreach ($withResult in $true, $false) {
                        $case + @{ Preference = $preference; PassThru = $withResult; Lost = -not $withResult }
                    }
                }
            }
        ) {
            $case = @{ FailingStep = $FailingStep; Preference = $Preference; PassThru = $PassThru; Lost = $Lost }
            InModuleScope TestEnvironment -Parameters $case {
                param($FailingStep, $Preference, $PassThru, $Lost)
                $script:FailingStep = $FailingStep
                # The order of the real step: the result, then its errors.
                Mock New-OktaUser {
                    $errors = @(if ($script:FailingStep -eq 'Users') { 'Failed to create one user' })
                    [PSCustomObject]@{ CreatedUsers = 7; UpdatedUsers = 0; GeneratedPassword = 'stand-in'; PasswordFile = $null; Errors = $errors }
                    foreach ($message in $errors) { Write-Error $message }
                }
                if ($FailingStep -eq 'Groups') { Mock New-OktaGroup { throw 'The groups step failed.' } }
                $warnings = [System.Collections.Generic.List[string]]::new()
                Mock Write-Warning { $warnings.Add($Message) }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    New-OktaEnvironment -PassThru:$PassThru -Confirm:$false -ErrorAction $Preference 2>&1 |
                        ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                ($null -ne $caught) | Should-Be ($Preference -eq 'Stop')
                $results = @($received | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
                # Under Stop the result has left before the error ends the command.
                $results.Count | Should-Be ([int]$PassThru)
                @($warnings | Where-Object { $_ -like 'The password generated for the seeded users was not kept*' }).Count |
                    Should-Be ([int]$Lost)
                if ($results) { $results[0].Operations.Users.Results.GeneratedPassword | Should-Be 'stand-in' }
            }
        }

        It 'runs every step under <Preference>, and writes the result before the errors' -ForEach @(
            @{ Preference = 'Stop' }
            @{ Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock New-OktaUser { $script:StepOrder.Add('Users'); [PSCustomObject]@{ Errors = @('one was refused') } }
                Mock New-OktaGroup { $script:StepOrder.Add('Groups'); throw 'the listing was refused' }
                $received = [System.Collections.Generic.List[object]]::new()
                $caught = $null
                try {
                    $seedArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
                    New-OktaEnvironment @seedArgs -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $caught = $_
                }

                $script:StepOrder.Count | Should-Be 12
                $received[0].Summary.FailedOperations | Should-Be 2
                $received[0].Operations.Groups.Results | Should-Be 'Step Groups failed: the listing was refused'
                $first = "Step Users: one was refused"
                $second = "Step Groups failed: the listing was refused"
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

        It 'counts a step that returns errors as failed, not successful' {
            # The regression this exists for. Every component collects what it could not do into
            # an Errors property and returns normally, so one bad row does not abandon the rest -
            # which means "did not throw" says nothing about whether anything was created.
            #
            # A real run against a live org reported "Operations completed: 11/11" and "creation
            # complete" while the custom user type, its ten schema attributes and the two users
            # belonging to it had all failed. The errors were in the returned object the whole
            # time and nothing looked at them, so the only red on screen was below a green
            # success line.
            InModuleScope TestEnvironment {
                Mock New-OktaUserType {
                    $script:StepOrder.Add('UserTypes')
                    [PSCustomObject]@{
                        CreatedTypes = 0; ExistingTypes = 0; Types = @()
                        Errors = @("Failed to create user type 'oktalabContractor': HTTP 400")
                    }
                }

                $result = New-OktaEnvironment -WarningAction SilentlyContinue -Confirm:$false -PassThru -ErrorAction SilentlyContinue

                $result.Summary.SuccessfulOperations | Should-Be 11
                $result.Summary.FailedOperations | Should-Be 1
                $result.Operations['UserTypes'].Success | Should-BeFalse
            }
        }

        It 'surfaces the error text a failed step returned rather than swallowing it' {
            InModuleScope TestEnvironment {
                Mock New-OktaUserType {
                    $script:StepOrder.Add('UserTypes')
                    [PSCustomObject]@{
                        CreatedTypes = 0; ExistingTypes = 0; Types = @()
                        Errors = @('the specific thing that went wrong')
                    }
                }

                $errors = @()
                $null = New-OktaEnvironment -WarningAction SilentlyContinue -Confirm:$false -PassThru -ErrorVariable errors -ErrorAction SilentlyContinue

                ($errors -join ' ') | Should-MatchString 'the specific thing that went wrong'
            }
        }

        It 'carries on after a failing step rather than losing the others' {
            InModuleScope TestEnvironment {
                Mock New-OktaGroup { throw 'Okta POST /api/v1/groups failed with HTTP 403' }

                $result = New-OktaEnvironment -WarningAction SilentlyContinue -Confirm:$false -PassThru -ErrorAction SilentlyContinue

                $result.Summary.FailedOperations | Should-Be 1
                $result.Summary.SuccessfulOperations | Should-Be 11
                $result.Operations.Groups.Success | Should-BeFalse
                $result.Operations.ServiceApp.Success | Should-BeTrue
            }
        }

        It 'refuses to start when prerequisites are not met' {
            InModuleScope TestEnvironment {
                Mock Test-OktaPrerequisite { $false }

                { New-OktaEnvironment -Confirm:$false } | Should-Throw -ExceptionMessage '*Prerequisites not met*'
                Should-NotInvoke New-OktaUser
            }
        }
    }
}
