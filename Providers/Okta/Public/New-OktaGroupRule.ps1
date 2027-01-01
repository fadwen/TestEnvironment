function New-OktaGroupRule {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the group rules that populate the automatic groups
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaGroupRuleResult')]
    param(
        [Parameter()]
        [string[]]$RuleName,

        [Parameter()]
        [switch]$SkipActivation,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $dataPath = Get-OktaDataPath
    $rows = @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath 'OktaGroupRules.csv') -Encoding UTF8)
    $groupRows = @(Import-Csv -LiteralPath (Join-Path -Path $dataPath -ChildPath 'OktaGroups.csv') -Encoding UTF8)

    if ($RuleName) {
        $rows = @($rows | Where-Object { $RuleName -contains $_.Name })
        $unknown = @($RuleName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No rule definition for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaGroupRuleResult'
        TotalRules = $rows.Count
        CreatedRules = 0
        UpdatedRules = 0
        ActivatedRules = 0
        Rules = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    # The CSV names a target by its ASCII key; Okta knows it by its prefixed display name.
    $oktaNameByKey = @{}
    foreach ($groupRow in $groupRows) {
        $oktaNameByKey[$groupRow.Name] = '{0}-{1}' -f $connection.Prefix, $groupRow.DisplayName
    }

    try {
        $groupArgs = @{
            Prefix = $connection.Prefix
            SeedMarker = $connection.SeedMarker
            ErrorAction = 'Stop'
        }
        $existingGroups = @(Get-OktaSeededGroup @groupArgs)
        $groupIdByName = @{}
        foreach ($group in $existingGroups) { $groupIdByName[$group.profile.name] = $group.id }

        $requestArgs = @{
            Method = 'GET'
            Path = '/api/v1/groups/rules'
            Query = @{ limit = 200 }
            Paginate = $true
            ErrorAction = 'Stop'
        }
        $existingRules = @(Invoke-OktaRequest @requestArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $rules = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $ruleFullName = '{0}-Rule-{1}' -f $connection.Prefix, $row.Name
        $targetOktaName = $oktaNameByKey[$row.TargetGroup]

        if (-not $targetOktaName -or -not $groupIdByName.ContainsKey($targetOktaName)) {
            $message = ("Rule '$ruleFullName' targets group '$($row.TargetGroup)', which does not " +
                'exist. Run New-OktaGroup first. Skipped.')
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
            continue
        }

        $activate = (-not $SkipActivation) -and ([bool]::Parse($row.Activate))

        if (-not $PSCmdlet.ShouldProcess($ruleFullName, 'Create Okta group rule')) { continue }

        $body = @{
            type = 'group_rule'
            name = $ruleFullName
            conditions = @{
                people = @{
                    users = @{ exclude = @() }
                    groups = @{ exclude = @() }
                }
                expression = @{
                    value = $row.Expression
                    type = 'urn:okta:expression:1.0'
                }
            }
            actions = @{
                assignUserToGroups = @{ groupIds = @($groupIdByName[$targetOktaName]) }
            }
        }

        $action = 'create'
        $deactivation = $null
        try {
            $proofArgs = @{
                Type = 'GroupRules'
                Connection = $connection
                SeededGroupId = @($existingGroups | ForEach-Object { [string]$_.id })
            }
            $existing = Select-OktaSeededObject -Name $ruleFullName -Existing $existingRules @proofArgs

            if ($null -ne $existing) {
                $ruleId = $existing.id
                $action = 'update'

                # Okta refuses to modify an active rule.
                $rulePath = "/api/v1/groups/rules/$ruleId"
                $deactivation = Invoke-OktaDeactivation -Path $rulePath -InputObject $existing
                $rule = Invoke-OktaRequest -Method PUT -Path $rulePath -Body $body
                $result.UpdatedRules++
            } else {
                $rule = Invoke-OktaRequest -Method POST -Path '/api/v1/groups/rules' -Body $body
                $result.CreatedRules++
            }
        } catch {
            $left = ''
            $reason = $_.Exception.Message
            if ($null -ne $deactivation) {
                if ($deactivation.Deactivated) {
                    $left = ', which was deactivated for the update and is inactive now'
                }
                if ($deactivation.Refusal) {
                    $reason = ('{0}. It could not be deactivated before that: {1}' -f
                        $reason.TrimEnd('.'), $deactivation.Refusal)
                }
            }
            $errorArgs = @{
                Message = "Failed to $action rule '$ruleFullName'${left}: $reason"
                ErrorId = 'OktaGroupRuleNotCreated'
                TargetObject = $ruleFullName
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # A rule is inactive until it is activated, and was deactivated for an update.
        $isActive = $false
        if ($activate) {
            try {
                $null = Invoke-OktaRequest -Method POST -Path "/api/v1/groups/rules/$($rule.id)/lifecycle/activate"
                $isActive = $true
                $result.ActivatedRules++
            } catch {
                $errorArgs = @{
                    Message = "Rule '$ruleFullName' exists, but could not be activated: $($_.Exception.Message)"
                    ErrorId = 'OktaGroupRuleNotActivated'
                    TargetObject = $ruleFullName
                    InnerException = $_.Exception
                }
                Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            }
        }

        $rules.Add([PSCustomObject]@{
                PSTypeName = 'OktaGroupRule'
                Id = $rule.id
                Name = $ruleFullName
                TargetGroup = $targetOktaName
                Expression = $row.Expression
                Active = $isActive
            })
    }

    $result.Rules = $rules.ToArray()

    if ($result.ActivatedRules -gt 0) {
        Write-Verbose ('Group rules evaluate asynchronously; membership will appear shortly, and ' +
            'only for active users.')
    }

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
