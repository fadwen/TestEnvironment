function Get-OktaEnvironmentReport {
    <#
    .SYNOPSIS
        Reports on what this module has created in the connected tenant

    .DESCRIPTION
        Reads back the seeded users, groups, memberships, group rules, custom schema
        attributes and service app, and renders them.

        The report is the fastest way to answer the two questions that come up constantly with
        a licence-capped tenant: how many user slots are left, and did the group rules
        actually populate anything. Both are shown first for that reason.

        Memberships are read per group rather than per user, because Okta's group membership
        endpoint is authoritative and a user's own record does not list its groups.

        A read that Okta refused is reported as unknown and never as none or zero. The members of a
        group, and the groups and the users of an app, are then $null, and the Unread property of the
        row names them. A user type whose schema could not be read has a row of its own among the custom
        attributes that says so, and the count of that section is $null. One warning for each kind of
        read says how many failed and gives the first error.

    .PARAMETER OutputFormat
        Console, JSON, HTML or CSV. CSV writes one file per section, since users, groups
        and rules have nothing in common to flatten into a single table. The file formats are
        written by the one writer every provider shares.

    .PARAMETER OutputPath
        Destination file for JSON and HTML, or destination folder for CSV. Required for
        anything other than Console.

    .PARAMETER PassThru
        Return the report object as well as rendering it

    .INPUTS
        None.

    .OUTPUTS
        OktaEnvironmentReport describing the environment, when -PassThru is used

    .EXAMPLE
        Get-OktaEnvironmentReport

        Prints a summary to the console

    .EXAMPLE
        Get-OktaEnvironmentReport -OutputFormat HTML -OutputPath .\okta-lab.html

    .EXAMPLE
        Get-OktaEnvironmentReport -OutputFormat CSV -OutputPath .\reports\

        Writes one OktaLab<Section>.csv per section: OktaLabUsers.csv, OktaLabGroups.csv,
        OktaLabGroupRules.csv and so on

    .NOTES
        Author: Jeffrey Stuhr

        CSV export is written as UTF-8 explicitly. Windows PowerShell's Export-Csv defaults to
        ASCII and would replace every accented character in the seeded names with a question
        mark, which is the exact data loss those names exist to expose.

    .LINK
        New-OktaEnvironment
    #>

    [CmdletBinding()]
    [OutputType('OktaEnvironmentReport')]
    param(
        [Parameter()]
        [ValidateSet('Console', 'JSON', 'HTML', 'CSV')]
        [string]$OutputFormat = 'Console',

        [Parameter()]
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

    $connection = Get-OktaConnection

    $headroom = Get-OktaUserHeadroom -ActiveUserLimit $connection.ActiveUserLimit
    $users = @(Get-OktaSeededUser -Prefix $connection.Prefix -EmailDomain $connection.EmailDomain)
    $groupArgs = @{ Prefix = $connection.Prefix; SeedMarker = $connection.SeedMarker; WarnUnproven = $true }
    $groups = @(Get-OktaSeededGroup @groupArgs)

    # Found the way teardown finds them, so the report names the same objects it would remove.
    $seededArgs = @{ Connection = $connection; WarnUnproven = $true }
    $groupIds = @($groups | ForEach-Object { [string]$_.id })
    $rules = @(Get-OktaSeededObject -Type GroupRules -SeededGroupId $groupIds @seededArgs)

    $appArgs = @{ Prefix = $connection.Prefix; EmailDomain = $connection.EmailDomain; WarnUnproven = $true }
    $apps = @(Get-OktaSeededApp @appArgs -IncludeServiceApp)

    # The seeded user type as well as the default. Reading only the default schema is the exact
    # mistake the second user type exists to expose, so the report must not make it.
    $ownedTypes = @(Get-OktaSeededObject -Type UserTypes @seededArgs)
    $schemaTypes = @([PSCustomObject]@{ name = 'user'; default = $true }) + $ownedTypes

    # What could not be read, by kind: how many, and why the first one failed.
    $unread = @{}
    foreach ($kind in 'Schemas', 'Members', 'AppGroups', 'AppUsers') {
        $unread[$kind] = @{ Count = 0; FirstError = $null }
    }
    $keepUnread = {
        param([string]$Kind, [System.Management.Automation.ErrorRecord]$Failure)
        $unread[$Kind].Count++
        if ($null -eq $unread[$Kind].FirstError) {
            $unread[$Kind].FirstError = Get-TestErrorMessage -ErrorRecord $Failure
        }
    }

    # Each section is held as an array from the start, so a section with one item still has a
    # Count on Windows PowerShell 5.1, where a lone object has none.
    $customAttributes = @(foreach ($type in $schemaTypes) {
            $schemaPath = '/api/v1/meta/schemas/user/default'
            if (-not $type.default -and $type._links -and $type._links.schema) {
                $schemaPath = ([uri]$type._links.schema.href).AbsolutePath
            }

            $schema = $null
            try {
                $schema = Invoke-OktaRequest -Method GET -Path $schemaPath
            } catch {
                & $keepUnread 'Schemas' $_
                # A row that names the user type, because a file does not carry the warning.
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportCustomAttribute'
                    UserType = $type.name
                    Name = $null
                    Title = $null
                    Type = $null
                    Unread = @('Name', 'Title', 'Type')
                }
            }

            if ($schema -and $schema.definitions.custom.properties) {
                $schema.definitions.custom.properties.PSObject.Properties |
                    Where-Object { $_.Name -like 'lab*' } |
                    ForEach-Object {
                        [PSCustomObject]@{
                            PSTypeName = 'OktaReportCustomAttribute'
                            UserType = $type.name
                            Name = $_.Name
                            Title = $_.Value.title
                            Type = $_.Value.type
                            Unread = @()
                        }
                    }
            }
        })

    $zones = @(Get-OktaSeededObject -Type NetworkZones @seededArgs)
    $policies = @(Get-OktaSeededObject -Type Policies @seededArgs)
    $origins = @(Get-OktaSeededObject -Type TrustedOrigins @seededArgs)
    $hooks = @(Get-OktaSeededObject -Type EventHooks @seededArgs)

    # Only the definitions teardown would remove, so the report names the same objects it does.
    $proofArgs = @{ Prefix = $connection.Prefix; SeedMarker = $connection.SeedMarker }
    $linkedObjects = @(Invoke-OktaRequest -Method GET -Path '/api/v1/meta/schemas/user/linkedObjects' |
            Where-Object { Test-OktaSeededLinkedObject -Definition $_ @proofArgs })

    $userReport = @(foreach ($user in $users) {
            [PSCustomObject]@{
                PSTypeName = 'OktaReportUser'
                Login = $user.profile.login
                Name = $user.profile.displayName
                Status = $user.status
                Title = $user.profile.title
                Department = $user.profile.department
                Manager = $user.profile.manager
                Clearance = $user.profile.labClearanceLevel
                Contractor = $user.profile.labIsContractor
                RiskScore = $user.profile.labRiskScore
            }
        })

    $groupReport = @(foreach ($group in $groups) {
            # Wrapped for the same reason the app assignments are: a permission problem or a rate
            # limit on ONE group should cost you that group's member count, not the whole report.
            $members = $null
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Path = "/api/v1/groups/$($group.id)/users"
                    Query = @{ limit = 200 }
                    Paginate = $true
                }
                $members = @(Invoke-OktaRequest @requestArgs)
            } catch {
                & $keepUnread 'Members' $_
            }
            $isRead = $null -ne $members

            [PSCustomObject]@{
                PSTypeName = 'OktaReportGroup'
                Name = $group.profile.name
                Description = $group.profile.description
                MemberCount = if ($isRead) { $members.Count } else { $null }
                Members = if ($isRead) { , @($members | ForEach-Object { $_.profile.login }) } else { $null }
                Unread = @(if (-not $isRead) { 'MemberCount', 'Members' })
            }
        })

    # Assignments are read per app rather than per user, because Okta's app-user endpoint is
    # authoritative and a user's own record does not list the apps they can reach. The scope
    # field is what distinguishes a direct assignment from a group-derived one, and keeping
    # both counts separate is the whole point: an access review that reports only the total
    # cannot tell you who would lose access if a group were unassigned.
    $appReport = @(foreach ($app in $apps) {
            $assignedGroups = $null
            $assignedUsers = $null
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Path = "/api/v1/apps/$($app.id)/groups"
                    Query = @{ limit = 200 }
                    Paginate = $true
                }
                $assignedGroups = @(Invoke-OktaRequest @requestArgs)
            } catch {
                & $keepUnread 'AppGroups' $_
            }
            try {
                $requestArgs = @{
                    Method = 'GET'
                    Path = "/api/v1/apps/$($app.id)/users"
                    Query = @{ limit = 200 }
                    Paginate = $true
                }
                $assignedUsers = @(Invoke-OktaRequest @requestArgs)
            } catch {
                & $keepUnread 'AppUsers' $_
            }
            $hasGroups = $null -ne $assignedGroups
            $hasUsers = $null -ne $assignedUsers
            $directUsers = @($assignedUsers | Where-Object { $_.scope -eq 'USER' } |
                    ForEach-Object { $_.credentials.userName })

            [PSCustomObject]@{
                PSTypeName = 'OktaReportApp'
                Label = $app.label
                Id = $app.id
                Status = $app.status
                SignOnMode = $app.signOnMode
                GroupCount = if ($hasGroups) { $assignedGroups.Count } else { $null }
                UserCount = if ($hasUsers) { $assignedUsers.Count } else { $null }
                DirectUsers = if ($hasUsers) { , $directUsers } else { $null }
                Unread = @(
                    if (-not $hasGroups) { 'GroupCount' }
                    if (-not $hasUsers) { 'UserCount', 'DirectUsers' }
                )
            }
        })

    $kinds = [ordered]@{
        Schemas = @{ What = 'schema of {0} out of {1} user type(s)'; RequestCount = $schemaTypes.Count }
        Members = @{ What = 'members of {0} out of {1} group(s)'; RequestCount = $groups.Count }
        AppGroups = @{ What = 'groups assigned to {0} out of {1} app(s)'; RequestCount = $apps.Count }
        AppUsers = @{ What = 'users assigned to {0} out of {1} app(s)'; RequestCount = $apps.Count }
    }
    foreach ($kind in $kinds.Keys) {
        $warningArgs = $kinds[$kind]
        $warningArgs['UnreadCount'] = $unread[$kind].Count
        $warningArgs['FirstError'] = $unread[$kind].FirstError
        Write-TestUnreadWarning @warningArgs
    }

    $ruleReport = @(foreach ($rule in $rules) {
            [PSCustomObject]@{
                PSTypeName = 'OktaReportGroupRule'
                Name = $rule.name
                Status = $rule.status
                Expression = $rule.conditions.expression.value
                TargetIds = @($rule.actions.assignUserToGroups.groupIds)
            }
        })

    $sections = [ordered]@{
        Users = $userReport
        Groups = $groupReport
        GroupRules = $ruleReport
        CustomAttributes = $customAttributes
        Apps = $appReport
        UserTypes = @($ownedTypes | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportUserType'
                    Name = $_.name
                    DisplayName = $_.displayName
                    Id = $_.id
                }
            })
        NetworkZones = @($zones | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportNetworkZone'
                    Name = $_.name
                    Usage = $_.usage
                    Status = $_.status
                    Gateways = @($_.gateways | ForEach-Object { $_.value })
                }
            })
        Policies = @($policies | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportPolicy'
                    Name = $_.name
                    Type = $_.type
                    Status = $_.status
                    Priority = $_.priority
                }
            })
        TrustedOrigins = @($origins | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportTrustedOrigin'
                    Name = $_.name
                    Origin = $_.origin
                    Scopes = @($_.scopes | ForEach-Object { $_.type })
                }
            })
        EventHooks = @($hooks | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportEventHook'
                    Name = $_.name
                    Status = $_.status
                    Uri = $_.channel.config.uri
                    Events = @($_.events.items)
                }
            })
        LinkedObjects = @($linkedObjects | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'OktaReportLinkedObject'
                    Primary = $_.primary.name
                    Associated = $_.associated.name
                }
            })
    }

    $reportArgs = @{
        Provider = 'Okta'
        Target = $connection.OrgUrl
        TypeName = 'OktaEnvironmentReport'
        Section = $sections
        PartialSection = @(if ($unread['Schemas'].Count -gt 0) { 'CustomAttributes' })
        Property = ([ordered]@{
                GeneratedUtc = [DateTime]::UtcNow.ToString('o')
                OrgUrl = $connection.OrgUrl
                Prefix = $connection.Prefix
                AuthType = $connection.AuthType
                Licence = [PSCustomObject]@{
                    ActiveUserLimit = $headroom.Limit
                    InUse = $headroom.InUse
                    Available = $headroom.Available
                }
            })
    }
    $report = New-TestEnvironmentReport @reportArgs

    switch ($OutputFormat) {
        'Console' {
            Write-TestMessage -Message "Okta Test Environment - $($report.OrgUrl)" -Type Header

            $licenceColour = if ($headroom.Available -le 0) { 'Red' } else { 'Green' }
            Write-TestInformation ("Active users: $($headroom.InUse)/$($headroom.Limit) " +
                "($($headroom.Available) free)") -ForegroundColor $licenceColour

            Write-TestInformation "`nSeeded users ($($userReport.Count)):" -ForegroundColor Cyan
            $userReport | Format-Table Login, Status, Department, Clearance, Contractor -AutoSize |
                Out-String | Write-TestInformation

            Write-TestInformation "Groups ($($groupReport.Count)):" -ForegroundColor Cyan
            $groupReport | ConvertTo-TestConsoleRow | Format-Table Name, MemberCount -AutoSize |
                Out-String | Write-TestInformation

            Write-TestInformation "Group rules ($($ruleReport.Count)):" -ForegroundColor Cyan
            $ruleReport | Format-Table Name, Status, Expression -AutoSize | Out-String | Write-TestInformation

            Write-TestInformation "User types ($(@($report.UserTypes).Count) beyond the default):" -ForegroundColor Cyan
            $report.UserTypes | Format-Table Name, DisplayName -AutoSize | Out-String | Write-TestInformation

            $attributeCount = $report.Counts.CustomAttributes
            $countText = if ($null -eq $attributeCount) { 'unknown' } else { $attributeCount }
            $attrHeading = 'Custom attributes ({0} across all schemas):' -f $countText
            Write-TestInformation $attrHeading -ForegroundColor Cyan
            $customAttributes | ConvertTo-TestConsoleRow | Format-Table UserType, Name, Type, Title -AutoSize |
                Out-String | Write-TestInformation

            Write-TestInformation "Apps ($(@($report.Apps).Count)):" -ForegroundColor Cyan
            $report.Apps | ConvertTo-TestConsoleRow |
                Format-Table Label, SignOnMode, GroupCount, UserCount -AutoSize |
                Out-String | Write-TestInformation

            Write-TestInformation "Network zones ($(@($report.NetworkZones).Count)):" -ForegroundColor Cyan
            $gateways = @{ Name = 'Gateways'; Expression = { $_.Gateways -join ', ' } }
            $report.NetworkZones | Select-Object Name, Usage, Status, $gateways |
                Format-Table -AutoSize | Out-String | Write-TestInformation

            Write-TestInformation "Policies ($(@($report.Policies).Count)):" -ForegroundColor Cyan
            $report.Policies | Format-Table Name, Type, Status, Priority -AutoSize |
                Out-String | Write-TestInformation

            Write-TestInformation "Trusted origins ($(@($report.TrustedOrigins).Count)):" -ForegroundColor Cyan
            $scopes = @{ Name = 'Scopes'; Expression = { $_.Scopes -join ', ' } }
            $report.TrustedOrigins | Select-Object Name, Origin, $scopes |
                Format-Table -AutoSize | Out-String | Write-TestInformation

            Write-TestInformation "Event hooks ($(@($report.EventHooks).Count)):" -ForegroundColor Cyan
            $eventCount = @{ Name = 'Events'; Expression = { @($_.Events).Count } }
            $report.EventHooks | Select-Object Name, Status, Uri, $eventCount |
                Format-Table -AutoSize | Out-String | Write-TestInformation

            Write-TestInformation "Linked objects ($(@($report.LinkedObjects).Count)):" -ForegroundColor Cyan
            $report.LinkedObjects | Format-Table Primary, Associated -AutoSize |
                Out-String | Write-TestInformation
        }

        default {
            # The tenant cap is the constraint the whole module is shaped around, so an exhausted
            # licence is marked rather than stated in the same voice as everything else.
            $licenceLine = "Active users: $($headroom.InUse) of $($headroom.Limit), $($headroom.Available) free"
            $export = @{
                Report = $report; OutputFormat = $OutputFormat; OutputPath = $reportPath
                FilePrefix = 'OktaLab'; Title = 'Okta Test Environment'
            }
            if ($headroom.Available -le 0) {
                $export['Warning'] = @($licenceLine)
            } else {
                $export['Note'] = @($licenceLine)
            }
            Export-TestEnvironmentReport @export
        }
    }

    if ($PassThru) { return $report }
}
