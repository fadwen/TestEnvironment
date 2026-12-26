function Get-EntraEnvironmentReport {
    <#
    .SYNOPSIS
        Reports what is currently seeded in the tenant, and how it is shaped

    .DESCRIPTION
        Reads the seeded environment back out of the tenant and reports it. It reads what is
        actually there rather than what the seed data says should be there, which is the only
        way the report can tell you that a step failed, that somebody deleted a group by
        hand, or that a dynamic group has not evaluated yet.

        Group membership is reported both directly and transitively, because the difference
        is the whole point of the nesting chain. A group that reports four direct members and
        ten transitive ones is working; if those numbers match, either the nesting failed or
        whatever produced the report only expanded one level.

        Licence assignment paths are resolved rather than counted. Graph reports an inherited
        licence and a directly-assigned one identically in assignedLicenses, and only
        licenseAssignmentStates distinguishes them - the inherited entry names the group in
        assignedByGroup. The report resolves that group id back to a name, because a report
        that hands you a bare GUID has made you do the interesting half of the work.

        A value that Graph refused to give is reported as unknown and never as none or zero. One
        warning for each kind says how many managers, licence states, member counts or app
        assignments could not be read, with the first reason. In the report object such a value is
        $null, and the Unread property of its row names it. The role eligibilities are read in one
        request, so when it is refused the whole section and its count are $null.

        The console prints unknown for each of them. The tables of the HTML page and the CSV files
        leave the cell of such a value empty and name it in the Unread column. A section that was
        not read is headed unknown on the page, and its CSV file has the one column Unread.

    .PARAMETER OutputFormat
        Console, JSON, HTML or CSV. The file formats are written by the one writer every
        provider shares; CSV is a folder with one file per section. -Format is kept as an alias.

    .PARAMETER OutputPath
        The file to write, or for CSV the folder. Required for anything but Console. -Path is
        kept as an alias.

    .PARAMETER PassThru
        Returns the report object as well.

    .INPUTS
        None.

    .OUTPUTS
        EntraEnvironmentReport, the shape every provider returns, when -PassThru is supplied.

    .EXAMPLE
        Get-EntraEnvironmentReport

        DESCRIPTION: Prints a summary of everything currently seeded
        OUTPUT: A per-type breakdown with membership and licence detail
        USE CASE: Confirming a seed worked, or seeing what is left after a partial teardown

    .EXAMPLE
        Get-EntraEnvironmentReport -OutputFormat JSON -OutputPath .\lab.json

        DESCRIPTION: Writes the full report as JSON
        OUTPUT: The file, and nothing on the pipeline
        USE CASE: Diffing the environment between runs

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('EntraEnvironmentReport')]
    param(
        [Parameter()]
        [Alias('Format')]
        [ValidateSet('Console', 'JSON', 'HTML', 'CSV')]
        [string]$OutputFormat = 'Console',

        [Parameter()]
        [Alias('Path')]
        [ValidateNotNullOrEmpty()]
        [string]$OutputPath,

        [Parameter()]
        [switch]$PassThru
    )

    # Before anything is read, so a report that cannot be written asks nothing of the service.
    try {
        $reportPath = Resolve-TestReportOutputPath -OutputFormat $OutputFormat -OutputPath $OutputPath
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $connection = Get-EntraConnection
    $marker = Get-EntraSeedMarker -Connection $connection

    Write-Verbose "Reading the seeded environment under '$($marker.Prefix)'"

    $users = @(Get-EntraSeededObject -Type Users -Connection $connection)
    $groups = @(Get-EntraSeededObject -Type Groups -Connection $connection)
    $devices = @(Get-EntraSeededObject -Type Devices -Connection $connection)
    $applications = @(Get-EntraSeededObject -Type Applications -Connection $connection)
    $principals = @(Get-EntraSeededObject -Type ServicePrincipals -Connection $connection)
    $locations = @(Get-EntraSeededObject -Type NamedLocations -Connection $connection)
    $policies = @(Get-EntraSeededObject -Type ConditionalAccessPolicies -Connection $connection)
    # Discovery raises a terminating error here rather than returning empty when it cannot tell,
    # because teardown has to distinguish the two. The report goes on, and $null stands for a read
    # that was refused: it is printed as unknown, where a zero would read as "none".
    $eligibilities = $null
    $capability = $connection.Capabilities
    if ($capability -and $capability.Known -and -not $capability.EntraP2) {
        # Without P2 there can be none, and the read would be refused: zero, not unknown.
        $eligibilities = @()
    } else {
        try {
            $eligibilities = @(Get-EntraSeededObject -Type RoleEligibilities -Connection $connection -ErrorAction Stop)
        } catch {
            Write-Warning "Could not read the role eligibilities, so they are reported as unknown: $($_.Exception.Message)"
        }
    }

    # Counted three different ways on purpose, because the three disagree and the disagreement
    # is the finding. userType misses the guest that was converted to a member; the #EXT# marker
    # misses the one created locally with userType Guest; externalUserState sees only the
    # invitations nobody has redeemed. Any single number here is wrong.
    $externalByType = @($users | Where-Object { $_.userType -eq 'Guest' })
    $externalByUpn = @($users | Where-Object { $_.userPrincipalName -like '*#EXT#@*' })
    $externalPending = @($users | Where-Object { $_.externalUserState -eq 'PendingAcceptance' })

    # Measured, not assumed. The whole point of the eligibility layer is that roleAssignments
    # returns nothing for these roles while three principals can activate into them, and a
    # report that printed a hardcoded zero next to that claim would be asserting it rather than
    # showing it. If this is ever non-zero, somebody made a standing assignment by hand. For the
    # same reason a role whose assignments cannot be read makes the count unknown, as an unreadable
    # eligibility read does: a partial count would print as a smaller number, often zero, which
    # reads as "none".
    # Read role by role: the id of an empty list is one $null, and Graph refuses a filter without a role.
    $seededRoles = @(Get-EntraSeededObject -Type DirectoryRoles -Connection $connection)
    $seededRoleIds = @(foreach ($role in $seededRoles) { $role.id })
    $unreadableRoleCount = 0
    $activeAssignments = @(
        foreach ($roleId in $seededRoleIds) {
            # Every role is still asked, so each one that cannot be read is named in a warning.
            $assignments = @()
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Connection = $connection
                    Paginate = $true
                    Path = '/roleManagement/directory/roleAssignments'
                    Query = @{ '$filter' = "roleDefinitionId eq '$roleId'"; '$select' = 'id,principalId,directoryScopeId' }
                }
                $assignments = @(Invoke-EntraRequest @requestArgs)
            } catch {
                $unreadableRoleCount++
                Write-Warning ("Could not read the standing assignments of role $roleId, so the count is " +
                    "reported as unknown: $($_.Exception.Message)")
            }
            $assignments
        }
    )

    # Resolved once so licence paths can name the group rather than hand back a GUID.
    $groupNameById = @{}
    foreach ($group in $groups) { $groupNameById[$group.id] = $group.displayName }

    $skuNameById = @{}
    try {
        foreach ($sku in (Invoke-EntraRequest -Method GET -Path '/subscribedSkus' -Connection $connection).value) {
            $skuNameById[$sku.skuId] = $sku.skuPartNumber
        }
    } catch {
        Write-Warning "Could not read the tenant's SKUs, so licences will be reported by id: $($_.Exception.Message)"
    }

    # Managers and licence states are fetched in batches rather than two calls per user. At AD
    # parity that is the difference between a report that takes three minutes and one that
    # takes twenty seconds, and it is the same six hundred requests either way.
    Write-Verbose "Reading managers and licence states for $($users.Count) user(s)"

    # One warning for each kind of read, however many of them failed. $What is its text, with the
    # number that failed and the number that was asked for.
    $warnUnread = {
        param([string]$What, [int]$UnreadCount, [int]$RequestCount, [string]$FirstError)

        $unreadText = $What -f $UnreadCount, $RequestCount
        Write-Warning "Could not read the $unreadText, reported as unknown. First error: $FirstError"
    }

    # What each request answered, by its reference, and which ones got no answer. A failed read is
    # never dropped: these run in one go for every user and group, which is when Graph throttles,
    # and a group of ninety shown with no members reads as an answer.
    $readBatch = {
        param([object[]]$BatchRequest, [string]$Activity, [string]$What, [int]$AbsentStatus)

        $read = @{ Body = @{}; Unread = @{} }
        if ($BatchRequest.Count -eq 0) { return $read }

        $firstError = $null
        $batchArgs = @{ Request = $BatchRequest; Connection = $connection; Activity = $Activity }
        foreach ($result in (Invoke-EntraBatch @batchArgs)) {
            if ($result.Success) {
                $read.Body[$result.Reference] = $result.Body
            } elseif ($AbsentStatus -eq 0 -or $result.Status -ne $AbsentStatus) {
                $read.Unread[$result.Reference] = $true
                if ($null -eq $firstError) { $firstError = $result.Error }
            }
        }
        if ($read.Unread.Count -gt 0) {
            & $warnUnread $What $read.Unread.Count $BatchRequest.Count $firstError
        }
        $read
    }

    $managerRequests = foreach ($user in $users) {
        [PSCustomObject]@{
            Reference = $user.id
            Method = 'GET'
            Url = "/users/$($user.id)/manager?`$select=displayName"
        }
    }
    $managerArgs = @{
        BatchRequest = @($managerRequests)
        Activity = 'Reading managers'
        What = 'manager of {0} out of {1} user(s)'
        # A user with no manager answers 404 here. Three of the core users are like that on
        # purpose, so it is a value rather than a failure.
        AbsentStatus = 404
    }
    $managerRead = & $readBatch @managerArgs

    $licenceRequests = foreach ($user in $users) {
        [PSCustomObject]@{
            Reference = $user.id
            Method = 'GET'
            Url = "/users/$($user.id)?`$select=licenseAssignmentStates"
        }
    }
    $licenceArgs = @{
        BatchRequest = @($licenceRequests)
        Activity = 'Reading licence states'
        What = 'licences of {0} out of {1} user(s)'
    }
    $licenceRead = & $readBatch @licenceArgs

    $userDetail = foreach ($user in $users) {
        $managerBody = $managerRead.Body[$user.id]
        $manager = if ($managerBody) { $managerBody.displayName } else { $null }
        $licenceBody = $licenceRead.Body[$user.id]
        $licenceStates = if ($licenceBody) { @($licenceBody.licenseAssignmentStates) } else { @() }

        # Resolved rather than counted. Graph reports an inherited licence and a directly
        # assigned one identically in assignedLicenses; only licenseAssignmentStates
        # distinguishes them, and only by naming the group id in assignedByGroup.
        $licenseDetail = foreach ($state in $licenceStates) {
            if (-not $state) { continue }
            $skuName = if ($skuNameById.ContainsKey($state.skuId)) { $skuNameById[$state.skuId] } else { $state.skuId }
            $path = if ($state.assignedByGroup) {
                $viaName = if ($groupNameById.ContainsKey($state.assignedByGroup)) { $groupNameById[$state.assignedByGroup] } else { $state.assignedByGroup }
                "Inherited from $viaName"
            } else { 'Direct' }
            '{0} ({1})' -f $skuName, $path
        }

        [PSCustomObject]@{
            PSTypeName = 'EntraReportUser'
            DisplayName = $user.displayName
            UserPrincipalName = $user.userPrincipalName
            Enabled = $user.accountEnabled
            Department = $user.department
            UsageLocation = $user.usageLocation
            Manager = $manager
            Licenses = if ($licenceRead.Unread.ContainsKey($user.id)) { $null } else { , @($licenseDetail) }

            # All three, never one derived from the others. A caller that wants to know whether
            # this identity is external has to decide which question it is actually asking.
            UserType = $user.userType
            ExternalUserState = $user.externalUserState
            IsExternalUpn = [bool]($user.userPrincipalName -like '*#EXT#@*')
            SeedProof = $user.SeedProof
            # Which of the values above are unknown rather than empty.
            Unread = @(
                if ($managerRead.Unread.ContainsKey($user.id)) { 'Manager' }
                if ($licenceRead.Unread.ContainsKey($user.id)) { 'Licenses' }
            )
        }
    }

    # Counted with $count rather than by paging every member. The difference between direct
    # and transitive membership is the whole point of the nesting, and at parity some groups
    # expand to nearly a hundred members - paging them all back just to measure the length is
    # a lot of traffic for a number Graph will return on its own.
    Write-Verbose "Counting membership for $($groups.Count) group(s)"

    $countMembership = {
        param($Relationship, $What)

        $requests = foreach ($group in $groups) {
            [PSCustomObject]@{
                Reference = $group.id
                Method = 'GET'
                Url = "/groups/$($group.id)/$Relationship/`$count"
                # Graph refuses a $count segment without this, and the header has to sit on
                # the inner request: the outer batch call's headers do not reach it.
                Headers = @{ 'ConsistencyLevel' = 'eventual' }
            }
        }
        & $readBatch -BatchRequest @($requests) -Activity "Counting $Relationship" -What $What
    }

    $directRead = & $countMembership 'members' 'direct member count of {0} out of {1} group(s)'
    $transitiveRead = & $countMembership 'transitiveMembers' 'transitive member count of {0} out of {1} group(s)'

    $groupDetail = foreach ($group in $groups) {
        # A count that was not read stays $null. A zero would say that the group is empty.
        $direct = $null
        if ($directRead.Body.ContainsKey($group.id)) { $direct = [int]$directRead.Body[$group.id] }
        $transitive = $null
        if ($transitiveRead.Body.ContainsKey($group.id)) { $transitive = [int]$transitiveRead.Body[$group.id] }

        [PSCustomObject]@{
            PSTypeName = 'EntraReportGroup'
            DisplayName = $group.displayName
            Kind = if (@($group.groupTypes) -contains 'Unified') { 'Unified' } else { 'Security' }
            Membership = if (@($group.groupTypes) -contains 'DynamicMembership') { 'Dynamic' } else { 'Assigned' }
            MembershipRule = $group.membershipRule
            DirectMembers = $direct
            TransitiveMembers = $transitive
            RoleAssignable = [bool]$group.isAssignableToRole
            Licenses = @($group.assignedLicenses | ForEach-Object {
                    if ($skuNameById.ContainsKey($_.skuId)) { $skuNameById[$_.skuId] } else { $_.skuId }
                })
            SeedProof = $group.SeedProof
            Unread = @(
                if ($null -eq $direct) { 'DirectMembers' }
                if ($null -eq $transitive) { 'TransitiveMembers' }
            )
        }
    }

    # Read one by one: the listing is paged, and a batch would give only its first page.
    $assignmentReads = @{ Asked = 0; Refused = 0; FirstError = $null }
    $applicationDetail = foreach ($application in $applications) {
        $principal = $principals | Where-Object { $_.appId -eq $application.appId } | Select-Object -First 1
        $assignments = @()
        $assignmentsRead = $true
        if ($principal) {
            $assignmentReads.Asked++
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Path = "/servicePrincipals/$($principal.id)/appRoleAssignedTo"
                    Connection = $connection
                    Paginate = $true
                }
                $assignments = @((Invoke-EntraRequest @requestArgs) | ForEach-Object { $_.principalDisplayName })
            } catch {
                $assignmentsRead = $false
                $assignmentReads.Refused++
                if ($null -eq $assignmentReads.FirstError) { $assignmentReads.FirstError = $_.Exception.Message }
            }
        }

        [PSCustomObject]@{
            PSTypeName = 'EntraReportApplication'
            DisplayName = $application.displayName
            AppId = $application.appId
            HasServicePrincipal = [bool]$principal
            Hidden = (@($application.tags) -contains 'HideApp')
            Assignments = if ($assignmentsRead) { , $assignments } else { $null }
            AssignmentCount = if ($assignmentsRead) { $assignments.Count } else { $null }
            SeedProof = $application.SeedProof
            Unread = @(if (-not $assignmentsRead) { 'Assignments', 'AssignmentCount' })
        }
    }
    if ($assignmentReads.Refused -gt 0) {
        $assignmentText = 'assignments of {0} out of {1} application(s)'
        & $warnUnread $assignmentText $assignmentReads.Refused $assignmentReads.Asked $assignmentReads.FirstError
    }

    # $null, and not an empty list, when the read was refused: the section is then unknown.
    $eligibilityDetail = if ($null -ne $eligibilities) {
        , @($eligibilities | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'EntraReportRoleEligibility'
                    Role = $_.displayName
                    PrincipalId = $_.principalId
                    Scope = $_.directoryScopeId

                    # Spelled out rather than left for the reader to infer from the scope string.
                    # A directory-wide eligibility and one confined to an administrative unit
                    # look nearly identical in the portal and are not remotely the same grant.
                    ScopeKind = if ($_.directoryScopeId -eq '/') { 'Directory' } else { 'AdministrativeUnit' }
                    Status = $_.status
                }
            })
    }

    $sections = [ordered]@{
        Users = @($userDetail)
        Groups = @($groupDetail)
        Applications = @($applicationDetail)
        Devices = @($devices | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'EntraReportDevice'
                    DisplayName = $_.displayName
                    OperatingSystem = $_.operatingSystem
                    IsCompliant = $_.isCompliant
                    IsManaged = $_.isManaged
                    Enabled = $_.accountEnabled
                    TrustType = $_.trustType
                }
            })
        NamedLocations = @($locations | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'EntraReportNamedLocation'
                    DisplayName = $_.displayName
                    Type = ($_.'@odata.type' -replace '#microsoft.graph.', '')
                }
            })
        Policies = @($policies | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'EntraReportPolicy'
                    DisplayName = $_.displayName
                    State = $_.state
                    GrantControls = @($_.grantControls.builtInControls)
                    Operator = $_.grantControls.operator
                }
            })
        RoleEligibilities = $eligibilityDetail
    }
    $reportArgs = @{
        Provider = 'Entra'
        Target = $connection.TenantId
        TypeName = 'EntraEnvironmentReport'
        Section = $sections
        Property = [ordered]@{
            TenantId = $connection.TenantId
            TenantName = $connection.TenantName
            Prefix = $marker.Prefix
            UpnSuffix = $marker.UpnSuffix
            ServicePrincipals = $principals.Count
            GuestsByUserType = $externalByType.Count
            GuestsByExternalUpn = $externalByUpn.Count
            GuestsPendingAcceptance = $externalPending.Count
            # $null when the tenant refused the read, which is "unknown" and not zero.
            RoleEligibilityCount = if ($null -eq $eligibilities) { $null } else { $eligibilities.Count }
            # $null when any seeded role's assignments could not be read: unknown, not zero.
            RoleAssignments = if ($unreadableRoleCount -gt 0) { $null } else { $activeAssignments.Count }
        }
    }
    $report = New-TestEnvironmentReport @reportArgs

    if ($OutputFormat -eq 'Console') {
        Write-TestMessage -Message "Entra test environment in $($report.TenantName) ($($report.TenantId))" -Type Header
        Write-TestInformation "Prefix $($report.Prefix) on $($report.UpnSuffix)"
        Write-TestInformation ''
        foreach ($property in $report.Counts.PSObject.Properties) {
            $countText = if ($null -eq $property.Value) { 'unknown' } else { $property.Value }
            Write-TestInformation ('  {0,-26} {1}' -f $property.Name, $countText)
        }
        # Directly below RoleEligibilities, the last of the counts, because the two are compared: who can
        # activate a role, and who holds one.
        $assigned = if ($null -eq $report.RoleAssignments) { 'unknown' } else { $report.RoleAssignments }
        Write-TestInformation ('  {0,-26} {1}' -f 'RoleAssignments', $assigned)
        foreach ($name in 'ServicePrincipals', 'GuestsByUserType', 'GuestsByExternalUpn', 'GuestsPendingAcceptance') {
            Write-TestInformation ('  {0,-26} {1}' -f $name, $report.$name)
        }
        Write-TestInformation ''
        Write-TestInformation 'Users'
        foreach ($u in $report.Users) {
            $managerText = if ($u.Unread -contains 'Manager') {
                'unknown'
            } elseif ($u.Manager) {
                $u.Manager
            } else {
                '(none)'
            }
            Write-TestInformation ('  {0,-40} enabled={1,-5} manager={2}' -f
                $u.DisplayName, $u.Enabled, $managerText)
            if ($u.Unread -contains 'Licenses') { Write-TestInformation '      licence: unknown' }
            foreach ($licence in $u.Licenses) { Write-TestInformation "      licence: $licence" }
        }
        Write-TestInformation ''
        Write-TestInformation 'Groups'
        foreach ($g in $report.Groups) {
            $directText = if ($null -eq $g.DirectMembers) { 'unknown' } else { $g.DirectMembers }
            $transitiveText = if ($null -eq $g.TransitiveMembers) { 'unknown' } else { $g.TransitiveMembers }
            Write-TestInformation ('  {0,-40} {1,-9} direct={2,-3} transitive={3,-3}{4}' -f
                $g.DisplayName, $g.Membership, $directText, $transitiveText,
                $(if ($g.Licenses) { " licences=$($g.Licenses -join ',')" } else { '' }))
        }
        Write-TestInformation ''
        Write-TestInformation 'Applications'
        foreach ($a in $report.Applications) {
            $assignmentText = if ($null -eq $a.AssignmentCount) { 'unknown' } else { $a.AssignmentCount }
            Write-TestInformation ('  {0,-40} sp={1,-5} assignments={2}' -f
                $a.DisplayName, $a.HasServicePrincipal, $assignmentText)
        }
        Write-TestInformation ''
        Write-TestInformation 'Conditional Access policies'
        foreach ($p in $report.Policies) {
            Write-TestInformation ('  {0,-46} {1}' -f $p.DisplayName, $p.State)
        }
    } else {
        $reportArgs = @{
            Report = $report
            OutputFormat = $OutputFormat
            OutputPath = $reportPath
            FilePrefix = 'EntraLab'
            Title = 'Entra Test Environment Report'
            Note = @("Tenant $($report.TenantName) ($($report.TenantId))", "Prefix $($report.Prefix) on $($report.UpnSuffix)")
        }
        Export-TestEnvironmentReport @reportArgs
    }

    if ($PassThru) { return $report }
}
