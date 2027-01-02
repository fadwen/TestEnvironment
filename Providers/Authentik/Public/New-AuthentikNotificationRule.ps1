function New-AuthentikNotificationRule {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded notification rules and the webhook transports they deliver to
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikNotificationRuleResult')]
    param(
        [Parameter()]
        [string[]]$RuleName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikNotificationRules.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($RuleName) {
        $rows = @($rows | Where-Object { $RuleName -contains $_.Name })
        $unknown = @($RuleName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikNotificationRuleResult'
        TotalRules = $rows.Count
        CreatedRules = 0
        UpdatedRules = 0
        TransportsCreated = 0
        Rules = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingRuleByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type NotificationRules @listArgs)) {
            $existingRuleByName[[string]$existing.name] = $existing
        }
        $existingTransportByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type NotificationTransports @listArgs)) {
            $existingTransportByName[[string]$existing.name] = $existing
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $rules = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.Name
        $transportName = '{0}{1}' -f $marker.Prefix, $row.TransportName

        if (-not $PSCmdlet.ShouldProcess($name, 'Create Authentik notification rule')) { continue }

        $action = if ($existingRuleByName.ContainsKey($name)) { 'update' } else { 'create' }
        $newTransport = $null
        try {
            $transportPk = $null
            if ($existingTransportByName.ContainsKey($transportName)) {
                $transportPk = [string]$existingTransportByName[$transportName].pk
            } else {
                $requestArgs = @{ Method = 'POST'; Path = '/events/transports/'; Connection = $connection }
                $transport = Invoke-AuthentikRequest @requestArgs -Body @{
                    name = $transportName
                    mode = 'webhook'
                    webhook_url = $row.WebhookUrl
                    send_once = ($row.SendOnce -eq 'TRUE')
                }
                $transportPk = [string]$transport.pk
                $existingTransportByName[$transportName] = $transport
                $result.TransportsCreated++
                $newTransport = $transportName
                Write-Verbose "Created transport $transportName"
            }

            $body = @{
                name = $name
                transports = @($transportPk)
                severity = $row.Severity
            }

            $rule = $null
            if ($existingRuleByName.ContainsKey($name)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/events/rules/$($existingRuleByName[$name].pk)/"
                    Body = $body
                    Connection = $connection
                }
                $rule = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedRules++
                Write-Verbose "Updated rule $name"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/events/rules/'
                    Body = $body
                    Connection = $connection
                }
                $rule = Invoke-AuthentikRequest @requestArgs
                $result.CreatedRules++
                Write-Verbose "Created rule $name"
            }

            $rules.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikNotificationRule'
                    Id = [string]$rule.pk
                    Key = $row.Name
                    Name = $name
                    Severity = $row.Severity
                    Transport = $transportName
                    SendOnce = ($row.SendOnce -eq 'TRUE')
                })
        } catch {
            $message = "Failed to $action notification rule '$name': $($_.Exception.Message)"
            if ($newTransport) {
                $message = ("Failed to $action notification rule '$name': $(Get-TestErrorMessage -ErrorRecord $_). " +
                    "Its transport '$newTransport' was created and no rule uses it. A new run takes it.")
            }
            $errorArgs = @{
                Message = $message
                ErrorId = 'AuthentikNotificationRuleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Rules = $rules.ToArray()

    Write-Verbose ("Notification rules: $($result.CreatedRules) created, $($result.UpdatedRules) updated, " +
        "$($result.TransportsCreated) transports, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
