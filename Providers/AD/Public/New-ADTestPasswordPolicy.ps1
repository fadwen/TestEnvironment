function New-ADTestPasswordPolicy {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded fine-grained password policies
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestPasswordPolicyResult')]
    param(
        [Parameter()]
        [string[]]$PolicyName,

        [Parameter()]
        [switch]$PassThru
    )

    $seed = Get-ADTestSeedMarker
    $domain = Get-ADTestDomain
    $seedRoot = "OU=$($script:ADTestRootName),$($domain.DomainDN)"

    $csvPath = Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADPasswordPolicies.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    if ($PolicyName) {
        $rows = @($rows | Where-Object { $PolicyName -contains $_.Name })
        $unknown = @($PolicyName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'ADTestPasswordPolicyResult'
        TotalPolicies = $rows.Count
        CreatedPolicies = 0
        UpdatedPolicies = 0
        SubjectsApplied = 0
        Policies = [System.Collections.Generic.List[object]]::new()
        Errors = [System.Collections.Generic.List[string]]::new()
    }

    # A day count of zero means "never" for both an age and a lockout, and that is the value
    # the directory stores, so it is passed through rather than treated as absent.
    $days = { param($value) [TimeSpan]::FromDays([int]$value) }
    $minutes = { param($value) [TimeSpan]::FromMinutes([int]$value) }

    # Each row's error is recorded in Errors as it happens and written once every row has been
    # tried and the result has gone: under an error preference of Stop the first one written
    # ends the step, and written in the loop it would cost the remaining rows and the result.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $seed.Prefix, $row.Name
        $groupName = '{0}{1}' -f $seed.Prefix, $row.AppliesToGroup
        # What the row is at, for the error of a command that the directory refuses.
        $action = 'look up'

        try {
            $settings = @{
                Precedence = [int]$row.Precedence
                MinPasswordLength = [int]$row.MinPasswordLength
                MaxPasswordAge = & $days $row.MaxPasswordAgeDays
                MinPasswordAge = & $days $row.MinPasswordAgeDays
                PasswordHistoryCount = [int]$row.HistoryCount
                ComplexityEnabled = ($row.ComplexityEnabled -eq 'TRUE')
                ReversibleEncryptionEnabled = ($row.ReversibleEncryption -eq 'TRUE')
                LockoutThreshold = [int]$row.LockoutThreshold
                LockoutObservationWindow = & $minutes $row.LockoutWindowMinutes
                LockoutDuration = & $minutes $row.LockoutDurationMinutes
            }

            $adFineGrainedPasswordPolicyArgs = @{
                Filter = "Name -eq '$($name.Replace("'", "''"))'"
                Properties = 'adminDescription'
                ErrorAction = 'Stop'
            }
            $existing = Get-ADFineGrainedPasswordPolicy @adFineGrainedPasswordPolicyArgs
            if ($existing -and $existing.adminDescription -ne $seed.Tag) {
                # Somebody's policy that happens to share the name. It governs people's passwords, so
                # it is neither changed nor applied to a seeded group.
                $message = ("A password policy named '$name' already exists and does not carry $($seed.Tag) " +
                    'in adminDescription, so this module cannot prove it created it. Leaving it alone.')
                $result.Errors.Add($message)
                $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new($message), 'ADTestPasswordPolicyNotOwned',
                        [System.Management.Automation.ErrorCategory]::ResourceExists, $name))
                continue
            }

            $action = if ($existing) { 'update' } else { 'create' }
            $question = if ($existing) {
                'Update AD fine-grained password policy'
            } else {
                'Create AD fine-grained password policy'
            }
            if (-not $PSCmdlet.ShouldProcess($name, $question)) { continue }

            if ($existing) {
                Set-ADFineGrainedPasswordPolicy -Identity $existing.DistinguishedName @settings -ErrorAction Stop
                $result.UpdatedPolicies++
                Write-Verbose "Updated password policy $name"
            } else {
                # Protection off on purpose: a protected object cannot be deleted without
                # clearing the flag first, and this module has to be able to remove what it made.
                $policyArgs = @{
                    Name = $name
                    Description = $row.Purpose
                    ProtectedFromAccidentalDeletion = $false
                    OtherAttributes = @{ adminDescription = $seed.Tag }
                    ErrorAction = 'Stop'
                }
                $null = New-ADFineGrainedPasswordPolicy @policyArgs @settings
                $result.CreatedPolicies++
                Write-Verbose "Created password policy $name"
            }

            # The subject is the seeded group. A policy applied to nothing governs nobody,
            # so a group that is missing is an error on the row rather than a silent pass.
            # Scoped to the seed OU: a policy is applied only to a group in the seed's own tree,
            # never to one elsewhere that happens to carry the name.
            # In a try of its own, because the policy exists by now: a failure here is a policy
            # that governs nobody, not one that was not created.
            try {
                $adGroupArgs = @{
                    Filter = "Name -eq '$($groupName.Replace("'", "''"))'"
                    SearchBase = $seedRoot
                    ErrorAction = 'Stop'
                }
                $group = Get-ADGroup @adGroupArgs
                if ($group) {
                    $adFineGrainedPasswordPolicySubjectArgs = @{
                        Identity = $name
                        Subjects = $group.DistinguishedName
                        ErrorAction = 'Stop'
                    }
                    Add-ADFineGrainedPasswordPolicySubject @adFineGrainedPasswordPolicySubjectArgs
                    $result.SubjectsApplied++
                } else {
                    $message = ("Password policy '$name' names the group '$groupName', which is not under " +
                        "$seedRoot. Applied to nobody.")
                    $result.Errors.Add($message)
                    $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                            [System.InvalidOperationException]::new($message), 'ADTestPasswordPolicyNotApplied',
                            [System.Management.Automation.ErrorCategory]::ObjectNotFound, $name))
                }
            } catch {
                $message = ("Password policy '$name' exists, but it could not be applied to the group " +
                    "'$groupName': $($_.Exception.Message)")
                $result.Errors.Add($message)
                $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new($message, $_.Exception),
                        'ADTestPasswordPolicyNotApplied', $_.CategoryInfo.Category, $name))
            }

            $policyRecord = [PSCustomObject]@{
                Key = $row.Name
                Name = $name
                Precedence = [int]$row.Precedence
                AppliesTo = $groupName
            }
            $result.Policies.Add($policyRecord)
        } catch {
            $message = "Failed to $action password policy '$name': $($_.Exception.Message)"
            $errorId = if ($action -eq 'update') {
                'ADTestPasswordPolicyNotUpdated'
            } else {
                'ADTestPasswordPolicyNotCreated'
            }
            $result.Errors.Add($message)
            $passOn.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    $errorId, $_.CategoryInfo.Category, $name))
        }
    }

    Write-Verbose ("Password policies: $($result.CreatedPolicies) created, $($result.UpdatedPolicies) updated, " +
        "$($result.SubjectsApplied) applied, $($result.Errors.Count) problems")
    if ($PassThru) { Complete-TestResult -Result $result }

    foreach ($record in $passOn) {
        $PSCmdlet.WriteError($record)
    }
}
