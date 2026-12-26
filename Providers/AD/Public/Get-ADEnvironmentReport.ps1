function Get-ADEnvironmentReport {
    <#
    .SYNOPSIS
        Generates a comprehensive report of the AD test environment

    .DESCRIPTION
        Reads the organizational units, users, service accounts, devices and groups under the
        seed OU, with every group's members, and reports them. Console output is for a person;
        JSON, CSV and HTML are for a file, written by the one writer every provider shares, as
        UTF-8, with CSV as a folder of one file per section. The report object is the shape
        every provider returns: Provider, Target, GeneratedOn, the domain, Counts, Sections, and
        one property per section.

        A listing or a membership that the directory did not give is reported as unknown and never as
        none or zero. A section whose listing failed is $null, and so is its count. The count of a
        group whose members could not be read is $null, the Unread property of its row names it, the
        GroupMembers section has a row for the group that says the same, and the count of that section
        is $null, because its rows are not all there. A warning gives the reason. An organizational unit
        that does not exist is an answer: its section is empty.

    .PARAMETER OutputFormat
        Console, JSON, HTML or CSV.

    .PARAMETER OutputPath
        The file to write, or for CSV the folder. Required for anything but Console.

    .PARAMETER PassThru
        Returns the report object as well.

    .EXAMPLE
        Get-ADEnvironmentReport

        Displays a console report with complete details

    .EXAMPLE
        Get-ADEnvironmentReport -OutputFormat HTML -OutputPath "C:\Reports\ADTestReport.html"

        Writes one HTML page with a table per section

    .EXAMPLE
        Get-ADEnvironmentReport -OutputFormat CSV -OutputPath "C:\Reports\"

        Writes one ADLab<Section>.csv per section, group members included

    .EXAMPLE
        $report = Get-ADEnvironmentReport -PassThru

        The report object, for a script

    .INPUTS
        None.

    .OUTPUTS
        ADEnvironmentReport, the shape every provider returns, when -PassThru is supplied

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('ADEnvironmentReport')]
    param(
        [ValidateSet('Console', 'JSON', 'HTML', 'CSV')]
        [string]$OutputFormat = 'Console',

        [string]$OutputPath,

        [switch]$PassThru
    )

    begin {
        $correlationId = [System.Guid]::NewGuid()
        Write-Verbose "Starting Get-ADEnvironmentReport - CorrelationId: $correlationId"

        # Before the domain is read, so a report that cannot be written asks nothing of it.
        try {
            $reportPath = Resolve-TestReportOutputPath -OutputFormat $OutputFormat -OutputPath $OutputPath
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }

        # Get domain information
        $domain = Get-ADTestDomain
    }

    process {
        try {
            Write-TestMessage -Message "Generating Active Directory Test Data Report" -Type Header

            $seedRoot = "OU=$($script:ADTestRootName),$($domain.DomainDN)"

            # What a listing found, as an array. $null is a listing that failed, and the report then says
            # unknown for it: an empty array would say that the directory holds none.
            $readListing = {
                param([string]$What, [scriptblock]$Listing)

                Write-TestMessage -Message "Collecting $What information..." -Type Info
                try {
                    return , @(& $Listing)
                } catch {
                    if (Test-ADTestNotFoundError $_) {
                        # The seed has not made the unit, or a teardown has removed it: there are none.
                        Write-Verbose "No organizational unit to read the $What information from."
                        return , @()
                    }
                    Write-Warning ("Could not read the $What information, reported as unknown: " +
                        $_.Exception.Message)
                }
                return $null
            }

            $testOUs = & $readListing 'OU' {
                $ouArgs = @{
                    Filter = '*'
                    SearchBase = $seedRoot
                    Properties = 'Description', 'ProtectedFromAccidentalDeletion'
                    ErrorAction = 'Stop'
                }
                Get-ADOrganizationalUnit @ouArgs
            }
            $testUsers = & $readListing 'user' {
                $userArgs = @{
                    Filter = '*'
                    SearchBase = "OU=Users,$seedRoot"
                    Properties = 'DisplayName', 'Department', 'Title', 'Office', 'Manager', 'Description'
                    ErrorAction = 'Stop'
                }
                Get-ADUser @userArgs
            }
            $testServiceAccounts = & $readListing 'service account' {
                $accountArgs = @{
                    Filter = '*'
                    SearchBase = "OU=ServiceAccounts,$seedRoot"
                    Properties = 'Description', 'ServicePrincipalNames', 'TrustedForDelegation'
                    ErrorAction = 'Stop'
                }
                Get-ADUser @accountArgs
            }
            $testDevices = & $readListing 'device' {
                $computerArgs = @{
                    Filter = '*'
                    SearchBase = "OU=Devices,$seedRoot"
                    Properties = 'OperatingSystem', 'OperatingSystemVersion', 'Description'
                    ErrorAction = 'Stop'
                }
                Get-ADComputer @computerArgs
            }
            $testGroups = & $readListing 'group' {
                $groupArgs = @{
                    Filter = '*'
                    SearchBase = "OU=Groups,$seedRoot"
                    Properties = 'Description'
                    ErrorAction = 'Stop'
                }
                Get-ADGroup @groupArgs
            }

            # The members group by group. A group whose members could not be read has no count, and a row
            # among the members that says so, because a file does not carry the warning.
            $groupRows = $null
            $memberRows = $null
            $unreadGroupCount = 0
            if ($null -ne $testGroups) {
                $groupRows = [System.Collections.Generic.List[object]]::new()
                $memberRows = [System.Collections.Generic.List[object]]::new()
                $firstError = $null
                foreach ($group in $testGroups) {
                    $members = $null
                    try {
                        $members = @(Get-ADGroupMember -Identity $group.DistinguishedName -ErrorAction Stop)
                    } catch {
                        $unreadGroupCount++
                        if ($null -eq $firstError) { $firstError = $_.Exception.Message }
                    }

                    $isRead = $null -ne $members
                    $groupRows.Add([PSCustomObject]@{
                            Name = $group.Name
                            GroupScope = $group.GroupScope
                            GroupCategory = $group.GroupCategory
                            Description = $group.Description
                            MemberCount = if ($isRead) { $members.Count } else { $null }
                            DistinguishedName = $group.DistinguishedName
                            Unread = @(if (-not $isRead) { 'MemberCount' })
                        })
                    if (-not $isRead) {
                        $memberRows.Add([PSCustomObject]@{
                                GroupName = $group.Name
                                GroupDistinguishedName = $group.DistinguishedName
                                MemberName = $null
                                MemberType = $null
                                MemberDistinguishedName = $null
                                MemberSamAccountName = $null
                                Unread = @(
                                    'MemberName', 'MemberType', 'MemberDistinguishedName', 'MemberSamAccountName')
                            })
                        continue
                    }
                    foreach ($member in $members) {
                        $memberRows.Add([PSCustomObject]@{
                                GroupName = $group.Name
                                GroupDistinguishedName = $group.DistinguishedName
                                MemberName = $member.Name
                                MemberType = $member.objectClass
                                MemberDistinguishedName = $member.DistinguishedName
                                MemberSamAccountName = $member.SamAccountName
                                Unread = @()
                            })
                    }
                }
                $warningArgs = @{
                    What = 'members of {0} out of {1} group(s)'
                    UnreadCount = $unreadGroupCount
                    RequestCount = $testGroups.Count
                    FirstError = $firstError
                }
                Write-TestUnreadWarning @warningArgs
            }

            # One shape and one file writer, shared with every provider. The AD objects are
            # projected to the columns a report reader wants rather than exported whole, because
            # a full ADUser is several hundred properties of which a handful say anything.
            $project = {
                param([object[]]$Found, [scriptblock]$Row)
                if ($null -eq $Found) { return $null }
                return , @($Found | ForEach-Object $Row)
            }
            $sections = [ordered]@{
                OrganizationalUnits = & $project $testOUs {
                    [PSCustomObject]@{
                        Name = $_.Name
                        DistinguishedName = $_.DistinguishedName
                        Description = $_.Description
                        ProtectedFromAccidentalDeletion = $_.ProtectedFromAccidentalDeletion
                        ParentOU = ($_.DistinguishedName -split ',', 2)[1]
                    }
                }
                Users = & $project $testUsers {
                    [PSCustomObject]@{
                        Name = $_.Name
                        SamAccountName = $_.SamAccountName
                        UserPrincipalName = $_.UserPrincipalName
                        DisplayName = $_.DisplayName
                        Department = $_.Department
                        Title = $_.Title
                        Office = $_.Office
                        Enabled = $_.Enabled
                        Manager = $_.Manager
                        Description = $_.Description
                        DistinguishedName = $_.DistinguishedName
                    }
                }
                ServiceAccounts = & $project $testServiceAccounts {
                    [PSCustomObject]@{
                        Name = $_.Name
                        SamAccountName = $_.SamAccountName
                        Description = $_.Description
                        Enabled = $_.Enabled
                        ServicePrincipalNames = @($_.ServicePrincipalNames)
                        TrustedForDelegation = [bool]$_.TrustedForDelegation
                        DistinguishedName = $_.DistinguishedName
                    }
                }
                Devices = & $project $testDevices {
                    [PSCustomObject]@{
                        Name = $_.Name
                        OperatingSystem = $_.OperatingSystem
                        OperatingSystemVersion = $_.OperatingSystemVersion
                        Enabled = $_.Enabled
                        Description = $_.Description
                        DistinguishedName = $_.DistinguishedName
                    }
                }
                Groups = $groupRows
                GroupMembers = $memberRows
            }
            $reportArgs = @{
                Provider = 'AD'
                Target = $domain.DNSName
                TypeName = 'ADEnvironmentReport'
                Section = $sections
                PartialSection = @(if ($unreadGroupCount -gt 0) { 'GroupMembers' })
                Property = ([ordered]@{ Domain = $domain.DNSName; CorrelationId = $correlationId })
            }
            $report = New-TestEnvironmentReport @reportArgs

            if ($OutputFormat -eq 'Console') {
                if ($report.Counts.OrganizationalUnits -gt 0) {
                    Write-TestInformation "=== ORGANIZATIONAL UNITS ===" -ForegroundColor Yellow
                    $report.OrganizationalUnits |
                        Format-Table Name, Description, ProtectedFromAccidentalDeletion -AutoSize |
                        Out-String -Width 200 | Write-TestInformation
                }
                if ($report.Counts.Users -gt 0) {
                    Write-TestInformation "=== USERS ===" -ForegroundColor Yellow
                    $report.Users | Format-Table Name, Department, Title, Enabled -AutoSize |
                        Out-String -Width 200 | Write-TestInformation
                }
                if ($report.Counts.ServiceAccounts -gt 0) {
                    Write-TestInformation "=== SERVICE ACCOUNTS ===" -ForegroundColor Yellow
                    $report.ServiceAccounts | Format-Table Name, SamAccountName, Description, Enabled -AutoSize |
                        Out-String -Width 200 | Write-TestInformation
                }
                if ($report.Counts.Devices -gt 0) {
                    Write-TestInformation "=== DEVICES ===" -ForegroundColor Yellow
                    $report.Devices | Format-Table Name, OperatingSystem, Enabled -AutoSize |
                        Out-String -Width 200 | Write-TestInformation
                }
                if ($report.Counts.Groups -gt 0) {
                    Write-TestInformation "=== SECURITY GROUPS ===" -ForegroundColor Yellow
                    $report.Groups | ConvertTo-TestConsoleRow |
                        Format-Table Name, GroupScope, MemberCount -AutoSize |
                        Out-String -Width 200 | Write-TestInformation
                }
                Write-TestMessage -Message "Active Directory Test Data Report" -Type Success
                Write-TestInformation ""
                Write-TestInformation "Domain: $($report.Domain)" -ForegroundColor Cyan
                Write-TestInformation "Generated: $($report.GeneratedOn)" -ForegroundColor Cyan
                Write-TestInformation ""
                Write-TestInformation "=== SUMMARY ===" -ForegroundColor Yellow
                foreach ($property in $report.Counts.PSObject.Properties) {
                    $countText = if ($null -eq $property.Value) { 'unknown' } else { $property.Value }
                    Write-TestInformation ('Total {0}: {1}' -f $property.Name, $countText) -ForegroundColor Green
                }
                Write-TestInformation ""
            } else {
                $reportArgs = @{
                    Report = $report
                    OutputFormat = $OutputFormat
                    OutputPath = $reportPath
                    FilePrefix = 'ADLab'
                    Title = 'Active Directory Test Environment Report'
                    Note = @("Domain $($domain.DNSName)")
                }
                Export-TestEnvironmentReport @reportArgs
            }

            if ($PassThru) { return $report }

        } catch {
            Write-Error "Failed to generate report: $($_.Exception.Message)" -ErrorAction Stop
        }
    }

    end {
        Write-Verbose "Completed Get-ADEnvironmentReport - CorrelationId: $correlationId"
    }
}
