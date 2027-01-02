function New-AuthentikPolicy {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Authentik policies and binds them to applications
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('AuthentikPolicyResult')]
    param(
        [Parameter()]
        [string[]]$PolicyName,

        [Parameter()]
        [switch]$SkipBinding,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikPolicies.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($PolicyName) {
        $rows = @($rows | Where-Object { $PolicyName -contains $_.Name })
        $unknown = @($PolicyName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    # Each policy type has its own endpoint for create and update, and one shared endpoint for
    # listing and deleting. The model name is what the shared listing reports, so an existing
    # policy can be updated at the endpoint its type owns.
    $typePath = @{
        Expression = 'expression'
        Password = 'password'
        Reputation = 'reputation'
        GeoIP = 'geoip'
        EventMatcher = 'event_matcher'
    }
    $typeByModel = @{
        'authentik_policies_expression.expressionpolicy' = 'Expression'
        'authentik_policies_password.passwordpolicy' = 'Password'
        'authentik_policies_reputation.reputationpolicy' = 'Reputation'
        'authentik_policies_geoip.geoippolicy' = 'GeoIP'
        'authentik_policies_event_matcher.eventmatcherpolicy' = 'EventMatcher'
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikPolicyResult'
        TotalPolicies = $rows.Count
        CreatedPolicies = 0
        UpdatedPolicies = 0
        BindingsCreated = 0
        Policies = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Policies @listArgs)) {
            $existingByName[[string]$existing.name] = $existing
        }

        $targetBySlug = @{}
        if (-not $SkipBinding) {
            foreach ($application in (Get-AuthentikSeededObject -Type Applications @listArgs)) {
                $targetBySlug[[string]$application.slug] = [string]$application.pbm_uuid
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $policies = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.Name
        $type = if ($row.Type) { $row.Type } else { 'Expression' }

        if (-not $typePath.ContainsKey($type)) {
            $message = "Policy '$name' has type '$type', which the seed cannot create. Skipped."
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($name, "Create Authentik $type policy")) { continue }

        $action = if ($existingByName.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $body = @{ name = $name; execution_logging = $false }
            if ($type -eq 'Expression') {
                $body.expression = $row.Expression.Replace('{prefix}', $marker.Prefix).Replace('`n', "`n")
            }
            $settings = ConvertFrom-AuthentikSetting -Text $row.Settings
            foreach ($key in $settings.Keys) { $body[$key] = $settings[$key] }

            $policy = $null
            if ($existingByName.ContainsKey($name)) {
                $existing = $existingByName[$name]
                $existingType = $typeByModel[[string]$existing.meta_model_name]
                if ($existingType -and $existingType -ne $type) {
                    throw ("A policy named '$name' already exists as a $existingType policy; the seed defines " +
                        "it as $type. Remove it first.")
                }
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/policies/$($typePath[$type])/$($existing.pk)/"
                    Body = $body
                    Connection = $connection
                }
                $policy = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedPolicies++
                Write-Verbose "Updated $type policy $name"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = "/policies/$($typePath[$type])/"
                    Body = $body
                    Connection = $connection
                }
                $policy = Invoke-AuthentikRequest @requestArgs
                $result.CreatedPolicies++
                Write-Verbose "Created $type policy $name"
            }
        } catch {
            $errorArgs = @{
                Message = "Failed to $action policy '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikPolicyNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # The policy stands from here on, so it is in the result whatever becomes of its binding. Authentik
        # answers how many objects a policy is bound to: one that existed can be bound already.
        $boundTo = $policy.PSObject.Properties['bound_to']
        $isBound = $null -ne $boundTo -and [int]$boundTo.Value -gt 0
        $seededPolicy = [PSCustomObject]@{
            PSTypeName = 'AuthentikPolicy'
            Id = [string]$policy.pk
            Key = $row.Name
            Name = $name
            Type = $type
            Target = $null
            Bound = $isBound
            Order = $(if ($row.Order -match '^\d+$') { [int]$row.Order } else { $null })
            Enabled = ($row.Enabled -eq 'TRUE')
        }
        $policies.Add($seededPolicy)
        if ($SkipBinding -or -not $row.Target) { continue }

        $targetSlug = '{0}-{1}' -f $marker.SlugPrefix, $row.Target
        if (-not $targetBySlug.ContainsKey($targetSlug)) {
            $outcome = if ($isBound) { 'It keeps the bindings it had.' } else { 'It is not bound to anything.' }
            $message = ("Policy '$name' targets application '$targetSlug', which does not exist, or is not " +
                "one the seed may use. $outcome")
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
            continue
        }

        try {
            $target = $targetBySlug[$targetSlug]
            $requestArgs = @{
                Method = 'GET'
                Path = '/policies/bindings/'
                Query = @{ policy = [string]$policy.pk; target = $target }
                Connection = $connection
                Paginate = $true
            }
            $existingBindings = @(Invoke-AuthentikRequest @requestArgs)
            if ($existingBindings.Count -eq 0) {
                $requestArgs = @{ Method = 'POST'; Path = '/policies/bindings/'; Connection = $connection }
                $null = Invoke-AuthentikRequest @requestArgs -Body @{
                    policy = [string]$policy.pk
                    target = $target
                    order = [int]$row.Order
                    enabled = ($row.Enabled -eq 'TRUE')
                    negate = ($row.Negate -eq 'TRUE')
                }
                $result.BindingsCreated++
            }
            $seededPolicy.Target = $targetSlug
            $seededPolicy.Bound = $true
        } catch {
            $errorArgs = @{
                Message = ("Policy '$name' was ${action}d, but could not be bound to '${targetSlug}': " +
                    $_.Exception.Message)
                ErrorId = 'AuthentikPolicyNotBound'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Policies = $policies.ToArray()

    Write-Verbose ("Policies: $($result.CreatedPolicies) created, $($result.UpdatedPolicies) updated, " +
        "$($result.BindingsCreated) bindings, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
