function New-FreeIPACertMapRule {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded certificate identity mapping rules
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('FreeIPACertMapRuleResult')]
    param(
        [Parameter()]
        [string[]]$RuleName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-FreeIPAConnection
    $marker = Get-FreeIPASeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-FreeIPADataPath) -ChildPath 'FreeIPACertMapRules.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    if ($RuleName) {
        $rows = @($rows | Where-Object { $RuleName -contains $_.Name })
        $unknown = @($RuleName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'FreeIPACertMapRuleResult'
        TotalRules = $rows.Count
        CreatedRules = 0
        UpdatedRules = 0
        Rules = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existing = @{}
        foreach ($entry in (Get-FreeIPASeededObject -Type CertMapRules @listArgs)) {
            $existing[[string](@($entry.cn)[0])] = $entry
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    # The seed domain appears in a match rule escaped for a regular expression, so the
    # realm's domain goes in escaped the same way; {realm} is the realm's own name, for the
    # rule that matches the certificates its CA issued.
    $substitute = {
        param($text)
        ([string]$text).Replace([regex]::Escape($script:FreeIPADefaultSeedDomain), [regex]::Escape($connection.Domain)).Replace('{realm}', [regex]::Escape([string]$connection.Realm))
    }

    $rules = [System.Collections.Generic.List[object]]::new()
    foreach ($row in $rows) {
        $name = Resolve-FreeIPASeedName -Key $row.Name -Marker $marker -Connection $connection
        if (-not $PSCmdlet.ShouldProcess($name, 'Create FreeIPA certificate mapping rule')) { continue }
        $action = if ($existing.ContainsKey($name)) { 'update' } else { 'create' }
        try {
            $options = @{
                description = ('{0} {1}' -f $row.Description, $marker.Marker).Trim()
                ipacertmapmatchrule = & $substitute $row.MatchRule
                ipacertmapmaprule = $row.MapRule
            }
            if ($row.Priority -match '^\d+$') { $options['ipacertmappriority'] = [int]$row.Priority }

            if ($existing.ContainsKey($name)) {
                $null = Invoke-FreeIPARequest -Method 'certmaprule_mod' -Arguments $name -Options $options -Connection $connection -IgnoreError 'EmptyModlist'
                $result.UpdatedRules++
            } else {
                $null = Invoke-FreeIPARequest -Method 'certmaprule_add' -Arguments $name -Options $options -Connection $connection
                $result.CreatedRules++
                Write-Verbose "Created certificate mapping rule $name"
            }
        } catch {
            $errorArgs = @{
                Message = ("Failed to $action certificate mapping rule '$name': " +
                    $_.Exception.Message)
                ErrorId = 'FreeIPACertMapRuleNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        $stateArgs = @{
            Noun = 'certmaprule'
            Name = $name
            Disable = $row.Enabled -eq 'FALSE'
            IsNew = $action -eq 'create'
            What = "Certificate mapping rule '$name'"
            ErrorId = 'FreeIPACertMapRuleStateNotSet'
            Connection = $connection
            # Asked for with the rule.
            Confirm = $false
        }
        $isEnabled = Set-FreeIPARuleState -ErrorList $result.Errors -RecordList $passOn @stateArgs
        $rules.Add([PSCustomObject]@{
                Key = $row.Name
                Name = $name
                Enabled = $isEnabled
                Priority = $row.Priority
            })
    }

    $result.Rules = $rules.ToArray()
    Write-Verbose "Certificate mapping rules: $($result.CreatedRules) created, $($result.UpdatedRules) updated, $($result.Errors.Count) problems"
    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
