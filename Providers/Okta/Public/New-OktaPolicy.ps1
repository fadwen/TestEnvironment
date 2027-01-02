function New-OktaPolicy {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded sign-on and password policies, with their rules
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('OktaPolicyResult')]
    param(
        [Parameter()]
        [string[]]$PolicyName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $dataPath = Get-OktaDataPath
    $rows = @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath 'OktaPolicies.csv') -Encoding UTF8)

    if ($PolicyName) {
        $rows = @($rows | Where-Object { $PolicyName -contains $_.Name })
        $unknown = @($PolicyName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No policy definition for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaPolicyResult'
        TotalPolicies = $rows.Count
        CreatedPolicies = 0
        ExistingPolicies = 0
        RulesCreated = 0
        RulesUpdated = 0
        Policies = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    try {
        $groups = Get-OktaSeedReference -Type Groups -Connection $connection -ErrorAction Stop
        $zones = Get-OktaSeedReference -Type NetworkZones -Connection $connection -ErrorAction Stop
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $policies = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}-{1}' -f $connection.Prefix, $row.Name

        $groupIds = @(
            foreach ($key in @($row.Groups -split ';' | Where-Object { $_ })) {
                if ($groups.ByKey.ContainsKey($key)) { $groups.ByKey[$key].id } else {
                    $reason = Get-OktaMissingReferenceReason -Reference $groups -Key $key -Step 'New-OktaPolicy'
                    $message = "Policy '$name' scopes to group '$key', $reason. Skipped."
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                }
            }
        )

        if ($groupIds.Count -eq 0) {
            # A policy with no group condition applies to everybody in the org. Creating one by
            # accident because a group lookup failed is exactly the kind of mistake that locks
            # people out, so this refuses rather than falling back to org-wide.
            $message = ("Policy '$name' resolved no groups, so it was not created. An " +
                'unscoped policy would apply to the whole org.')
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($name, "Create Okta policy ($($row.Type))")) { continue }

        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/api/v1/policies'
                Query = @{ type = $row.Type; limit = 200 }
                Paginate = $true
            }
            $existingPolicies = @(Invoke-OktaRequest @requestArgs)
            $proofArgs = @{ Type = 'Policies'; Connection = $connection }
            $existing = Select-OktaSeededObject -Name $name -Existing $existingPolicies @proofArgs

            # A policy that exists is reused as it is, so the groups in the result are its own.
            $scopeIds = $groupIds
            if ($null -ne $existing) {
                $policy = $existing
                $scope = $existing
                foreach ($part in 'conditions', 'people', 'groups', 'include') {
                    $value = $null
                    if ($null -ne $scope -and $scope.PSObject.Properties[$part]) { $value = $scope.$part }
                    $scope = $value
                }
                $scopeIds = @($scope | Where-Object { $_ })
                $result.ExistingPolicies++
                Write-Verbose "Reusing policy $name"
            } else {
                $body = [ordered]@{
                    type = $row.Type
                    name = $name
                    description = '{0} {1}' -f $row.Description, $connection.SeedMarker
                    status = 'ACTIVE'
                    conditions = @{ people = @{ groups = @{ include = $groupIds } } }
                }

                if ($row.Type -eq 'PASSWORD') {
                    $complexity = [ordered]@{
                        minLowerCase = 1; minUpperCase = 1; minNumber = 1; minSymbol = 1
                    }
                    if ($row.MinLength) { $complexity.minLength = [int]$row.MinLength }

                    $age = [ordered]@{ expireWarnDays = 7; historyCount = 4 }
                    if ($row.MaxAgeDays) { $age.maxAgeDays = [int]$row.MaxAgeDays }

                    $body.settings = @{ password = @{ complexity = $complexity; age = $age } }
                }

                $policy = Invoke-OktaRequest -Method POST -Path '/api/v1/policies' -Body $body
                $result.CreatedPolicies++
                Write-Verbose "Created policy $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to create policy '$name': $($_.Exception.Message)"
                ErrorId = 'OktaPolicyNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $ruleName = $null
        if ($row.RuleName) {
            $ruleName = '{0}-{1}' -f $connection.Prefix, $row.RuleName
            try {
                $existingRules = @(Invoke-OktaRequest -Method GET -Path "/api/v1/policies/$($policy.id)/rules" |
                        Where-Object { $_.name -eq $ruleName })
            } catch {
                # Not "could not be created": on a later run the rule is normally there.
                $errorArgs = @{
                    Message = ("Policy '$name' exists, but its rules could not be read, so rule '$ruleName' was " +
                        "neither found nor created: $($_.Exception.Message)")
                    ErrorId = 'OktaPolicyRuleNotRead'
                    TargetObject = $name
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                $ruleName = $null
            }
        }
        if ($ruleName) {
            # A rule that is there is left as it is, apart from the zone that the seed gives it: one that was
            # made without it lets people in from anywhere, and one whose zone was made again names the id
            # of the old zone.
            $rule = if ($existingRules.Count -gt 0) { $existingRules[0] } else { $null }
            $network = @{ connection = 'ANYWHERE' }
            $isToUpdate = $false
            if ($row.RuleZone) {
                $connectionPath = 'conditions.network.connection'
                $given = [string](Get-OktaObjectProperty -InputObject $rule -Path $connectionPath)
                if ($zones.ByKey.ContainsKey($row.RuleZone)) {
                    $zoneId = [string]$zones.ByKey[$row.RuleZone].id
                    $network = @{ connection = 'ZONE'; include = @($zoneId) }
                    $included = @(Get-OktaObjectProperty -InputObject $rule -Path 'conditions.network.include' |
                            Where-Object { $_ })
                    $isToUpdate = ($null -ne $rule -and
                        ($given -ne 'ZONE' -or $included.Count -ne 1 -or $included[0] -cne $zoneId))
                } else {
                    $reasonArgs = @{ Reference = $zones; Key = $row.RuleZone; Step = 'New-OktaPolicy' }
                    $reason = Get-OktaMissingReferenceReason @reasonArgs
                    $until = if ($null -eq $rule -or $given -ne 'ZONE') {
                        'Until then the rule lets people sign in from ANYWHERE'
                    } else {
                        'The rule was left as it is'
                    }
                    $message = ("Policy '$name' rule references seeded zone '$($row.RuleZone)', " +
                        "$reason. $until.")
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                }
            }

            try {
                if ($null -eq $rule -or $isToUpdate) {
                    $session = [ordered]@{ usePersistentCookie = $false }
                    if ($row.MaxSessionIdleMinutes) {
                        $session.maxSessionIdleMinutes = [int]$row.MaxSessionIdleMinutes
                    }
                    if ($row.MaxSessionLifetimeMinutes) {
                        $session.maxSessionLifetimeMinutes = [int]$row.MaxSessionLifetimeMinutes
                    }

                    $ruleBody = @{
                        type = 'SIGN_ON'
                        name = $ruleName
                        conditions = @{ network = $network; authContext = @{ authType = 'ANY' } }
                        actions = @{ signon = @{
                                access = $row.RuleAccess
                                requireFactor = $false
                                session = $session
                            }
                        }
                    }
                    $rulePath = "/api/v1/policies/$($policy.id)/rules"
                    if ($isToUpdate) {
                        # Okta replaces the whole rule, so it gets everything that the seed gives it.
                        $null = Invoke-OktaRequest -Method PUT -Path "$rulePath/$($rule.id)" -Body $ruleBody
                        $result.RulesUpdated++
                        Write-Verbose "Updated rule $ruleName with its network zone"
                    } else {
                        $null = Invoke-OktaRequest -Method POST -Path $rulePath -Body $ruleBody
                        $result.RulesCreated++
                        Write-Verbose "Created rule $ruleName"
                    }
                }
            } catch {
                $errorArgs = @{
                    Message = ("Policy '$name' exists, but its rule '$ruleName' could not be created: " +
                        $_.Exception.Message)
                    ErrorId = 'OktaPolicyRuleNotCreated'
                    TargetObject = $name
                    InnerException = $_.Exception
                }
                if ($isToUpdate) {
                    $errorArgs.Message = ("Policy '$name' exists, but its rule '$ruleName' could not be given " +
                        "the network zone '$($row.RuleZone)': $($_.Exception.Message)")
                    $errorArgs.ErrorId = 'OktaPolicyRuleNotUpdated'
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
                if (-not $isToUpdate) { $ruleName = $null }
            }
        }

        $policies.Add([PSCustomObject]@{
                PSTypeName = 'OktaPolicy'
                Id = $policy.id
                Key = $row.Name
                Name = $name
                Type = $row.Type
                Priority = $policy.priority
                Rule = $ruleName
                Groups = @(
                    foreach ($id in $scopeIds) {
                        if ($groups.KeyById.ContainsKey($id)) { $groups.KeyById[$id] } else { $id }
                    }
                )
            })
    }

    $result.Policies = $policies.ToArray()

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
