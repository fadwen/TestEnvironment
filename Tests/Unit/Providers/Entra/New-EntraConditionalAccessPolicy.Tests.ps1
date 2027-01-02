#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A Conditional Access policy is the one object this module creates that can deny a real
    person access to a real account, so these tests are about what the function refuses to do
    rather than what it produces.

    Two of them are regressions from the first live run:

    - includeLocations was serialised as the string "All" rather than the array ["All"],
      because assigning the result of an if expression unrolls a single-element array. Graph
      rejected it with error 1007, "does not match the schema of ConditionalAccessPolicy
      type", naming no field - which reads exactly like a transient failure and is not one.
    - The seeded rule (user.userType -eq "Guest") pulled two real external accounts into a
      seeded group on a live tenant, which is what the group tests now pin.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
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
            'SentBodies'
        )
    }

    Restore-TestModuleConnection -Saved $script:SavedModuleConnection
}


Describe 'New-EntraConditionalAccessPolicy' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:EntraConnection = @{
                TenantId = '00000000-0000-0000-0000-000000000001'
                TenantName = 'Contoso'
                ClientId = '00000000-0000-0000-0000-000000000002'
                GraphBaseUri = 'https://graph.microsoft.com'
                Prefix = 'ENTRALAB-'
                UpnSuffix = 'contoso.onmicrosoft.com'
                AccessToken = 'test-token'
                TokenExpiresOn = [DateTimeOffset]::UtcNow.AddHours(1)
                TokenRoles = @()
            }

            # Every policy body the function would send, captured instead of sent. Nothing in
            # this file reaches a tenant.
            $script:SentBodies = [System.Collections.Generic.List[object]]::new()

            # A default first, so a lookup the function gains later cannot fail the whole file
            # with "no mock matched" instead of the assertion under test. An empty result means
            # nothing already exists, which is the state these tests are describing.
            Mock Get-EntraSeededObject { @() }

            Mock Get-EntraSeededObject {
                @([PSCustomObject]@{ id = 'loc-country'; displayName = 'ENTRALAB-Permitted Countries' }
                    [PSCustomObject]@{ id = 'loc-corp'; displayName = 'ENTRALAB-Corporate Egress' }
                    [PSCustomObject]@{ id = 'loc-suspect'; displayName = 'ENTRALAB-Suspect Range' }
                    [PSCustomObject]@{ id = 'loc-host'; displayName = 'ENTRALAB-Single Host Egress' })
            } -ParameterFilter { $Type -eq 'NamedLocations' }

            # Applications carry an appId distinct from the directory object id, because that is
            # the identifier Conditional Access names. The two differ here on purpose: a policy
            # built with the object id would match nothing, and this is what catches that.
            Mock Get-EntraSeededObject {
                @([PSCustomObject]@{ id = 'obj-assigned'; appId = 'appid-assigned'; displayName = 'ENTRALAB-Expense Portal' }
                    [PSCustomObject]@{ id = 'obj-direct'; appId = 'appid-direct'; displayName = 'ENTRALAB-Payroll Console' }
                    [PSCustomObject]@{ id = 'obj-groups'; appId = 'appid-groups'; displayName = 'ENTRALAB-Engineering Wiki' })
            } -ParameterFilter { $Type -eq 'Applications' }

            Mock Resolve-EntraSeededId { "group-$Key" }

            Mock Invoke-EntraRequest {
                if ($Path -like '*authenticationStrength*') {
                    return [PSCustomObject]@{ value = @(
                            [PSCustomObject]@{ id = 'strength-1'; displayName = 'Phishing-resistant MFA' })
                    }
                }
                if ($Method -eq 'POST' -and $Path -eq '/identity/conditionalAccess/policies') {
                    $script:SentBodies.Add($Body)
                    return [PSCustomObject]@{ id = "policy-$($script:SentBodies.Count)"; state = $Body.state }
                }
                return $null
            }
        }
    }

    Context 'Parameter Validation' {

        It 'exposes no parameter that could enable a policy' {
            # The safety property is that this is not configurable. A -State parameter appearing
            # later would make enforcement one keystroke away in a tenant that is in real use.
            $command = Get-Command New-EntraConditionalAccessPolicy
            $command.Parameters.Keys | Should-NotContainCollection @('State')
            $command.Parameters.Keys | Should-NotContainCollection @('Enabled')
            $command.Parameters.Keys | Should-NotContainCollection @('Enforce')
        }
    }

    Context 'Core Functionality' {

        It 'never creates an enforcing policy, whatever the data asks for' {
            # The invariant, stated as what it actually protects. It used to read "every policy is
            # report-only", which was true while report-only was the only state the data could
            # produce. The seed data now also carries one disabled policy, because real tenants keep
            # retired ones and an inventory script must not count them as active - and disabled is
            # strictly quieter than report-only, which still logs.
            #
            # What must never appear is 'enabled'. That is the whole rule.
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy | Out-Null

                $script:SentBodies.Count | Should-BeGreaterThan 0
                foreach ($body in $script:SentBodies) {
                    @('enabledForReportingButNotEnforced', 'disabled') |
                        Should-ContainCollection @($body.state)
                }
            }
        }

        It 'never scopes a policy to all users' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy | Out-Null

                @($script:SentBodies).Count | Should-BeGreaterThan 0
                foreach ($body in $script:SentBodies) {
                    @($body.conditions.users.includeGroups).Count | Should-BeGreaterThan 0
                    @($body.conditions.users.includeUsers) | Should-NotContainCollection @('All')
                }
            }
        }

        It 'sends includeLocations as an array, not as a bare string' {
            InModuleScope TestEnvironment {
                # The regression. PowerShell unrolls a single-element array assigned from an if
                # expression, and Graph then rejects the whole policy with a schema error that
                # names no field.
                New-EntraConditionalAccessPolicy -PolicyKey 'ca-geo-block' | Out-Null

                $script:SentBodies.Count | Should-Be 1
                $locations = $script:SentBodies[0].conditions.locations

                # Tested without piping: the pipeline unwraps a single-item collection to its one
                # element, so piping into a type assertion would report [string] for a correct
                # single-element array and fail for the wrong reason.
                ($locations.includeLocations -is [System.Array]) | Should-BeTrue
                @($locations.includeLocations).Count | Should-Be 1
                @($locations.includeLocations)[0] | Should-Be 'All'
            }
        }

        It 'survives a round trip through ConvertTo-Json as an array' {
            InModuleScope TestEnvironment {
                # The assertion that would actually have caught the bug: the defect was only
                # visible in the serialised body, not in the hashtable.
                New-EntraConditionalAccessPolicy -PolicyKey 'ca-geo-block' | Out-Null

                $json = $script:SentBodies[0] | ConvertTo-Json -Depth 20 -Compress
                $json | Should-MatchString '"includeLocations":\["All"\]'
                $json | Should-NotMatchString '"includeLocations":"All"'
            }
        }

        It 'inverts a country condition by excluding it from everywhere' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy -PolicyKey 'ca-geo-block' | Out-Null

                $locations = $script:SentBodies[0].conditions.locations
                @($locations.excludeLocations) | Should-BeCollection @('loc-country')
            }
        }

        It 'takes the built-in strength, by its name and not by a hardcoded id, when the seeded one is not there' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy -PolicyKey 'ca-strength-phish' | Out-Null

                $script:SentBodies[0].grantControls.authenticationStrength.id | Should-Be 'strength-1'
            }
        }

        It 'uses the seeded strength before the built-in one, and not a deleted one of its name' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest -ParameterFilter { $Path -like '*authenticationStrength*' } {
                    # The name comes from the data of the step that makes the strengths. The deleted one is
                    # listed last, where it would replace the new one.
                    $row = @(Get-EntraSeedData -Name EntraAuthenticationStrengths) |
                        Where-Object { $_.Key -eq 'strength-phishres' }
                    $seeded = "ENTRALAB-$($row.DisplayName)"
                    [PSCustomObject]@{ value = @(
                            [PSCustomObject]@{ id = 'built-in'; displayName = 'Phishing-resistant MFA' }
                            [PSCustomObject]@{ id = 'new'; displayName = $seeded }
                            [PSCustomObject]@{ id = 'deleted'; displayName = $seeded }
                        )
                    }
                }
                $script:EntraDeletedObject['deleted'] = [datetime]::UtcNow
                try {
                    $null = New-EntraConditionalAccessPolicy -PolicyKey 'ca-strength-phish'
                } finally {
                    $null = $script:EntraDeletedObject.Remove('deleted')
                }

                $script:SentBodies | Should-BeCollection -Count 1
                $script:SentBodies[0].grantControls.authenticationStrength.id | Should-Be 'new'
            }
        }

        It 'creates no policy with a weaker grant when the tenant has no matching strength' {
            InModuleScope TestEnvironment {
                Mock Invoke-EntraRequest {
                    if ($Path -like '*authenticationStrength*') { return [PSCustomObject]@{ value = @() } }
                    if ($Method -eq 'POST' -and $Path -eq '/identity/conditionalAccess/policies') {
                        $script:SentBodies.Add($Body)
                        return [PSCustomObject]@{ id = 'p'; state = $Body.state }
                    }
                    return $null
                }

                $runArgs = @{ PolicyKey = 'ca-strength-phish'; ErrorAction = 'Continue' }
                $output = @(New-EntraConditionalAccessPolicy @runArgs 2>&1)

                $script:SentBodies | Should-BeCollection -Count 0
                $output | Should-BeCollection -Count 1
                $output[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyReferenceNotFound,*'
                "$($output[0])" | Should-BeLikeString '*a phishing-resistant authentication strength. It was not*'
            }
        }

        It 'preserves the AND operator, where satisfying one control is not enough' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy -PolicyKey 'ca-and-operator' | Out-Null

                $script:SentBodies[0].grantControls.operator | Should-Be 'AND'
                @($script:SentBodies[0].grantControls.builtInControls).Count | Should-Be 2
            }
        }

        It 'builds a session-controls-only policy with no grant control at all' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy -PolicyKey 'ca-session-limit' | Out-Null

                $body = $script:SentBodies[0]
                $body.ContainsKey('grantControls') | Should-BeFalse
                $body.sessionControls.signInFrequency.value | Should-Be 4
                $body.sessionControls.signInFrequency.type | Should-Be 'hours'
                $body.sessionControls.persistentBrowser.mode | Should-Be 'never'
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy -WhatIf | Out-Null
                $script:SentBodies.Count | Should-Be 0
            }
        }

        It 'warns under -WhatIf of what is not seeded yet, writes no error and asks about each policy' {
            InModuleScope TestEnvironment {
                Mock Get-EntraSeededObject { @() } -ParameterFilter { $Type -in 'NamedLocations', 'Applications' }
                Mock Resolve-EntraSeededId { }
                Mock Start-Sleep { }

                $warnArgs = @{ WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue' }
                $runArgs = @{ WhatIf = $true; Verbose = $true; ErrorAction = 'Continue' }
                $output = @(New-EntraConditionalAccessPolicy @runArgs @warnArgs 4>&1 2>&1)

                # The preview comes to the question for each policy, right after it says the body.
                $said = @($output | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] })
                @($said | Where-Object { "$_" -like "Policy '*' body: *" }) | Should-BeCollection -Count 11
                $output | Should-BeCollection -Count $said.Count
                $script:SentBodies | Should-BeCollection -Count 0
                $warnings | Should-BeCollection -Count 11
                $warnings | Should-All {
                    "$_" -like "Policy '*' names what does not exist: *. The policy is created only when *"
                }
            }
        }

        It 'names the prefix on every policy it creates' {
            InModuleScope TestEnvironment {
                New-EntraConditionalAccessPolicy | Out-Null

                @($script:SentBodies).Count | Should-BeGreaterThan 0
                foreach ($body in $script:SentBodies) {
                    $body.displayName | Should-MatchString '^ENTRALAB-'
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'does not create a policy whose <Missing> does not exist, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{ Preference = $preference; Row = 'ca-compliant-device'; Missing = "group 'dept-engineering'" }
                @{ Preference = $preference; Row = 'ca-mfa-all'; Missing = "group 'role-support'" }
                @{ Preference = $preference; Row = 'ca-user-risk'; Missing = "user 'awhitfield'" }
                @{
                    Preference = $preference; Row = 'ca-disabled-legacy'
                    Missing = "seeded application 'app-groups-only'"
                }
                @{ Preference = $preference; Row = 'ca-trusted-location'; Missing = "location 'loc-single-host'" }
                @{ Preference = $preference; Row = 'ca-geo-block'; Missing = "location 'loc-permitted-countries'" }
            }
        ) {
            $parameters = @{ Missing = $Missing; Row = $Row; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Missing, $Row, $Preference)
                $absentKey = $Missing.Split("'")[1]
                Mock Resolve-EntraSeededId { } -ParameterFilter { $Key -eq $absentKey }
                Mock Start-Sleep { }
                $dataFolder = $script:TestEnvironmentProvider['Entra'].DataPath
                Mock Get-EntraSeedData {
                    # The row of a location or an application is dropped, so that nothing in the tenant is
                    # taken for it.
                    Import-Csv -LiteralPath (Join-Path -Path $dataFolder -ChildPath "$Name.csv") -Encoding UTF8 |
                        Where-Object { $_.Key -ne $absentKey }
                }
                $runArgs = @{
                    PolicyKey = $Row, 'ca-and-operator'; PassThru = $true; Confirm = $false
                    ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-EntraConditionalAccessPolicy @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'ca-and-operator'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyReferenceNotFound,*'
                $received[1].TargetObject | Should-Be $Row
                "$($received[1])" | Should-BeLikeString "Policy '$Row' names what does not exist: $Missing. *"
                $script:SentBodies | Should-BeCollection -Count 1
            }
        }

        It 'asks for a seeded application when one of the name is there without the tag' {
            InModuleScope TestEnvironment {
                $listing = (Get-Command -Name Get-EntraSeededObject -CommandType Function).ScriptBlock
                Mock Get-EntraSeededObject -ParameterFilter { $Type -eq 'Applications' } -MockWith {
                    & $listing @PesterBoundParameters
                }
                $row = Get-EntraSeedData -Name 'EntraApplications' | Where-Object { $_.Key -eq 'app-groups-only' }
                $untagged = [PSCustomObject]@{
                    id = 'app-1'; appId = 'client-1'; displayName = "ENTRALAB-$($row.DisplayName)"; tags = @()
                }
                Mock Invoke-EntraRequest -ParameterFilter { $Path -eq '/applications' } -MockWith { $untagged }

                $runArgs = @{ PolicyKey = 'ca-disabled-legacy'; ErrorAction = 'Continue' }
                $output = @(New-EntraConditionalAccessPolicy @runArgs -WarningAction SilentlyContinue 2>&1)

                Should-Invoke Invoke-EntraRequest -Times 1 -Exactly -ParameterFilter { $Path -eq '/applications' }
                $output | Should-BeCollection -Count 1
                "$($output[0])" | Should-BeLikeString ("Policy 'ca-disabled-legacy' names what does not exist: " +
                    "seeded application 'app-groups-only'. *")
            }
        }

        It 'names everything that is missing in the one error of a policy' -ForEach @(
            @{
                Row = 'ca-mfa-all'
                Missing = "group 'all-staff', group 'role-support', user 'awhitfield'"
            }
            @{
                Row = 'ca-trusted-location'
                Missing = ("group 'dept-finance', seeded application 'app-assigned', location 'loc-corporate', " +
                    "location 'loc-single-host'")
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Row = $Row; Missing = $Missing } {
                param($Row, $Missing)
                Mock Get-EntraSeededObject { @() } -ParameterFilter { $Type -in 'NamedLocations', 'Applications' }
                Mock Resolve-EntraSeededId { }
                Mock Start-Sleep { }

                $output = @(New-EntraConditionalAccessPolicy -PolicyKey $Row -ErrorAction Continue 2>&1)

                $output | Should-BeCollection -Count 1
                "$($output[0])" | Should-BeLikeString "Policy '$Row' names what does not exist: $Missing. It *"
            }
        }

        It 'refuses the policy with the session control <Control> and goes on, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{ Preference = $preference; Control = 'signInFrequency:four:hours' }
                @{ Preference = $preference; Control = 'signInFrequency:4' }
                @{ Preference = $preference; Control = 'signInFrequency:4:weeks' }
                @{ Preference = $preference; Control = 'signInFrequency:0:hours' }
                @{ Preference = $preference; Control = 'persistentBrowser' }
                @{ Preference = $preference; Control = 'persistentBrowser:sometimes' }
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Control = $Control; Preference = $Preference } {
                param($Control, $Preference)
                $dataFolder = $script:TestEnvironmentProvider['Entra'].DataPath
                Mock Get-EntraSeedData {
                    $file = Join-Path -Path $dataFolder -ChildPath "$Name.csv"
                    foreach ($row in Import-Csv -LiteralPath $file -Encoding UTF8) {
                        if ($row.Key -eq 'ca-session-limit') { $row.SessionControls = $Control }
                        $row
                    }
                }
                Mock Resolve-EntraSeededId { } -ParameterFilter { $Key -eq 'dept-engineering' }

                # The row stands between one that lacks its group and a good one.
                $runArgs = @{
                    PolicyKey = 'ca-compliant-device', 'ca-session-limit', 'ca-and-operator'
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                }
                $received = [System.Collections.Generic.List[object]]::new()
                try {
                    New-EntraConditionalAccessPolicy @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $received.Add($_)
                }

                $received[0].Key | Should-Be 'ca-and-operator'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyReferenceNotFound,*'
                # Under Stop the first of the two errors ends the command.
                if ($Preference -eq 'Stop') {
                    $received | Should-BeCollection -Count 2
                } else {
                    $received | Should-BeCollection -Count 3
                    $received[2].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyControlUnknown,*'
                    "$($received[2])" | Should-BeLikeString "*names session control '$Control', *"
                }
            }
        }

        It 'does not create a policy with a session control that it does not know' {
            InModuleScope TestEnvironment {
                $dataFolder = $script:TestEnvironmentProvider['Entra'].DataPath
                Mock Get-EntraSeedData {
                    $file = Join-Path -Path $dataFolder -ChildPath "$Name.csv"
                    foreach ($row in Import-Csv -LiteralPath $file -Encoding UTF8) {
                        if ($row.Key -eq 'ca-session-limit') { $row.SessionControls += ';downloadBlock:on' }
                        $row
                    }
                }

                $runArgs = @{ PolicyKey = 'ca-session-limit'; ErrorAction = 'Continue' }
                $output = @(New-EntraConditionalAccessPolicy @runArgs 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyControlUnknown,*'
                "$($output[0])" | Should-BeLikeString "*names session control 'downloadBlock:on'*"
                $script:SentBodies | Should-BeCollection -Count 0
            }
        }

        It 'does not create a policy without the <Role> it cannot look up, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Preference = $preference
                    Role = 'included group'
                    Refused = 'dept-engineering'
                    Row = 'ca-compliant-device'
                }
                @{
                    Preference = $preference
                    Role = 'excluded group'
                    Refused = 'role-support'
                    Row = 'ca-mfa-all'
                }
                @{
                    Preference = $preference
                    Role = 'excluded user'
                    Refused = 'awhitfield'
                    Row = 'ca-user-risk'
                }
            }
        ) {
            $parameters = @{ Refused = $Refused; Row = $Row; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Refused, $Row, $Preference)
                $refusedKey = $Refused
                Mock Resolve-EntraSeededId { throw 'HTTP 503 from Graph' } -ParameterFilter {
                    $Key -eq $refusedKey
                }
                $runArgs = @{
                    PolicyKey = $Row, 'ca-and-operator'; PassThru = $true; Confirm = $false
                    ErrorAction = $Preference; WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraConditionalAccessPolicy @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'ca-and-operator'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyPrincipalLookupFailed,*'
                "$($received[1])" | Should-Be ("Could not look up '$Refused', which policy '$Row' names, so the " +
                    'policy was not created: HTTP 503 from Graph')
                $script:SentBodies | Should-BeCollection -Count 1
                $warnings | Should-BeCollection -Count 0
            }
        }

        It 'creates the policies that need no strength when none can be read, under <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'Stop' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                param($Preference)
                Mock Invoke-EntraRequest { throw 'HTTP 503 from Graph' } -ParameterFilter {
                    $Path -like '*authenticationStrength*'
                }
                $runArgs = @{
                    PolicyKey = 'ca-strength-phish', 'ca-and-operator'; PassThru = $true; Confirm = $false
                    ErrorAction = $Preference; WarningVariable = 'warnings'; WarningAction = 'SilentlyContinue'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraConditionalAccessPolicy @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'ca-and-operator'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString 'EntraPolicyStrengthLookupFailed,*'
                "$($received[1])" | Should-BeLikeString "*'ca-strength-phish'*not created: HTTP 503 from Graph"
                $script:SentBodies | Should-BeCollection -Count 1
                $warnings | Should-BeCollection -Count 0
            }
        }

        It 'creates the other policy when one <Fault>, under <Preference>' -ForEach @(
            foreach ($preference in 'Continue', 'Stop') {
                @{
                    Preference = $preference
                    Fault = 'finds no group'
                    Change = @{ IncludeGroups = 'gone' }
                    Id = 'EntraPolicyReferenceNotFound'
                }
                @{
                    Preference = $preference
                    Fault = 'finds no application'
                    Change = @{ IncludeApplications = 'gone' }
                    Id = 'EntraPolicyReferenceNotFound'
                }
                @{
                    Preference = $preference
                    Fault = 'asks for another state'
                    Change = @{ State = 'enabled' }
                    Id = 'EntraPolicyStateNotAllowed'
                }
                @{
                    Preference = $preference
                    Fault = 'is refused by Graph'
                    Change = @{ DisplayName = 'Refused' }
                    Id = 'EntraPolicyNotCreated'
                }
            }
        ) {
            $parameters = @{ Change = $Change; Id = $Id; Preference = $Preference }
            InModuleScope TestEnvironment -Parameters $parameters {
                param($Change, $Id, $Preference)
                $rows = foreach ($key in 'faulty', 'sound') {
                    $values = @{
                        Key = $key; DisplayName = $key; IncludeGroups = 'all-staff'
                        ExcludeGroups = ''; ExcludeUsers = ''; IncludeApplications = 'All'
                        ClientAppTypes = 'browser'; IncludePlatforms = ''; IncludeLocations = ''
                        ExcludeLocations = ''; SignInRiskLevels = ''; UserRiskLevels = ''
                        GrantControls = 'mfa'; GrantOperator = 'OR'; SessionControls = ''
                        State = 'disabled'; Purpose = 'x'
                    }
                    if ($key -eq 'faulty') { foreach ($name in $Change.Keys) { $values[$name] = $Change[$name] } }
                    [PSCustomObject]$values
                }
                Mock Get-EntraSeedData { }
                Mock Get-EntraSeedData { $rows } -ParameterFilter { $Name -eq 'EntraConditionalAccessPolicies' }
                Mock Resolve-EntraSeededId { } -ParameterFilter { $Key -eq 'gone' }
                Mock Invoke-EntraRequest { throw 'Authorization_RequestDenied' } -ParameterFilter {
                    $Method -eq 'POST' -and $Body.displayName -eq 'ENTRALAB-Refused'
                }
                $runArgs = @{
                    PassThru = $true; Confirm = $false; ErrorAction = $Preference
                    WarningAction = 'SilentlyContinue'
                }
                $received = [System.Collections.Generic.List[object]]::new()
                $ended = $false
                try {
                    New-EntraConditionalAccessPolicy @runArgs 2>&1 | ForEach-Object { $received.Add($_) }
                } catch {
                    $ended = $true
                    $received.Add($_)
                }

                $ended | Should-Be ($Preference -eq 'Stop')
                $received | Should-BeCollection -Count 2
                $received[0].Key | Should-Be 'sound'
                $received[1].FullyQualifiedErrorId | Should-BeLikeString "$Id,*"
                $received[1].TargetObject | Should-Be 'faulty'
                $script:SentBodies | Should-BeCollection -Count 1
            }
        }

        It 'refuses a policy whose data asks for any other state' {
            # A typo in the State column must not become an enforcing policy in a tenant somebody
            # uses. The refusal is per policy, so the rest of the seed still runs.
            InModuleScope TestEnvironment {
                # A passthrough default, so the function's other seed lookups still return the real
                # data and this test fails on the state alone rather than on a missing mock.
                Mock Get-EntraSeedData {
                    Import-Csv -LiteralPath (Join-Path -Path $script:TestEnvironmentProvider['Entra'].DataPath -ChildPath "$Name.csv") -Encoding UTF8
                }

                Mock Get-EntraSeedData {
                    @([PSCustomObject]@{
                            Key = 'ca-typo'; DisplayName = 'Typo'; IncludeGroups = 'all-staff'
                            ExcludeGroups = ''; ExcludeUsers = ''; IncludeApplications = 'All'
                            ClientAppTypes = 'browser'; IncludePlatforms = ''; IncludeLocations = ''
                            ExcludeLocations = ''; SignInRiskLevels = ''; UserRiskLevels = ''
                            GrantControls = 'mfa'; GrantOperator = 'OR'; SessionControls = ''
                            State = 'enabled'; Purpose = 'a typo'
                        })
                } -ParameterFilter { $Name -eq 'EntraConditionalAccessPolicies' }

                $refusals = @(New-EntraConditionalAccessPolicy -ErrorAction Continue 2>&1 |
                        Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })

                @($script:SentBodies | Where-Object { $_.state -eq 'enabled' }).Count | Should-Be 0
                $refusals | Should-BeCollection -Count 1
                "$($refusals[0])" | Should-BeLikeString "Policy 'ca-typo' asks for state 'enabled'*"
            }
        }

        It 'refuses to create a policy whose groups do not resolve' {
            InModuleScope TestEnvironment {
                # An unscoped Conditional Access policy applies tenant-wide, so a policy that
                # resolves nothing must not be created rather than created broadly.
                Mock Resolve-EntraSeededId { $null }

                $quiet = @{ ErrorAction = 'Continue'; WarningAction = 'SilentlyContinue' }
                $refusals = @(New-EntraConditionalAccessPolicy @quiet 2>&1 |
                        Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })

                # Nothing exists in this context, so every row of the data reaches the groups
                # check and is refused there.
                $dataFolder = $script:TestEnvironmentProvider['Entra'].DataPath
                $dataPath = Join-Path -Path $dataFolder -ChildPath 'EntraConditionalAccessPolicies.csv'
                $policyRows = @(Import-Csv -LiteralPath $dataPath -Encoding UTF8)
                $script:SentBodies.Count | Should-Be 0
                $policyRows.Count | Should-BeGreaterThan 0
                $refusals | Should-BeCollection -Count $policyRows.Count
                $refusals | Should-All { "$_" -like "Policy '*' names what does not exist: group '*" }
            }
        }

        It 'refuses a policy whose row names no <Named>, also in a preview' -ForEach @(
            @{ Named = 'group'; Column = 'IncludeGroups'; ErrorId = 'EntraPolicyNotScoped' }
            @{ Named = 'application'; Column = 'IncludeApplications'; ErrorId = 'EntraPolicyNoApplication' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Column = $Column; ErrorId = $ErrorId } {
                param($Column, $ErrorId)
                $emptied = $Column
                $dataFolder = $script:TestEnvironmentProvider['Entra'].DataPath
                Mock Get-EntraSeedData {
                    $file = Join-Path -Path $dataFolder -ChildPath "$Name.csv"
                    foreach ($row in Import-Csv -LiteralPath $file -Encoding UTF8) {
                        if ($row.Key -eq 'ca-and-operator') { $row.$emptied = '' }
                        $row
                    }
                }

                foreach ($isPreview in $false, $true) {
                    $runArgs = @{ PolicyKey = 'ca-and-operator'; WhatIf = $isPreview; ErrorAction = 'Continue' }
                    $output = @(New-EntraConditionalAccessPolicy @runArgs 2>&1)
                    $output | Should-BeCollection -Count 1
                    $output[0].FullyQualifiedErrorId | Should-BeLikeString "$ErrorId,*"
                }
                $script:SentBodies | Should-BeCollection -Count 0
            }
        }
    }
}
