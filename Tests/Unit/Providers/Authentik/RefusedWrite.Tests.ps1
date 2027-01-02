#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    One write of each seed step refused, under both error preferences. Each step wrote its error where
    the object failed, so under -ErrorAction Stop it ended there: the objects after it were not made, and
    there was no result. A caller that asked to stop gets the same work and the same result as one that did
    not, and the error after them.

    The error id says what became of the object. One that Authentik refused to make or to update is not in
    the result. One that stands and lacks what a later request would have given it is there, and the id is
    another.

    The instance is a stand-in that holds what the seed data names, apart from what the step itself makes.
#>

BeforeDiscovery {
    $providerPath = $PSScriptRoot
    foreach ($level in 1..4) { $providerPath = Split-Path -Path $providerPath -Parent }
    foreach ($child in 'Providers', 'Authentik', 'Public') {
        $providerPath = Join-Path -Path $providerPath -ChildPath $child
    }
    $steps = @(Get-ChildItem -LiteralPath $providerPath -File | ForEach-Object { $_.BaseName } |
            Where-Object { $_ -match '^New-Authentik(?!Environment$|ServiceApp$)' })
    $script:StepCases = foreach ($step in $steps) {
        foreach ($preference in 'Stop', 'Continue') { @{ Step = $step; Preference = $preference } }
    }

    # Refused is the first request that matches. Lost says how many objects the result then lacks.
    $later = @(
        @{
            Step = 'New-AuthentikRole'; Refused = 'POST */assign/'; Lost = 0
            Id = 'AuthentikRolePermissionNotAssigned'
            Said = "Role '*' exists, but its permissions could not be assigned: *"
        }
        @{
            Step = 'New-AuthentikRole'; Refused = 'PATCH /core/groups/*'; Lost = 0
            Id = 'AuthentikRoleGroupNotAssigned'
            Said = "Role '*' exists, but could not be given to group '*': *"
        }
        @{
            Step = 'New-AuthentikFlow'; Refused = 'POST /flows/instances/'; Lost = 1
            Id = 'AuthentikFlowNotCreated'; Said = "Failed to create flow '*': *"
        }
        @{
            Step = 'New-AuthentikFlow'; Refused = 'POST /flows/bindings/'; Lost = 0
            Id = 'AuthentikFlowStageNotBound'
            Said = "Flow '*' was created, but stage '*' could not be bound to it at order 0: *"
        }
        @{
            Step = 'New-AuthentikFlow'; Refused = 'GET /flows/bindings/'; Lost = 0
            Id = 'AuthentikFlowStageNotBound'
            Said = "Flow '*' was created, but its stage bindings could not be read, so no stage was bound: *"
        }
        @{
            Step = 'New-AuthentikFlow'; Refused = 'PATCH /providers/*'; Lost = 0
            Id = 'AuthentikFlowProviderNotUpdated'
            Said = "Flow '*' was created, but could not be set on the provider of '*': *"
        }
        @{
            Step = 'New-AuthentikPolicy'; Refused = 'POST /policies/bindings/'; Lost = 0
            Id = 'AuthentikPolicyNotBound'
            Said = "Policy '*' was created, but could not be bound to '*': *"
        }
        @{
            Step = 'New-AuthentikScopeMapping'; Refused = 'PATCH /providers/oauth2/*'; Lost = 0
            Id = 'AuthentikScopeMappingNotAttached'
            Said = "Scope mapping '*' was created, but could not be attached to the provider of '*': *"
        }
        @{
            Step = 'New-AuthentikUser'; Refused = 'POST */set_password/'; Lost = 0
            Id = 'AuthentikUserPasswordNotSet'; Said = "User '*' was created without the password: *"
        }
        @{
            Step = 'New-AuthentikApplication'; Refused = 'POST /core/applications/'; Lost = 1
            Id = 'AuthentikApplicationNotCreated'
            Said = ("Failed to create application '*': HTTP 403 from Authentik. Its provider '*' was created and no " +
                'application uses it. A new run takes it.')
        }
        @{
            Step = 'New-AuthentikNotificationRule'; Refused = 'POST /events/rules/'; Lost = 1
            Id = 'AuthentikNotificationRuleNotCreated'
            Said = ("Failed to create notification rule '*': HTTP 403 from Authentik. Its transport '*' was created and " +
                'no rule uses it. A new run takes it.')
        }
    )
    $script:LaterCases = foreach ($case in $later) {
        foreach ($preference in 'Stop', 'Continue') { $case + @{ Preference = $preference } }
    }

    $script:UpdateCases = @(
        @{ Step = 'New-AuthentikApplication'; Refused = 'PATCH /core/applications/*' }
        @{ Step = 'New-AuthentikEntitlement'; Refused = 'PATCH /core/application_entitlements/*' }
        @{ Step = 'New-AuthentikFlow'; Refused = 'PATCH /flows/instances/*' }
        @{ Step = 'New-AuthentikFlow'; Refused = 'PATCH /stages/*'; Id = 'AuthentikStageNotCreated' }
        @{ Step = 'New-AuthentikGroup'; Refused = 'PATCH /core/groups/*' }
        @{ Step = 'New-AuthentikInvitation'; Refused = 'PATCH /stages/invitation/invitations/*' }
        @{ Step = 'New-AuthentikNotificationRule'; Refused = 'PATCH /events/rules/*' }
        @{ Step = 'New-AuthentikOutpost'; Refused = 'PATCH /outposts/instances/*' }
        @{ Step = 'New-AuthentikPolicy'; Refused = 'PATCH /policies/*' }
        @{ Step = 'New-AuthentikScopeMapping'; Refused = 'PATCH /propertymappings/*' }
        @{ Step = 'New-AuthentikToken'; Refused = 'PATCH /core/tokens/*' }
        @{ Step = 'New-AuthentikUser'; Refused = 'PATCH /core/users/*' }
    )
}

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'LabObject', 'LabRefuse', 'LabRefused', 'LabRequest', 'LabWrite'
        )
    }
}

