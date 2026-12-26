function Repair-TestEnvironment {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Puts back what verification found missing, re-running only the steps that own it
    #>

    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType('TestEnvironmentRepair')]
    param(
        [Parameter()]
        [switch]$SkipMembership
    )

    begin {
        if (-not $script:ActiveProvider) {
            Write-Error 'Not connected. Run Connect-TestEnvironment -Provider <name> first.' -ErrorAction Stop
            return
        }
    }

    process {
        $provider = $script:ActiveProvider
        $verify = 'Test-{0}Environment' -f $provider
        $seed = 'New-{0}Environment' -f $provider
        foreach ($target in $verify, $seed) {
            if (-not (Get-Command -Name $target -ErrorAction SilentlyContinue)) {
                Write-Error "The $provider provider does not implement $target." -ErrorAction Stop
                return
            }
        }
        $mapName = '{0}RepairStep' -f $provider
        $map = Get-Variable -Name $mapName -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if (-not $map) {
            $message = ("The $provider provider does not say which seed step owns which check, " +
                'so it cannot be repaired.')
            Write-Error $message -ErrorAction Stop
            return
        }

        Write-TestMessage -Message "Repairing the $provider seed" -Type Header
        $before = & $verify -Quiet -SkipMembership:$SkipMembership
        $failed = @($before.Checks | Where-Object { $_.Passed -eq $false })
        $result = [ordered]@{
            PSTypeName = 'TestEnvironmentRepair'
            Provider = $provider
            Before = $before
            StepsRun = @()
            SeedResult = $null
            After = $null
            Repaired = $null
        }

        if ($failed.Count -eq 0) {
            Write-TestMessage -Message 'Nothing to repair: every check passed.' -Type Success
            $result.Repaired = $true
            return [PSCustomObject]$result
        }

        # The steps that own what failed, plus what every repair needs around them.
        $steps = [System.Collections.Generic.List[string]]::new()
        $unowned = [System.Collections.Generic.List[string]]::new()
        foreach ($check in $failed) {
            $name = [string]$check.Name
            if ($map.Step.ContainsKey($name)) {
                if (-not $steps.Contains($map.Step[$name])) { $steps.Add($map.Step[$name]) }
            } else {
                $unowned.Add($name)
            }
            if (@($check.Unexpected).Count -gt 0) {
                $sample = Format-TestEnvironmentSample -Item $check.Unexpected -Limit 3
                $format = ('{0}: {1} object(s) the data does not describe are left alone; ' +
                    'teardown removes them ({2})')
                $line = $format -f $name, @($check.Unexpected).Count, $sample
                Write-TestMessage -Message $line -Type Warning
            }
        }
        foreach ($name in $unowned) {
            Write-Warning "No seed step owns the check '$name', so it cannot be repaired here."
        }
        if ($steps.Count -eq 0) {
            Write-TestMessage -Message 'Nothing a seed step can put back.' -Type Warning
            $result.Repaired = $false
            return [PSCustomObject]$result
        }
        # A provider that works out the expected memberships from what exists cannot fail the ones that
        # hang on a missing object, so its map names the steps whose objects decide who is in a group.
        if (-not $SkipMembership -and $map.ContainsKey('Membership')) {
            $restoresMember = @($map.Membership.After | Where-Object { $steps.Contains($_) }).Count -gt 0
            if ($restoresMember -and -not $steps.Contains($map.Membership.Step)) {
                $steps.Add($map.Membership.Step)
            }
        }
        foreach ($always in @($map.Always)) { if (-not $steps.Contains($always)) { $steps.Add($always) } }

        # The orchestrator takes what to leave out; the rest of its steps are the ones to run.
        $skipParameter = (Get-Command -Name $seed).Parameters['Skip']
        $validateSet = @($skipParameter.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })
        $allSteps = @($validateSet[0].ValidValues)
        $ordered = @($allSteps | Where-Object { $steps.Contains($_) })
        $skip = @($allSteps | Where-Object { -not $steps.Contains($_) })
        $result.StepsRun = $ordered

        $failedNames = @($failed | ForEach-Object { $_.Name }) -join ', '
        $line = 'Failed: {0}. Re-running {1}.' -f $failedNames, ($ordered -join ', ')
        Write-TestMessage -Message $line -Type Info
        if (-not $PSCmdlet.ShouldProcess($provider, "Re-run the $($ordered -join ', ') step(s) of $seed")) {
            return [PSCustomObject]$result
        }

        $seedArguments = @{ PassThru = $true }
        if ($skip.Count -gt 0) { $seedArguments['Skip'] = $skip }

        # What ends either call is kept until this command's own result is written. The AD, Entra,
        # PingOne and OneLogin seeds write their result before the errors of their steps, so it is here
        # also when they end on one, and the passwords of the accounts and users that a repair created
        # are nowhere else. Authentik, FreeIPA and Okta write the error of a step as it fails, and under Stop end
        # without a result.
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        $seedCall = Invoke-TestResultCall -Call { & $seed @seedArguments }
        $result.SeedResult = $seedCall.Result
        if ($null -ne $seedCall.Failure) { $passOn.Add($seedCall.Failure) }

        # Users put back do not get the password of the first seed, which nothing has kept.
        $operations = $null
        if ($null -ne $seedCall.Result -and $seedCall.Result.PSObject.Properties['Operations']) {
            $operations = $seedCall.Result.Operations
        }
        if ($operations -is [System.Collections.IDictionary] -and $operations.Contains('Users') -and
            $operations['Users'] -is [System.Collections.IDictionary] -and
            $operations['Users'].Contains('Results')) {
            $userResult = $operations['Users']['Results']
            if ($null -ne $userResult -and $userResult.PSObject.Properties['GeneratedPassword'] -and
                $userResult.GeneratedPassword) {
                Write-Warning ('The users that this repair created have a new generated password, not the one ' +
                    'of the users that were there. It is only in SeedResult.Operations.Users.Results.' +
                    'GeneratedPassword of the result.')
            }
        }

        $verifyCall = Invoke-TestResultCall -Call { & $verify -Quiet -SkipMembership:$SkipMembership }
        $after = $verifyCall.Result
        if ($null -ne $verifyCall.Failure) { $passOn.Add($verifyCall.Failure) }
        $result.After = $after
        $result.Repaired = $null -ne $after -and [bool]$after.Passed

        if ($null -eq $after) {
            # With the reason: under Stop the first kept error ends the command, and when the seed
            # failed as well, the verification's is the second.
            $reason = 'it gave no result'
            if ($null -ne $verifyCall.Failure) {
                $reason = Get-TestErrorMessage -ErrorRecord $verifyCall.Failure
            }
            $line = "Not known to be repaired: the verification failed: $reason."
            Write-TestMessage -Message $line -Type Warning
        } elseif ($after.Passed) {
            Write-TestMessage -Message 'Repaired: every check passes.' -Type Success
        } else {
            $stillFailed = @($after.Checks | Where-Object { $_.Passed -eq $false })
            $stillFailedNames = @($stillFailed | ForEach-Object { $_.Name }) -join ', '
            $line = 'Not repaired: {0} check(s) still fail ({1}).' -f $stillFailed.Count, $stillFailedNames
            Write-TestMessage -Message $line -Type Warning
        }
        [PSCustomObject]$result

        foreach ($record in $passOn) {
            $PSCmdlet.WriteError($record)
        }
    }
}
