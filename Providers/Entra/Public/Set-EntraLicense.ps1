function Set-EntraLicense {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Assigns licences by group and directly, so the assignment path is ambiguous
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('EntraLicenseAssignment')]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$SkuPartNumber,

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-EntraConnection
    $cache = @{}

    # A refused read is an error of its own, not a tenant without a subscription.
    try {
        $skus = @((Invoke-EntraRequest -Method GET -Path '/subscribedSkus').value)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if (-not $skus) {
        Write-Error "The tenant reports no subscribed SKUs, so nothing can be licensed." -ErrorAction Stop
        return
    }

    $available = @($skus | Where-Object { ($_.prepaidUnits.enabled - $_.consumedUnits) -gt 0 })

    if ($SkuPartNumber) {
        $sku = $skus | Where-Object { $_.skuPartNumber -eq $SkuPartNumber } | Select-Object -First 1
        if (-not $sku) {
            Write-Error ("The tenant has no SKU called '$SkuPartNumber'. Available: " +
                (($skus.skuPartNumber | Sort-Object) -join ', ')) -ErrorAction Stop
            return
        }
        $free = $sku.prepaidUnits.enabled - $sku.consumedUnits
        if ($free -le 0) {
            Write-Error ("SKU '$SkuPartNumber' has no free units ($($sku.consumedUnits) of " +
                "$($sku.prepaidUnits.enabled) consumed). Assigning from it would fail.") -ErrorAction Stop
            return
        }
    } else {
        if (-not $available) {
            Write-Warning ("No subscribed SKU has a free unit, so no licence can be assigned. The licensing " +
                "shapes will be absent from this environment; everything else still seeds.")
            return
        }
        # Prefer the free SKUs. They are the ones a tenant is most likely to have thousands
        # spare of, and consuming a paid seat for a lab account is a real cost.
        $preferred = 'FLOW_FREE', 'POWER_BI_STANDARD', 'TEAMS_EXPLORATORY', 'RMSBASIC'
        $sku = $available | Sort-Object @{ Expression = {
                $rank = $preferred.IndexOf($_.skuPartNumber)
                if ($rank -lt 0) { [int]::MaxValue } else { $rank }
            }
        } | Select-Object -First 1
    }

    Write-Verbose "Licensing with $($sku.skuPartNumber) ($($sku.skuId))"

    # Written once the results are out. Under -ErrorAction Stop an error written where the failure is
    # found would end the step there, with the assignments after it not made.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $lookupArgs = @{ Cache = $cache; Connection = $connection; ErrorAction = 'Stop' }

    # Group-based first. Every member inherits it, which is the path the direct assignment
    # below then duplicates for one of them.
    $groupId = $null
    $groupKnown = $true
    try {
        $groupId = Resolve-EntraSeededId -Key 'lic-powerbi' -Kind Group @lookupArgs
    } catch {
        $groupKnown = $false
        $errorArgs = @{
            Message = ('Could not look up the seeded licence group, so no group-based assignment was made: ' +
                (Get-TestErrorMessage -ErrorRecord $_))
            ErrorId = 'EntraLicenseTargetLookupFailed'
            Category = [System.Management.Automation.ErrorCategory]::ReadError
            TargetObject = 'lic-powerbi'
            InnerException = $_.Exception
        }
        $passOn.Add((New-TestErrorRecord @errorArgs))
    }
    if (-not $groupKnown) {
        Write-Verbose 'The licence group is not known to exist or to be missing, so it is left alone.'
    } elseif (-not $groupId) {
        $missingArgs = @{
            ErrorList = $passOn
            Message = 'The seeded licence group does not exist, so no group-based assignment was made.'
            ErrorId = 'EntraLicenseTargetNotFound'
            TargetObject = 'lic-powerbi'
        }
        Add-EntraMissingReference @missingArgs
    } elseif ($PSCmdlet.ShouldProcess("Group lic-powerbi", "Assign $($sku.skuPartNumber)")) {
        Write-TestProgress -Activity 'Assigning licences' -Status 'group-based' -PercentComplete 33 -ShowProgress:$ShowProgress
        $groupAssignment = $null
        try {
            Invoke-EntraRequest -Method POST -Path "/groups/$groupId/assignLicense" -RetryOnNotFound -Body @{
                addLicenses = @(@{ skuId = $sku.skuId; disabledPlans = @() })
                removeLicenses = @()
            } | Out-Null

            $groupAssignment = [PSCustomObject]@{
                PSTypeName = 'EntraLicenseAssignment'
                Target = 'lic-powerbi'
                TargetType = 'Group'
                SkuPartNumber = $sku.skuPartNumber
                Path = 'Group-based'
                Succeeded = $true
                Detail = 'Members inherit this licence'
            }
            Write-Verbose "Assigned $($sku.skuPartNumber) to the seeded licence group"
        } catch {
            if ($_.Exception.Message -match 'No update in the group licenses') {
                # A re-run: the group already holds the licence, which is what was asked for.
                Write-Verbose 'The seeded licence group already holds the licence'
                $groupAssignment = [PSCustomObject]@{
                    PSTypeName = 'EntraLicenseAssignment'
                    Target = 'lic-powerbi'
                    TargetType = 'Group'
                    SkuPartNumber = $sku.skuPartNumber
                    Path = 'Group-based'
                    Succeeded = $true
                    Detail = 'Already assigned; members inherit this licence'
                }
            } else {
                $errorArgs = @{
                    Message = "Group licence assignment failed: $($_.Exception.Message)"
                    ErrorId = 'EntraLicenseNotAssigned'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = 'lic-powerbi'
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        }

        if ($PassThru -and $null -ne $groupAssignment) { $groupAssignment }
    }

    # Direct assignments. Priya duplicates what she already inherits; Owen fails because he
    # has no usageLocation, which is the point of him.
    $directTargets = @(
        [PSCustomObject]@{ Key = 'praghunathan'; Note = 'Also inherits this SKU from the group, so her assignment path is ambiguous' }
        [PSCustomObject]@{ Key = 'ofitzgerald'; Note = 'Has no usageLocation, so Entra refuses the assignment'
            Refusal = 'invalid usage location'
        }
    )

    $index = 0
    foreach ($target in $directTargets) {
        $index++
        $progressArgs = @{
            Activity = 'Assigning licences'
            Status = $target.Key
            PercentComplete = (33 + [int](67 * $index / $directTargets.Count))
            ShowProgress = $ShowProgress
        }
        Write-TestProgress @progressArgs

        try {
            $userId = Resolve-EntraSeededId -Key $target.Key -Kind User @lookupArgs
        } catch {
            $errorArgs = @{
                Message = ("Could not look up seeded user '$($target.Key)', so it was given no direct licence: " +
                    (Get-TestErrorMessage -ErrorRecord $_))
                ErrorId = 'EntraLicenseTargetLookupFailed'
                Category = [System.Management.Automation.ErrorCategory]::ReadError
                TargetObject = $target.Key
                InnerException = $_.Exception
            }
            $passOn.Add((New-TestErrorRecord @errorArgs))
            continue
        }
        if (-not $userId) {
            $missingArgs = @{
                ErrorList = $passOn
                Message = "Seeded user '$($target.Key)' does not exist, so it was given no direct licence."
                ErrorId = 'EntraLicenseTargetNotFound'
                TargetObject = $target.Key
            }
            Add-EntraMissingReference @missingArgs
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($target.Key, "Assign $($sku.skuPartNumber) directly")) { continue }

        $assignment = $null
        try {
            Invoke-EntraRequest -Method POST -Path "/users/$userId/assignLicense" -RetryOnNotFound -Body @{
                addLicenses = @(@{ skuId = $sku.skuId; disabledPlans = @() })
                removeLicenses = @()
            } | Out-Null

            $assignment = [PSCustomObject]@{
                PSTypeName = 'EntraLicenseAssignment'
                Target = $target.Key
                TargetType = 'User'
                SkuPartNumber = $sku.skuPartNumber
                Path = 'Direct'
                Succeeded = $true
                Detail = $target.Note
            }
            Write-Verbose "Assigned $($sku.skuPartNumber) directly to '$($target.Key)'"
        } catch {
            # Owen is expected to land here, and his refusal is the result rather than an error:
            # a seed that reports a failure it was designed to produce would fail on every run.
            # Any other refusal is an error.
            $refusal = $target.PSObject.Properties['Refusal']
            if ($null -ne $refusal -and $_.Exception.Message -match [regex]::Escape($refusal.Value)) {
                Write-Verbose "Entra refused the licence for '$($target.Key)', as the seed intends"
            } else {
                $errorArgs = @{
                    Message = "Direct licence assignment to '$($target.Key)' failed: $($_.Exception.Message)"
                    ErrorId = 'EntraLicenseNotAssigned'
                    Category = [System.Management.Automation.ErrorCategory]::WriteError
                    TargetObject = $target.Key
                    InnerException = $_.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
            $assignment = [PSCustomObject]@{
                PSTypeName = 'EntraLicenseAssignment'
                Target = $target.Key
                TargetType = 'User'
                SkuPartNumber = $sku.skuPartNumber
                Path = 'Direct'
                Succeeded = $false
                Detail = $_.Exception.Message
            }
        }

        if ($PassThru) { $assignment }
    }

    Write-TestProgress -Activity 'Assigning licences' -Completed -ShowProgress:$ShowProgress

    foreach ($errorRecord in $passOn) {
        $PSCmdlet.WriteError($errorRecord)
    }
}