Describe 'A write that Authentik refused' -Tag 'Unit', 'Safety' {
    BeforeAll {
        InModuleScope TestEnvironment {
            $data = @{}
            foreach ($file in 'Applications', 'Entitlements', 'Flows', 'Groups', 'Invitations',
                'NotificationRules', 'Outposts', 'Policies', 'ScopeMappings', 'Stages', 'Tokens', 'Users') {
                $path = Join-Path -Path (Get-AuthentikDataPath) -ChildPath "Authentik$file.csv"
                $data[$file] = @(Import-Csv -LiteralPath $path -Encoding UTF8)
            }
            $component = @{
                OAuth2 = 'oauth2'; Proxy = 'proxy'; LDAP = 'ldap'; Radius = 'radius'; SAML = 'saml'
            }
            $script:LabObject = @{
                Applications = @($data.Applications | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "app-$($_.Slug)"; slug = "zz-test-$($_.Slug)"; pbm_uuid = "pbm-$($_.Slug)"
                            provider = 7
                            provider_obj = [PSCustomObject]@{
                                component = "ak-provider-$($component[$_.ProviderType])-form"
                            }
                        }
                    })
                Entitlements = @($data.Entitlements | ForEach-Object {
                        $key = "$($_.Application)/$($_.Name)"
                        [PSCustomObject]@{
                            pbm_uuid = "pbm-$key"; attributes = [PSCustomObject]@{ labKey = $key }
                        }
                    })
                Flows = @($data.Flows | ForEach-Object {
                        [PSCustomObject]@{ pk = "flow-$($_.Slug)"; slug = "zz-test-$($_.Slug)" }
                    })
                Groups = @($data.Groups | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "group-$($_.Name)"; roles = @()
                            attributes = [PSCustomObject]@{ labKey = $_.Name }
                        }
                    })
                NotificationRules = @($data.NotificationRules | ForEach-Object {
                        [PSCustomObject]@{ pk = "rule-$($_.Name)"; name = "ZZ-TEST-$($_.Name)" }
                    })
                Policies = @($data.Policies | ForEach-Object {
                        [PSCustomObject]@{ pk = "policy-$($_.Name)"; name = "ZZ-TEST-$($_.Name)" }
                    })
                Invitations = @($data.Invitations | ForEach-Object {
                        [PSCustomObject]@{ pk = "invitation-$($_.Name)"; name = "zz-test-$($_.Name)" }
                    })
                Outposts = @($data.Outposts | ForEach-Object {
                        [PSCustomObject]@{ pk = "outpost-$($_.Name)"; name = "ZZ-TEST-$($_.Name)" }
                    })
                ScopeMappings = @($data.ScopeMappings | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "mapping-$($_.Name)"; name = "ZZ-TEST-$($_.Name.Replace('-', ' '))"
                        }
                    })
                Stages = @($data.Stages | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "stage-$($_.Name)"; name = "ZZ-TEST-$($_.DisplayName)"; meta_model_name = ''
                        }
                    })
                Tokens = @($data.Tokens | ForEach-Object {
                        [PSCustomObject]@{ identifier = "zz-test-$($_.Identifier)" }
                    })
                Users = @(foreach ($index in 1..$data.Users.Count) {
                        [PSCustomObject]@{ pk = $index; username = $data.Users[$index - 1].Username }
                    })
            }
        }
    }

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{
                    BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'
                    Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'
                    SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'
                }
            }
            Mock Get-AuthentikFlow { 'flow-default' }
            $script:LabWrite = [System.Collections.Generic.List[string]]::new()
            # The role step writes the roles into the groups that it was given.
            foreach ($group in $script:LabObject.Groups) { $group.roles = @() }
            # The pattern of the request to refuse, once. '*' is the first write, whichever that is.
            $script:LabRefuse = $null
            $script:LabRefused = $false
            Mock Invoke-AuthentikRequest {
                $request = "$Method $Path"
                if ($Method -ne 'GET') { $script:LabWrite.Add($request) }
                if ($script:LabRefuse -and -not $script:LabRefused -and $request -like $script:LabRefuse -and
                    ($Method -ne 'GET' -or $script:LabRefuse -like 'GET *')) {
                    $script:LabRefused = $true
                    # As most messages end, so that a sentence which quotes it shows what it does with that.
                    throw "HTTP 403 from Authentik.`r`n"
                }
                if ($request -like 'GET /providers/*') { return [PSCustomObject]@{ property_mappings = @() } }
                if ($Method -eq 'GET') { return }
                $answer = $script:LabWrite.Count
                [PSCustomObject]@{
                    pk = $answer; pbm_uuid = "pbm-$answer"; identifier = "token-$answer"; slug = "slug-$answer"
                }
            }
            # As the pool answers, but in this runspace, where the mocks are.
            Mock Invoke-TestParallel {
                foreach ($item in $InputObject) {
                    $output = $null
                    $failure = $null
                    try { $output = & $ScriptBlock $item $Parameter } catch { $failure = $_.Exception.Message }
                    [PSCustomObject]@{
                        Input = $item; Output = $output; Error = $failure; Success = $null -eq $failure
                    }
                }
            }
        }
    }

    It 'costs <Step> only the object it was for, and is written after the result, under <Preference>' -ForEach (
        $script:StepCases
    ) {
        InModuleScope TestEnvironment -Parameters @{ Step = $Step; Preference = $Preference } {
            param($Step, $Preference)
            # What the step itself makes is not there yet.
            $own = ($Step -replace '^New-Authentik') -replace 'y$', 'ie' -replace '$', 's'
            Mock Get-AuthentikSeededObject { @($script:LabObject[$Type]) } -ParameterFilter {
                $Type -ne $own -and $Type -ne 'Stages' -and $script:LabObject.ContainsKey($Type)
            }
            Mock Get-AuthentikSeededObject { }
            $quiet = @{ Confirm = $false; WarningAction = 'SilentlyContinue' }

            $whole = & $Step -PassThru @quiet -ErrorAction Stop
            $whole.Errors | Should-BeCollection -Count 0

            $script:LabRefuse = '*'
            $script:LabWrite.Clear()
            $received = [System.Collections.Generic.List[object]]::new()
            $ended = $false
            try {
                & $Step -PassThru @quiet -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
            } catch {
                $ended = $true
                $received.Add($_)
            }

            $ended | Should-Be ($Preference -eq 'Stop')
            $received | Should-BeCollection -Count 2
            $result = $received[0]
            # The first write of the flow step is a stage, and the flow that wanted it says that it lacks it.
            $said = if ($Step -eq 'New-AuthentikFlow') { 2 } else { 1 }
            $result.Errors | Should-BeCollection -Count $said
            $result.Errors[0] | Should-BeLikeString 'Failed to create *: HTTP 403 from Authentik*'

            $received[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            "$($received[1])" | Should-Be $result.Errors[0]
            $received[1].FullyQualifiedErrorId | Should-BeLikeString "Authentik*NotCreated,$Step"
            $received[1].TargetObject | Should-NotBeNull

            # One object is missing and the rest are there.
            $script:LabWrite.Count | Should-BeGreaterThan 1
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            if ($Step -ne 'New-AuthentikFlow') {
                @(& $made $result).Count | Should-Be (@(& $made $whole).Count - 1)
            } else {
                $result.StagesCreated | Should-Be ($whole.StagesCreated - 1)
                $result.CreatedFlows | Should-Be $whole.CreatedFlows
            }
        }
    }

    It 'gives <Id> when <Step> is refused <Refused>, after the result, under <Preference>' -ForEach (
        $script:LaterCases
    ) {
        $case = @{
            Step = $Step; Refused = $Refused; Lost = $Lost; Id = $Id; Said = $Said; Preference = $Preference
        }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Refused, $Lost, $Id, $Said, $Preference)
            $own = ($Step -replace '^New-Authentik') -replace 'y$', 'ie' -replace '$', 's'
            Mock Get-AuthentikSeededObject { @($script:LabObject[$Type]) } -ParameterFilter {
                $Type -ne $own -and $Type -ne 'Stages' -and $script:LabObject.ContainsKey($Type)
            }
            Mock Get-AuthentikSeededObject { }
            $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
            if ($Step -eq 'New-AuthentikUser') {
                $runArgs.AccountPassword = [System.Security.SecureString]::new()
                foreach ($character in 'lab'.ToCharArray()) { $runArgs.AccountPassword.AppendChar($character) }
            }

            $whole = & $Step @runArgs -ErrorAction Stop
            $wholeWrites = $script:LabWrite.Count
            foreach ($group in $script:LabObject.Groups) { $group.roles = @() }
            $script:LabRefuse = $Refused
            $script:LabWrite.Clear()
            $received = [System.Collections.Generic.List[object]]::new()
            try {
                & $Step @runArgs -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
            } catch {
                $received.Add($_)
            }

            $received | Should-BeCollection -Count 2
            $result = $received[0]
            $result.Errors | Should-BeCollection -Count 1
            $result.Errors[0] | Should-BeLikeString $Said
            $result.Errors[0] | Should-BeLikeString '*HTTP 403 from Authentik*'
            $received[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
            "$($received[1])" | Should-Be $result.Errors[0]

            # An object that stands is in the result, and nothing but what was refused is left out of the rest.
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            @(& $made $result).Count | Should-Be (@(& $made $whole).Count - $Lost)
            if ($Refused -like 'GET *') {
                # A stage that could be bound already is not bound a second time.
                $script:LabWrite.Count | Should-BeLessThan $wholeWrites
            } elseif ($Lost -eq 0) {
                $script:LabWrite.Count | Should-Be $wholeWrites
            }
        }
    }

    It 'says that <Step> could not update what exists when <Refused> is refused' -ForEach $script:UpdateCases {
        $expectedId = "Authentik$($Step -replace '^New-Authentik')NotCreated"
        if ($_.ContainsKey('Id')) { $expectedId = $_.Id }
        InModuleScope TestEnvironment -Parameters @{ Step = $Step; Refused = $Refused; Id = $expectedId } {
            param($Step, $Refused, $Id)
            Mock Get-AuthentikSeededObject { @($script:LabObject[$Type]) } -ParameterFilter {
                $script:LabObject.ContainsKey($Type)
            }
            Mock Get-AuthentikSeededObject { }
            $script:LabRefuse = $Refused

            $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
            $output = @(& $Step @runArgs -ErrorAction Continue 2>&1)

            # One entry: what exists is there for whatever refers to it.
            $output | Should-BeCollection -Count 2
            $output[0].Errors | Should-BeCollection -Count 1
            $output[0].Errors[0] | Should-BeLikeString 'Failed to update *: HTTP 403 from Authentik*'
            $output[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
        }
    }
}
