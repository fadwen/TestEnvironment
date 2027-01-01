#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    One write of each seed step refused, under both error preferences. Each step wrote its error where
    the object failed, so under -ErrorAction Stop it ended there: the objects after it were not made, and
    there was no result. A caller that asked to stop gets the same work and the same result as one that did
    not, and the error after them.

    The error id says what became of the object. One that Okta refused to make or to update is not in the
    result. One that stands and lacks what a later request would have given it is there, and the id is
    another.

    The org is a stand-in. It takes every request but the one that a test has it refuse, and holds only the
    objects that the steps refer to. For the updates it also holds what an earlier run of the step made.
#>

BeforeDiscovery {
    $providerPath = $PSScriptRoot
    foreach ($level in 1..4) { $providerPath = Split-Path -Path $providerPath -Parent }
    foreach ($child in 'Providers', 'Okta', 'Public') {
        $providerPath = Join-Path -Path $providerPath -ChildPath $child
    }
    $steps = @(Get-ChildItem -LiteralPath $providerPath -File | ForEach-Object { $_.BaseName } |
            Where-Object { $_ -match '^New-Okta(?!Environment$|ServiceApp$)' })
    $script:StepCases = foreach ($step in $steps) {
        $id = ($step -replace '^New-', '') + 'NotCreated'
        # It makes nothing of its own: it adds attributes to the schemas that are there.
        if ($step -eq 'New-OktaProfileAttribute') { $id = 'OktaSchemaNotUpdated' }
        foreach ($preference in 'Stop', 'Continue') { @{ Step = $step; Id = $id; Preference = $preference } }
    }

    # Refused is the first request that matches.
    $later = @(
        @{
            Step = 'App'; Refused = 'PUT */groups/*'; Id = 'OktaAppGroupNotAssigned'
            Said = "App '*' exists, but group '*' could not be assigned to it: *"
        }
        @{
            Step = 'App'; Refused = 'POST */users'; Id = 'OktaAppUserNotAssigned'
            Said = "App '*' exists, but '*' could not be assigned to it: *"
        }
        @{
            Step = 'Group'; Refused = 'PUT */users/*'; Id = 'OktaGroupMemberNotAdded'
            Said = "Group '*' exists, but '*' could not be added: *"
        }
        @{
            Step = 'GroupRule'; Refused = 'POST */lifecycle/activate'; Id = 'OktaGroupRuleNotActivated'
            Said = "Rule '*' exists, but could not be activated: *"
        }
        @{
            Step = 'LinkedObject'; Refused = 'PUT */linkedObjects/*'; Id = 'OktaLinkNotCreated'
            Said = "Linked object '*' exists, but '* -> *' could not be linked: *"
        }
        @{
            Step = 'Policy'; Refused = 'POST */rules'; Id = 'OktaPolicyRuleNotCreated'
            Said = "Policy '*' exists, but its rule '*' could not be created: *"
        }
        @{
            Step = 'User'; Refused = 'POST */lifecycle/suspend'; Id = 'OktaUserNotSuspended'
            Said = "User '*' exists, but could not be suspended: *"
        }
    )
    $script:LaterCases = foreach ($case in $later) {
        foreach ($preference in 'Stop', 'Continue') { $case + @{ Preference = $preference } }
    }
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
            'OrgData', 'OrgHolds', 'OrgRefuse', 'OrgRefused', 'OrgRun', 'OrgWrite'
        )
    }
}

