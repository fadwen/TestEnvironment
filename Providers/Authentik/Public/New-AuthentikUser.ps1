function New-AuthentikUser {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded Authentik users from Data\AuthentikUsers.csv, in their groups
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikUserResult')]
    param(
        [Parameter()]
        [string[]]$UserName,

        [Parameter()]
        [ValidateSet('Core', 'Bulk')]
        [string[]]$Tier,

        [Parameter()]
        [System.Security.SecureString]$AccountPassword,

        [Parameter()]
        [switch]$SkipGroups,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikUsers.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($Tier) { $rows = @($rows | Where-Object { $Tier -contains $_.Tier }) }
    if ($UserName) {
        $rows = @($rows | Where-Object { $UserName -contains $_.Username })
        $unknown = @($UserName | Where-Object { $rows.Username -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikUserResult'
        TotalUsers = $rows.Count
        CreatedUsers = 0
        UpdatedUsers = 0
        PasswordsSet = 0
        Users = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $groupPkByKey = @{}
        if (-not $SkipGroups) {
            foreach ($group in (Get-AuthentikSeededObject -Type Groups @listArgs)) {
                if ($group.attributes.PSObject.Properties['labKey']) {
                    $groupPkByKey[[string]$group.attributes.labKey] = [string]$group.pk
                }
            }
        }

        $existingByUsername = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Users @listArgs)) {
            $existingByUsername[[string]$existing.username] = $existing
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $plainPassword = $null
    if ($AccountPassword) { $plainPassword = ConvertFrom-TestSecureString -SecureString $AccountPassword }

    $users = [System.Collections.Generic.List[object]]::new()
    # Decided row by row, created several at a time. The instance answers one request in about
    # a second and has no batch endpoint, so 330 users one call each was the seed's time; the
    # workers wait on four at once. Each row is still confirmed and reported one at a time, here.
    $plans = [System.Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($row in $rows) {
        $email = '{0}@{1}' -f $row.Username, $connection.EmailDomain
        $index++
        $progressArgs = @{
            Activity = 'Seeding users'
            Status = "$index of $($rows.Count): $($row.Username)"
            PercentComplete = ([int](100 * $index / [Math]::Max(1, $rows.Count)))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        if (-not $PSCmdlet.ShouldProcess("$($row.Name) <$email>", 'Create Authentik user')) { continue }

        try {
            $groups = [System.Collections.Generic.List[string]]::new()
            $groupKeys = [System.Collections.Generic.List[string]]::new()
            if (-not $SkipGroups) {
                foreach ($key in @($row.Groups -split ';' | Where-Object { $_ })) {
                    if ($groupPkByKey.ContainsKey($key)) {
                        $groups.Add($groupPkByKey[$key])
                        $groupKeys.Add($key)
                    } else {
                        $message = ("User '$($row.Username)' lists group '$key', which does not exist, or is " +
                            'not one the seed may use. Skipped.')
                        Add-TestStepFailure -ErrorList $result.Errors -Message $message
                    }
                }
            }

            $entitlements = @($row.LabEntitlements -split ';' | Where-Object { $_ })
            $attributes = [ordered]@{}
            $attributes[$marker.Attribute] = $marker.Tag
            $attributes['labKey'] = $row.Username
            $attributes['labTitle'] = $row.Title
            $attributes['labDepartment'] = $row.Department
            $attributes['labManager'] = $row.Manager
            $attributes['labBadgeId'] = $row.LabBadgeId
            $attributes['labClearanceLevel'] = $row.LabClearanceLevel
            $attributes['labIsContractor'] = ($row.LabIsContractor -eq 'TRUE')
            $riskScore = 0
            if ($row.LabRiskScore -match '^\d+$') { $riskScore = [int]$row.LabRiskScore }
            $attributes['labRiskScore'] = $riskScore
            $attributes['labEntitlements'] = $entitlements

            $body = @{
                username = $row.Username
                name = $row.Name
                email = $email
                is_active = ($row.IsActive -eq 'TRUE')
                type = $row.Type
                path = $marker.UserPath
                attributes = $attributes
            }
            # Left out under the switch, because a user who exists is updated with a PATCH, and an empty
            # list there takes the user out of every group.
            if (-not $SkipGroups) { $body['groups'] = $groups.ToArray() }

            $existingPk = $null
            if ($existingByUsername.ContainsKey($row.Username)) {
                $existingPk = [string]$existingByUsername[$row.Username].pk
            }
            $plans.Add([PSCustomObject]@{
                    Row = $row
                    Email = $email
                    Body = $body
                    ExistingPk = $existingPk
                    GroupKeys = $groupKeys.ToArray()
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to create user '$($row.Username)': $($_.Exception.Message)"
                ErrorId = 'AuthentikUserNotCreated'
                TargetObject = $row.Username
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }
    Write-TestProgress -Activity 'Seeding users' -Completed -ShowProgress:$ShowProgress

    # The workers get the connection and the password through -Parameter and nothing else; a
    # worker runspace has the module's functions and none of the session's state.
    $parallelArgs = @{
        InputObject = $plans.ToArray()
        Activity = 'Creating users'
        ShowProgress = $ShowProgress
        Parameter = @{ Connection = $connection; Password = $plainPassword }
    }
    # In a try of its own, because a pool that cannot start must not cost the step its result and the errors
    # that it holds by now.
    # Taken from the pipeline, because an assignment gets nothing from a call that ends in an error, also
    # not the answers that it had written.
    $answers = [System.Collections.Generic.List[object]]::new()
    try {
        Invoke-TestParallel @parallelArgs -ScriptBlock {
            param($Item, $Parameter)
            $user = if ($Item.ExistingPk) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/core/users/$($Item.ExistingPk)/"
                    Body = $Item.Body
                    Connection = $Parameter.Connection
                }
                Invoke-AuthentikRequest @requestArgs
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/core/users/'
                    Body = $Item.Body
                    Connection = $Parameter.Connection
                }
                Invoke-AuthentikRequest @requestArgs
            }
            $passwordSet = $false
            $passwordError = $null
            # Only for a user that this run creates. One that was there keeps its password, and stays
            # without one when it has none, which is how the seed left it on an instance people use.
            if ($Parameter.Password -and -not $Item.ExistingPk) {
                $requestArgs = @{
                    Method = 'POST'
                    Path = "/core/users/$($user.pk)/set_password/"
                    Body = @{ password = $Parameter.Password }
                    Connection = $Parameter.Connection
                }
                try {
                    $null = Invoke-AuthentikRequest @requestArgs
                    $passwordSet = $true
                } catch {
                    # Kept apart from a user that was not created: no later run sets this password.
                    $passwordError = Get-TestErrorMessage -ErrorRecord $_
                }
            }
            [PSCustomObject]@{ Pk = [int]$user.pk; PasswordSet = $passwordSet; PasswordError = $passwordError }
        } | ForEach-Object { $answers.Add($_) }
    } catch {
        $errorArgs = @{
            Message = ("The workers that create the users ended early: $(Get-TestErrorMessage -ErrorRecord $_). " +
                'Users may have been created that the result does not name. A new run finds those.')
            ErrorId = 'AuthentikUserWorkersFailed'
            InnerException = $_.Exception
        }
        Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
    }
    foreach ($answer in $answers) {
        $plan = $answer.Input
        $action = if ($plan.ExistingPk) { 'update' } else { 'create' }
        if (-not $answer.Success) {
            $errorArgs = @{
                Message = "Failed to $action user '$($plan.Row.Username)': $($answer.Error)"
                ErrorId = 'AuthentikUserNotCreated'
                TargetObject = $plan.Row.Username
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }
        $made = @($answer.Output)[-1]
        if ($plan.ExistingPk) {
            $result.UpdatedUsers++; Write-Verbose "Updated user $($plan.Row.Username)"
        } else {
            $result.CreatedUsers++; Write-Verbose "Created user $($plan.Row.Username)"
        }
        if ($made.PasswordSet) { $result.PasswordsSet++ }
        $users.Add([PSCustomObject]@{
                PSTypeName = 'AuthentikUser'
                Id = [int]$made.Pk
                Username = $plan.Row.Username
                Name = $plan.Row.Name
                Email = $plan.Email
                Type = $plan.Row.Type
                IsActive = ($plan.Row.IsActive -eq 'TRUE')
                Groups = $plan.GroupKeys
                Contractor = ($plan.Row.LabIsContractor -eq 'TRUE')
            })
        if ($made.PasswordError) {
            $errorArgs = @{
                Message = ("User '$($plan.Row.Username)' was created without the password: " +
                    "$($made.PasswordError). A later run leaves a user that exists alone, so set it in Authentik.")
                ErrorId = 'AuthentikUserPasswordNotSet'
                TargetObject = $plan.Row.Username
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }
    $result.Users = $users.ToArray()
    Write-Verbose ("Users: $($result.CreatedUsers) created, $($result.UpdatedUsers) updated, " +
        "$($result.PasswordsSet) passwords set, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
