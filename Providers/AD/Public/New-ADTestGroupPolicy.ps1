function New-ADTestGroupPolicy {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the Group Policy object that denies logon to the test service accounts
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestGroupPolicyResult')]
    param(
        [Parameter()]
        [switch]$PassThru
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestGroupPolicy - CorrelationId: $correlationId"

        $domain = Get-ADTestDomain
        $policy = Get-ADTestPolicySetting -DomainDN $domain.DomainDN

        $result = [PSCustomObject]@{
            PSTypeName = 'ADTestGroupPolicyResult'
            CorrelationId = $correlationId
            Name = $policy.Name
            Created = $false
            Linked = $false
            AccountCount = 0
            LinkTarget = $policy.LinkTarget
            Errors = [System.Collections.Generic.List[string]]::new()
            Warnings = [System.Collections.Generic.List[string]]::new()
        }

        # Written in end, after the result: under an error preference of Stop an error written
        # here would end the command before end runs, and the caller would get no result.
        $failure = $null
    }

    process {
        try {
            Write-TestMessage -Message 'Creating test deny-logon Group Policy' -Type Header

            try {
                Import-Module GroupPolicy -ErrorAction Stop -Verbose:$false
            } catch {
                $msg = 'GroupPolicy module not available - install RSAT-GPMC to create ' +
                'the companion policy'
                Write-Warning $msg
                $result.Warnings.Add($msg)
                return
            }

            # The policy is meaningless without machines to apply to, and linking it
            # somewhere else would widen its scope beyond the test data.
            $linkOU = $null
            try {
                $linkOU = Get-ADOrganizationalUnit -Identity $policy.LinkTarget -ErrorAction Stop
            } catch {
                if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
            }
            # A preview of a domain that has no seed yet has neither the unit nor the accounts.
            if (-not $linkOU -and -not $WhatIfPreference) {
                $msg = "Link target not found: $($policy.LinkTarget). Create the OU " +
                'structure before the policy.'
                Write-Warning $msg
                $result.Warnings.Add($msg)
                return
            }

            $accounts = @()
            try {
                $accounts = @(Get-ADUser -Filter * -SearchBase $policy.AccountOU -ErrorAction Stop)
            } catch {
                if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
            }
            $result.AccountCount = $accounts.Count

            if ($accounts.Count -eq 0 -and -not $WhatIfPreference) {
                $msg = 'No service accounts found; the policy would name nobody'
                Write-Warning $msg
                $result.Warnings.Add($msg)
                return
            }

            if (-not $WhatIfPreference) {
                Write-TestMessage -Message "Denying logon to $($accounts.Count) service accounts..." -Type Info
            }

            # A lookup that failed is not "no such policy": creating one then could leave two
            # policies with the name.
            $existing = $null
            try {
                $existing = Get-GPO -Name $policy.Name -ErrorAction Stop
            } catch {
                if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) { throw }
            }

            if ($existing -and -not (Test-ADTestSeededPolicy -Policy $existing -Setting $policy)) {
                # Somebody's policy that happens to share the name. The steps below would link it to
                # the seeded machines and replace every security setting it holds.
                $message = ("A Group Policy object named '$($policy.Name)' already exists and does not carry " +
                    "this module's marker in its comment, so this module cannot prove it created it. " +
                    'Leaving it alone.')
                $result.Errors.Add($message)
                $failure = [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message), 'ADTestGroupPolicyNotOwned',
                    [System.Management.Automation.ErrorCategory]::ResourceExists, $policy.Name)
                return
            }

            if ($existing) {
                Write-Verbose "Policy '$($policy.Name)' already exists - reusing it"
                $gpo = $existing
            } elseif ($PSCmdlet.ShouldProcess($policy.Name, 'Create Group Policy object')) {
                $gpo = New-GPO -Name $policy.Name -Comment $policy.Comment -ErrorAction Stop
                $result.Created = $true
                Write-Verbose "Created GPO $($gpo.Id)"
            } else {
                # Under -WhatIf there is no object to configure, so stop here rather than
                # reporting work that did not happen.
                return
            }

            # Read before the question, so that nobody is asked about a link that is there. A preview can
            # find the policy without the unit, and then no link either.
            if ($linkOU) {
                $inheritance = Get-GPInheritance -Target $policy.LinkTarget -ErrorAction Stop
                if ($inheritance) {
                    $result.Linked = @($inheritance.GpoLinks |
                            Where-Object { $_.DisplayName -eq $policy.Name }).Count -gt 0
                }
            }
            if ($result.Linked) {
                Write-Verbose "Already linked to $($policy.LinkTarget)"
            } elseif ($PSCmdlet.ShouldProcess($policy.LinkTarget, "Link GPO '$($policy.Name)'")) {
                $null = New-GPLink -Guid $gpo.Id -Target $policy.LinkTarget -LinkEnabled Yes -ErrorAction Stop
                $result.Linked = $true
                Write-Verbose "Linked to $($policy.LinkTarget)"
            }

            if ($PSCmdlet.ShouldProcess($policy.Name, 'Write deny-logon user rights')) {
                Set-ADTestPolicyUserRight -PolicyId $gpo.Id -Right $policy.Right -Account $accounts
                Write-Verbose "Wrote $($policy.Right.Count) deny-logon rights"
            }

            if (-not $WhatIfPreference) {
                Write-TestInformation "  Policy: $($policy.Name)" -ForegroundColor Green
                Write-TestInformation "  Linked to: $($policy.LinkTarget)" -ForegroundColor Green
                Write-TestInformation "  Accounts denied logon: $($accounts.Count)" -ForegroundColor Green
            }
        } catch {
            $errorMsg = "Failed to create test Group Policy: $($_.Exception.Message)"
            $result.Errors.Add($errorMsg)
            $failure = [System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($errorMsg, $_.Exception),
                'ADTestGroupPolicyNotCreated', $_.CategoryInfo.Category, $policy.Name)
        }
    }

    end {
        if ($PassThru) {
            Complete-TestResult -Result $result
        }

        if ($null -ne $failure) {
            $PSCmdlet.WriteError($failure)
        }
    }
}