Describe 'A write that Okta refused' -Tag 'Unit', 'Safety' {
    BeforeAll {
        InModuleScope TestEnvironment {
            $script:OrgData = @{}
            foreach ($file in 'Users', 'Groups', 'NetworkZones', 'UserTypes') {
                $path = Join-Path -Path (Get-OktaDataPath) -ChildPath "Okta$file.csv"
                $script:OrgData[$file] = @(Import-Csv -LiteralPath $path -Encoding UTF8)
            }
        }
    }

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-OktaConnection {
                @{
                    OrgUrl = 'https://org.example.com'; Prefix = 'OKTALAB'; EmailDomain = 'oktalab.example.com'
                    SeedTag = 'OKTALAB-seed'; SeedMarker = '[OKTALAB-seed]'
                }
            }
            Mock Get-OktaSeededUser {
                foreach ($row in $script:OrgData.Users) {
                    $login = "$($row.LoginPrefix)@oktalab.example.com"
                    [PSCustomObject]@{
                        id = "user-$($row.LoginPrefix)"; profile = [PSCustomObject]@{ login = $login }
                    }
                }
            }
            Mock Get-OktaSeededGroup {
                foreach ($row in $script:OrgData.Groups) {
                    [PSCustomObject]@{
                        id = "group-$($row.Name)"
                        profile = [PSCustomObject]@{ name = "OKTALAB-$($row.DisplayName)" }
                    }
                }
            }
            Mock Get-OktaSeededObject {
                foreach ($row in $script:OrgData[$Type]) {
                    $name = "OKTALAB-$($row.Name)"
                    if ($Type -eq 'UserTypes') {
                        $name = Get-OktaUserTypeName -Prefix 'OKTALAB' -UserTypeKey $row.Name
                    }
                    $link = [PSCustomObject]@{ href = "https://org.example.com/schema/$name" }
                    [PSCustomObject]@{
                        id = "id-$name"; name = $name; _links = [PSCustomObject]@{ schema = $link }
                    }
                }
            }
            # Every write, with the object that was the answer.
            $script:OrgWrite = [System.Collections.Generic.List[object]]::new()
            # The pattern of the request to refuse, once. '*' is the first write, whichever that is.
            $script:OrgRefuse = $null
            $script:OrgRefused = $false
            # The writes of an earlier run, for an org that holds what it made.
            $script:OrgHolds = @()
            Mock Invoke-OktaRequest {
                $request = "$Method $Path"
                $isRead = $Method -eq 'GET'
                $answer = $null
                if (-not $isRead) {
                    $answer = [PSCustomObject]@{}
                    if ($Body) { $answer = $Body | ConvertTo-Json -Depth 12 | ConvertFrom-Json }
                    $id = "new-$($script:OrgWrite.Count)"
                    # What Okta says of a group that is made in it, and a part of the seed's proof.
                    if ($Path -eq '/api/v1/groups') {
                        $answer | Add-Member -MemberType NoteProperty -Name 'type' -Value 'OKTA_GROUP'
                    }
                    foreach ($pair in @('id', $id), @('status', 'ACTIVE'), @('priority', 1), @('_links', $null)) {
                        if (-not $answer.PSObject.Properties[$pair[0]]) {
                            $answer | Add-Member -MemberType NoteProperty -Name $pair[0] -Value $pair[1]
                        }
                    }
                    $script:OrgWrite.Add([PSCustomObject]@{ Request = $request; Path = $Path; Object = $answer })
                }
                if ($script:OrgRefuse -and -not $script:OrgRefused -and $request -like $script:OrgRefuse -and
                    (-not $isRead -or $script:OrgRefuse -like 'GET *')) {
                    $script:OrgRefused = $true
                    throw 'HTTP 403 from Okta'
                }
                if (-not $isRead) { return $answer }
                $made = @($script:OrgHolds | Where-Object { $_.Request -like 'POST *' })
                if ($Path -like '/api/v1/users/*') {
                    $login = [uri]::UnescapeDataString(($Path -split '/')[-1])
                    $made | Where-Object { $_.Path -eq '/api/v1/users' } | ForEach-Object { $_.Object } |
                        Where-Object { $_.profile.login -eq $login }
                    return
                }
                $made | Where-Object { $_.Path -eq $Path } | ForEach-Object { $_.Object }
            }
            # Runs the step as its caller would, and gives what the caller received, in that order.
            $script:OrgRun = @{ Ended = $false }
            function script:Invoke-OrgStep {
                param($Step, $Preference)
                $script:OrgWrite.Clear()
                $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }
                if ($Step -eq 'New-OktaUser') {
                    $runArgs.AccountPassword = [System.Security.SecureString]::new()
                    foreach ($character in 'lab'.ToCharArray()) { $runArgs.AccountPassword.AppendChar($character) }
                }
                $script:OrgRun.Ended = $false
                try {
                    & $Step @runArgs -ErrorAction $Preference 2>&1
                } catch {
                    $script:OrgRun.Ended = $true
                    $_
                }
            }
        }
    }

    AfterEach {
        InModuleScope TestEnvironment { Remove-Item -LiteralPath 'function:script:Invoke-OrgStep' }
    }

    It 'costs <Step> only the object it was for, and is written after the result, under <Preference>' -ForEach (
        $script:StepCases
    ) {
        InModuleScope TestEnvironment -Parameters @{ Step = $Step; Id = $Id; Preference = $Preference } {
            param($Step, $Id, $Preference)
            $whole = Invoke-OrgStep -Step $Step -Preference Stop
            $whole.Errors | Should-BeCollection -Count 0

            $script:OrgRefuse = '*'
            $received = @(Invoke-OrgStep -Step $Step -Preference $Preference)

            $script:OrgRun.Ended | Should-Be ($Preference -eq 'Stop')
            $received | Should-BeCollection -Count 2
            $result = $received[0]
            $result.Errors | Should-BeCollection -Count 1
            $result.Errors[0] | Should-BeLikeString 'Failed to * HTTP 403 from Okta'

            $received[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            "$($received[1])" | Should-Be $result.Errors[0]
            $received[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
            $received[1].TargetObject | Should-NotBeNull

            # One object is missing and the rest are there. The data has one linked object and one user type.
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            $rest = @(& $made $result).Count
            if ($Step -eq 'New-OktaProfileAttribute') {
                # A schema takes its attributes in one request, and there are two schemas.
                $rest | Should-BeGreaterThan 0
                $rest | Should-BeLessThan @(& $made $whole).Count
            } else {
                $rest | Should-Be (@(& $made $whole).Count - 1)
            }
            if ($Step -notin 'New-OktaLinkedObject', 'New-OktaUserType') {
                $script:OrgWrite.Count | Should-BeGreaterThan 1
            }
        }
    }

    It 'gives <Id> when <Step> is refused <Refused>, after the result, under <Preference>' -ForEach (
        $script:LaterCases
    ) {
        $case = @{ Step = "New-Okta$Step"; Refused = $Refused; Id = $Id; Said = $Said; Preference = $Preference }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Refused, $Id, $Said, $Preference)
            $whole = Invoke-OrgStep -Step $Step -Preference Stop
            $wholeWrites = $script:OrgWrite.Count

            $script:OrgRefuse = $Refused
            $received = @(Invoke-OrgStep -Step $Step -Preference $Preference)

            $script:OrgRun.Ended | Should-Be ($Preference -eq 'Stop')
            $received | Should-BeCollection -Count 2
            $result = $received[0]
            $result.Errors | Should-BeCollection -Count 1
            $result.Errors[0] | Should-BeLikeString $Said
            $result.Errors[0] | Should-BeLikeString '*HTTP 403 from Okta'
            $received[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
            "$($received[1])" | Should-Be $result.Errors[0]

            # The object stands and is in the result, and everything else was sent.
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            @(& $made $result).Count | Should-Be @(& $made $whole).Count
            $script:OrgWrite.Count | Should-Be $wholeWrites
        }
    }

    It 'says what it could not do with a <Step> that exists when <Refused> is refused' -ForEach @(
        @{
            Step = 'Group'; Refused = 'PUT /api/v1/groups/new-*'; Id = 'OktaGroupNotCreated'
            Said = "Failed to update group '*': *"
        }
        @{
            Step = 'GroupRule'; Refused = 'PUT /api/v1/groups/rules/*'; Id = 'OktaGroupRuleNotCreated'
            Said = "Failed to update rule '*', which was deactivated for the update and is inactive now: *"
        }
        @{
            Step = 'User'; Refused = 'POST /api/v1/users/*'; Id = 'OktaUserNotCreated'
            Said = 'Failed to update *@oktalab.example.com: *'
        }
        @{
            Step = 'App'; Refused = 'GET */users'; Id = 'OktaAppUserNotAssigned'
            Said = "App '*' exists, but its users could not be read, so this run assigned none: *"
        }
        @{
            Step = 'Policy'; Refused = 'GET */rules'; Id = 'OktaPolicyRuleNotRead'
            Said = "Policy '*' exists, but its rules could not be read, so rule '*' was neither found nor *"
        }
    ) {
        $case = @{ Step = "New-Okta$Step"; Refused = $Refused; Id = $Id; Said = $Said }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Refused, $Id, $Said)
            $null = Invoke-OrgStep -Step $Step -Preference Stop
            $script:OrgHolds = @($script:OrgWrite)

            $script:OrgRefuse = $Refused
            $received = @(Invoke-OrgStep -Step $Step -Preference Continue)

            $received | Should-BeCollection -Count 2
            $received[0].Errors | Should-BeCollection -Count 1
            $received[0].Errors[0] | Should-BeLikeString $Said
            $received[1].FullyQualifiedErrorId | Should-Be "$Id,$Step"
            # Nothing is made a second time. An update of a user is a POST to the user, and activating is one too.
            @($script:OrgWrite | ForEach-Object { $_.Request } |
                    Where-Object { $_ -match '^POST (?!/api/v1/users/|.*/lifecycle/)' }) | Should-BeCollection @()
        }
    }

    It 'gives <Property> of a <Step> as Okta has it, and not as the data wants it' -ForEach @(
        @{ Step = 'App'; Property = 'Groups'; Refused = 'PUT */groups/*' }
        @{ Step = 'App'; Property = 'DirectUsers'; Refused = 'POST */users' }
        @{ Step = 'Group'; Property = 'Members'; Refused = 'PUT */users/*' }
        @{ Step = 'GroupRule'; Property = 'Active'; Refused = 'POST */lifecycle/activate' }
        @{ Step = 'LinkedObject'; Property = 'Links'; Refused = 'PUT */linkedObjects/*' }
        @{ Step = 'Policy'; Property = 'Rule'; Refused = 'POST */rules' }
        @{ Step = 'User'; Property = 'Status'; Refused = 'POST */lifecycle/suspend' }
    ) {
        $case = @{ Step = "New-Okta$Step"; Name = $Property; Refused = $Refused }
        InModuleScope TestEnvironment -Parameters $case {
            param($Step, $Name, $Refused)
            # How many memberships, active rules, rules or suspended users the objects of a result hold.
            $count = {
                param($of, $name)
                $objects = @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value
                @($objects | ForEach-Object { $_.$name } |
                        Where-Object { $_ -and [string]$_ -notin 'ACTIVE', 'STAGED' }).Count
            }
            $whole = & $count (Invoke-OrgStep -Step $Step -Preference Stop) $Name
            $whole | Should-BeGreaterThan 0

            $script:OrgRefuse = $Refused
            $result = @(Invoke-OrgStep -Step $Step -Preference Continue)[0]

            & $count $result $Name | Should-Be ($whole - 1)
        }
    }
}
