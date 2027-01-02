function New-ADTestOUStructure {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the standardized organizational unit (OU) structure for AD test data.
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Every creation goes through New-ADTestOU, which calls ShouldProcess.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('ADTestOUStructureResult')]
    param(
        [switch]$PassThru
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting New-ADTestOUStructure - CorrelationId: $correlationId"

        # Test prerequisites
        if (-not (Test-ADTestPrerequisite)) {
            throw ("Prerequisites not met. Please ensure Active Directory module is installed and you have " +
                "appropriate permissions.")
        }
    }

    process {
        # Everything that can fail without a unit being made comes first. After it the step writes its result
        # whatever happens, and its errors after that: a caller whose error preference is Stop then has every
        # unit tried too, and the result.
        try {
            Write-TestInformation ""
            Write-TestInformation "=========================================" -ForegroundColor Cyan
            Write-TestInformation "   Active Directory TestData OU Structure Creation" -ForegroundColor Cyan
            Write-TestInformation "=========================================" -ForegroundColor Cyan

            $domain = Get-ADTestDomain
            Write-Verbose "Detected domain: $($domain.DNSName) (DN: $($domain.DomainDN))"

            $csvPath = Join-Path -Path (Get-ADTestDataPath) -ChildPath 'ADUsers.csv'
            $departments = @(Import-Csv -LiteralPath $csvPath -ErrorAction Stop |
                    ForEach-Object { $_.Department } |
                    Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                    Sort-Object -Unique)
        } catch {
            $errorArgs = @{
                Message = "Failed to create organizational structure: $($_.Exception.Message)"
                ErrorId = 'ADTestOUStructureFailed'
                Category = [System.Management.Automation.ErrorCategory]::OperationStopped
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        $created = [System.Collections.Generic.List[string]]::new()
        $skipped = [System.Collections.Generic.List[string]]::new()
        $failed = [System.Collections.Generic.List[string]]::new()
        $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

        $rootName = $script:ADTestRootName
        $rootOU = "OU=$rootName,$($domain.DomainDN)"

        # In the order in which they are made: each parent before the units in it. Under is the label of the
        # parent, and Announce is said before the first unit of a kind.
        $units = @(
            @{
                Label = $rootName; Under = ''; Name = $rootName; Path = $domain.DomainDN
                Description = 'Root OU for all test data objects'; Announce = 'Creating main TestData OU...'
            }
            @{
                Label = 'Users'; Under = $rootName; Name = 'Users'; Path = $rootOU
                Description = 'Test user accounts organized by department'
            }
            @{
                Label = 'Groups'; Under = $rootName; Name = 'Groups'; Path = $rootOU
                Description = 'Security groups organized by category'
                Announce = 'Creating Groups category sub-OUs...'
            }
            foreach ($category in 'Department', 'Role', 'Location', 'Device', 'Resource', 'Administrative') {
                @{
                    Label = "Groups\$category"; Under = 'Groups'; Name = $category; Path = "OU=Groups,$rootOU"
                    Description = "$category-based security groups"
                }
            }
            @{
                Label = 'Devices'; Under = $rootName; Name = 'Devices'; Path = $rootOU
                Description = 'Computer and device objects organized by type'
                Announce = 'Creating Device type sub-OUs...'
            }
            foreach ($deviceType in 'Workstations', 'Servers', 'Printers', 'Mobile') {
                @{
                    Label = "Devices\$deviceType"; Under = 'Devices'; Name = $deviceType
                    Path = "OU=Devices,$rootOU"; Description = "$deviceType devices"
                }
            }
            @{
                Label = 'ServiceAccounts'; Under = $rootName; Name = 'ServiceAccounts'; Path = $rootOU
                Description = 'Service account objects for applications and services'
            }
            foreach ($department in $departments) {
                # The name of a unit cannot hold every character that a department can.
                $cleanName = ($department -replace '[^a-zA-Z0-9\s]', '' -replace '\s+', ' ').Trim()
                if ($cleanName) {
                    @{
                        Label = "Users\$cleanName"; Under = 'Users'; Name = $cleanName; Path = "OU=Users,$rootOU"
                        Description = "Users in the $department department"
                    }
                }
            }
        )

        $firstDepartment = $units | Where-Object { $_.Under -eq 'Users' } | Select-Object -First 1
        if ($firstDepartment) { $firstDepartment['Announce'] = 'Creating department sub-OUs...' }

        # The labels of the units that are not there: refused, declined, or in one that is not there. A unit
        # that could not be looked up is not among them. It may exist, and then the units in it can be made.
        $absent = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($unit in $units) {
            if ($absent.Contains($unit.Under)) {
                $null = $absent.Add($unit.Label)
                continue
            }
            if ($unit.ContainsKey('Announce')) { Write-TestMessage -Message $unit.Announce -Type Info }

            $result = New-ADTestOU -Name $unit.Name -Path $unit.Path -Description $unit.Description
            $message = "$($unit.Label): $($result.Message)"
            $errorId = $null
            switch ($result.Action) {
                'Created' { $created.Add($unit.Label) }
                'Skipped' { $skipped.Add($unit.Label) }
                'WhatIf' {
                    # Outside a preview the caller declined it.
                    if (-not $WhatIfPreference) { $null = $absent.Add($unit.Label) }
                }
                'Failed' {
                    $null = $absent.Add($unit.Label)
                    $errorId = 'ADTestOUNotCreated'
                    $category = [System.Management.Automation.ErrorCategory]::WriteError
                    if (@($units | Where-Object { $_.Under -eq $unit.Label }).Count -gt 0) {
                        $message = "$(Get-TestErrorMessage -Text $message). The units in it were not tried."
                    }
                }
                'LookupFailed' {
                    $errorId = 'ADTestOULookupFailed'
                    $category = [System.Management.Automation.ErrorCategory]::ReadError
                }
            }
            if ($errorId) {
                $failed.Add($message)
                $errorArgs = @{
                    Message = $message
                    ErrorId = $errorId
                    Category = $category
                    TargetObject = $result.DistinguishedName
                    InnerException = $result.Exception
                }
                $passOn.Add((New-TestErrorRecord @errorArgs))
            }
        }

        Write-TestMessage -Message "OU Creation Summary" -Type Info
        Write-TestMessage -Message "  OUs Created: $($created.Count)" -Type Info
        Write-TestMessage -Message "  OUs Skipped: $($skipped.Count)" -Type Warning
        if ($failed.Count -gt 0) {
            Write-TestMessage -Message "  OUs Failed: $($failed.Count)" -Type Error
        }

        if ($WhatIfPreference) {
            Write-TestMessage -Message "WHATIF: Organizational structure analysis complete!" -Type Warning
            Write-TestMessage -Message "Run without -WhatIf to create the actual OUs." -Type Warning
        } elseif ($failed.Count -eq 0) {
            Write-TestMessage -Message "Organizational structure creation complete!" -Type Success
        }

        if ($PassThru) {
            [PSCustomObject]@{
                PSTypeName = 'ADTestOUStructureResult'
                Created = $created.ToArray()
                Skipped = $skipped.ToArray()
                Failed = $failed.ToArray()
                # What every seed step calls the rows it could not do. Failed keeps its name for callers.
                Errors = $failed.ToArray()
            }
        }
        foreach ($errorRecord in $passOn) {
            $PSCmdlet.WriteError($errorRecord)
        }
    }

    end {
        Write-Verbose "Completed New-ADTestOUStructure - CorrelationId: $correlationId"
    }
}
