function Repair-TestEnvironment {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Puts back what verification found missing, re-running only the steps that own it
    #>

    [CmdletBinding(SupportsShouldProcess = $true, PositionalBinding = $false)]
    [OutputType('TestEnvironmentRepair')]
    param(
        [Parameter()]
        [switch]$SkipMembership,

        [Parameter()]
        [ValidateNotNull()]
        [System.Security.SecureString]$AccountPassword,

        [Parameter()]
        [switch]$ExportPasswordFile,

        [Parameter()]
        [switch]$UseSecretStore,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VaultName,

        [Parameter()]
        [System.Security.SecureString]$VaultPassword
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

        # What becomes of the passwords of the accounts that the repair creates. The map names the
        # parameters that the provider's seed uses in a step a repair can run. One that it does not
        # name ends the command here, before anything is created with a password that the caller
        # then looks for in a file or a vault that was never written.
        $passwordArguments = @{}
        if ($AccountPassword) { $passwordArguments['AccountPassword'] = $AccountPassword }
        if ($ExportPasswordFile) { $passwordArguments['ExportPasswordFile'] = $true }
        if ($UseSecretStore) { $passwordArguments['UseSecretStore'] = $true }
        if ($VaultName) { $passwordArguments['VaultName'] = $VaultName }
        if ($VaultPassword) { $passwordArguments['VaultPassword'] = $VaultPassword }
        $usable = @(if ($map.ContainsKey('Parameter')) { $map.Parameter })
        $unusable = @($passwordArguments.Keys | Where-Object { $usable -notcontains $_ } | Sort-Object)
        if ($unusable.Count -gt 0) {
            $given = @($unusable | ForEach-Object { "-$_" }) -join ', '
            $taken = @($usable | ForEach-Object { "-$_" }) -join ', '
            $errorArgs = @{
                Message = ("A repair of the $provider seed does not take $given, so nothing was run. " +
                    $(if ($taken) { "It takes $taken." } else { 'It takes no parameter for a password.' }))
                ErrorId = 'RepairParameterNotApplicable'
                Category = [System.Management.Automation.ErrorCategory]::InvalidArgument
                TargetObject = $provider
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }
        $vaultOptions = @('VaultName', 'VaultPassword' | Where-Object { $passwordArguments.ContainsKey($_) })
        if ($vaultOptions.Count -gt 0 -and -not $UseSecretStore) {
            $given = @($vaultOptions | ForEach-Object { "-$_" }) -join ' and '
            $errorArgs = @{
                Message = ("$given was given without -UseSecretStore, so no password would go to a vault " +
                    'and nothing was run. Add -UseSecretStore.')
                ErrorId = 'RepairVaultWithoutSecretStore'
                Category = [System.Management.Automation.ErrorCategory]::InvalidArgument
                TargetObject = $provider
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        Write-TestMessage -Message "Repairing the $provider seed" -Type Header
        # A seed that could not be read is not one with everything missing, so nothing is run for it.
        try {
            $before = & $verify -Quiet -SkipMembership:$SkipMembership
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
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

        # What has no answer is named wherever this command says that the rest is fine.
        $getUnread = {
            param($verification)
            $verification.Checks | Where-Object { $_.Kind -eq 'Unread' } | ForEach-Object { $_.Name }
        }

        if ($failed.Count -eq 0) {
            $unread = @(& $getUnread $before)
            $line = 'Nothing to repair: every check passed.'
            if ($unread.Count -gt 0) {
                $line = ('Nothing to repair: every check that could be read passed. Not read: {0}.' -f
                    ($unread -join ', '))
            }
            Write-TestMessage -Message $line -Type Success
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

        $seedArguments = @{ PassThru = $true } + $passwordArguments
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

        # Users put back do not get the password of the first seed, which nothing has kept, unless the
        # caller gave it. A new one that went to no file is only in the result, and so are those of the
        # service accounts that went to neither a file nor the vault.
        $operations = $null
        if ($null -ne $seedCall.Result -and $seedCall.Result.PSObject.Properties['Operations']) {
            $operations = $seedCall.Result.Operations
        }
        if ($operations -is [System.Collections.IDictionary] -and $operations.Contains('Users') -and
            $operations['Users'] -is [System.Collections.IDictionary] -and
            $operations['Users'].Contains('Results')) {
            $userResult = $operations['Users']['Results']
            $inFile = ($null -ne $userResult -and $userResult.PSObject.Properties['PasswordFile'] -and
                $userResult.PasswordFile)
            if ($null -ne $userResult -and $userResult.PSObject.Properties['GeneratedPassword'] -and
                $userResult.GeneratedPassword -and -not $inFile) {
                Write-Warning ('The users that this repair created have a new generated password, not the one ' +
                    'of the users that were there. It is only in SeedResult.Operations.Users.Results.' +
                    'GeneratedPassword of the result: take it from there now, or reset it later. ' +
                    '-AccountPassword and -ExportPasswordFile work only on the repair that creates the ' +
                    'users, because a later one leaves the password of a user that exists alone.')
            }
        }
        if ($operations -is [System.Collections.IDictionary] -and $operations.Contains('ServiceAccounts') -and
            $operations['ServiceAccounts'] -is [System.Collections.IDictionary] -and
            $operations['ServiceAccounts'].Contains('Results')) {
            $accountResult = $operations['ServiceAccounts']['Results']
            $generated = 0
            if ($null -ne $accountResult -and $accountResult.PSObject.Properties['PasswordData']) {
                $generated = @($accountResult.PasswordData).Count
            }
            if ($generated -gt 0 -and -not $accountResult.PasswordFile) {
                $unstored = $generated - [int]$accountResult.PasswordsStored
                if ($unstored -gt 0) {
                    # The account step has said what can be done, and here only where its result is.
                    Write-Warning ("The new passwords of $unstored service account(s) are only in " +
                        'SeedResult.Operations.ServiceAccounts.Results.PasswordData of the result of this ' +
                        'repair.')
                }
            }
        }

        $verifyCall = Invoke-TestResultCall -Call { & $verify -Quiet -SkipMembership:$SkipMembership }
        $after = $verifyCall.Result
        if ($null -ne $verifyCall.Failure) { $passOn.Add($verifyCall.Failure) }

        # A directory that answers from several copies may not show yet what the repair wrote. Waiting
        # cannot change a check that no step owns, or one that looks for something that a step has just
        # reported as not written, such as a guest whose invitation was refused.
        if ($null -ne $after) {
            $errorIds = @()
            if ($null -ne $seedCall.Result -and $seedCall.Result.PSObject.Properties['Steps']) {
                $errorIds = @($seedCall.Result.Steps | ForEach-Object { $_.ErrorId })
            }
            $settled = @()
            if ($map.ContainsKey('SettledBy')) {
                $settled = @($map.SettledBy.Keys | Where-Object {
                        $settledBy = @($map.SettledBy[$_])
                        @($errorIds | Where-Object { $settledBy -contains $_ }).Count -gt 0
                    })
            }
            $lateArgs = @{
                Command = $verify
                Map = $map
                Verification = $after
                SettledCheck = $settled
            }
            $lateResult = Invoke-TestLateVerification @lateArgs
            $after = $lateResult.Verification
            if ($null -ne $lateResult.Failure) { $passOn.Add($lateResult.Failure) }
        }
        $result.After = $after
        # What failed before and could not be read now has no verdict, and is not known to be back.
        $unread = @(if ($null -ne $after) { & $getUnread $after })
        $unknown = @($unread | Where-Object { @($failed.Name) -contains $_ })
        $result.Repaired = $null -ne $after -and [bool]$after.Passed -and $unknown.Count -eq 0

        if ($null -eq $after) {
            # With the reason: under Stop the first kept error ends the command, and when the seed
            # failed as well, the verification's is the second.
            $reason = 'it gave no result'
            if ($null -ne $verifyCall.Failure) {
                $reason = Get-TestErrorMessage -ErrorRecord $verifyCall.Failure
            }
            $line = "Not known to be repaired: the verification failed: $reason."
            Write-TestMessage -Message $line -Type Warning
        } elseif ($after.Passed -and $unknown.Count -gt 0) {
            $line = 'Not known to be repaired: {0} could not be read again.' -f ($unknown -join ', ')
            Write-TestMessage -Message $line -Type Warning
        } elseif ($after.Passed) {
            $line = 'Repaired: every check passes.'
            if ($unread.Count -gt 0) {
                $line = 'Repaired: every check that could be read passes. Not read: {0}.' -f ($unread -join ', ')
            }
            Write-TestMessage -Message $line -Type Success
        } else {
            $stillFailed = @($after.Checks | Where-Object { $_.Passed -eq $false })
            $stillFailedNames = @($stillFailed | ForEach-Object { $_.Name }) -join ', '
            $line = 'Not repaired: {0} check(s) still fail ({1}).' -f $stillFailed.Count, $stillFailedNames
            if ($unknown.Count -gt 0) {
                $line += ' {0} could not be read again.' -f ($unknown -join ', ')
            }
            Write-TestMessage -Message $line -Type Warning
        }
        [PSCustomObject]$result

        foreach ($record in $passOn) {
            $PSCmdlet.WriteError($record)
        }
    }
}
