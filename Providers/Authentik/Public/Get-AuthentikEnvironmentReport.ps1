function Get-AuthentikEnvironmentReport {
    <#
    .SYNOPSIS
        Reads back what the seed created and renders it to the console or a file

    .DESCRIPTION
        Lists the seeded users with their memberships and lab attributes, the groups with
        their parents, member counts and roles, the roles with their holders, the applications
        with their provider type, launch URL and who is admitted by binding, the outposts with
        the providers they carry and whether anything is deployed behind them, the
        certificates with their expiry, the flows with their stages in order, the scope
        mappings with the applications they shape,
        the entitlements with who holds them, the policies with their type and what they are
        bound to, the notification rules with their transports, and the tokens and
        invitations with their expiry. Only objects the module
        can prove it owns are included, so the report is a picture of the seed and not of the
        instance.

        Console output is for a person; JSON, CSV and HTML are for a file, written by the one
        writer every provider shares, as UTF-8, because the seeded names carry accents on
        purpose and the default encoding on Windows PowerShell would destroy them. The report
        object is the shape every provider returns: Provider, Target, GeneratedOn, the instance's
        own facts, Counts, Sections, and one property per section. Each row of a section is an
        AuthentikReport<Noun> named for its section, such as AuthentikReportUser.

        Who is granted what, and what a policy is bound to, is read binding by binding from each
        application, entitlement and rule. A read that failed is reported as unknown and never as no
        grant: the value is $null, the Unread property of its row names it, and one warning says how
        many reads failed. What a policy is bound to is unknown as soon as one read failed, because the
        target that could not be read can be one of its own.

    .PARAMETER OutputFormat
        Console, JSON, HTML or CSV.

    .PARAMETER OutputPath
        The file to write, or for CSV the folder. Required for anything but Console.

    .PARAMETER PassThru
        Returns the report object as well.

    .INPUTS
        None.

    .OUTPUTS
        AuthentikEnvironmentReport, the shape every provider returns, when -PassThru is supplied.

    .EXAMPLE
        Get-AuthentikEnvironmentReport

        DESCRIPTION: Prints the seeded estate to the console
        OUTPUT: One table per object type
        USE CASE: A quick look after seeding

    .EXAMPLE
        Get-AuthentikEnvironmentReport -OutputFormat JSON -OutputPath ./authentik-report.json

        DESCRIPTION: Writes the report as JSON
        OUTPUT: The file, and nothing on the pipeline
        USE CASE: Diffing the estate before and after a change

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('AuthentikEnvironmentReport')]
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

    $connection = Get-AuthentikConnection

    $groups = @(Get-AuthentikSeededObject -Type Groups -Connection $connection)
    $groupNameByPk = @{}
    foreach ($group in $groups) { $groupNameByPk[[string]$group.pk] = $group.name }

    $users = @(Get-AuthentikSeededObject -Type Users -IncludeServiceAccount -Connection $connection)
    $memberCountByGroup = @{}
    foreach ($user in $users) {
        foreach ($pk in @($user.groups)) {
            $key = [string]$pk
            if (-not $memberCountByGroup.ContainsKey($key)) { $memberCountByGroup[$key] = 0 }
            $memberCountByGroup[$key]++
        }
    }

    $roles = @(Get-AuthentikSeededObject -Type Roles -Connection $connection)
    $roleNameByPk = @{}
    foreach ($role in $roles) { $roleNameByPk[[string]$role.pk] = $role.name }
    $groupsByRole = @{}
    foreach ($group in $groups) {
        foreach ($pk in @($group.roles)) {
            $key = [string]$pk
            if (-not $groupsByRole.ContainsKey($key)) {
                $groupsByRole[$key] = [System.Collections.Generic.List[string]]::new()
            }
            $groupsByRole[$key].Add($group.name)
        }
    }
    $userNameByPk = @{}
    foreach ($user in $users) { $userNameByPk[[string]$user.pk] = $user.username }

    $applications = @(Get-AuthentikSeededObject -Type Applications -Connection $connection)
    $outposts = @(Get-AuthentikSeededObject -Type Outposts -Connection $connection)
    $flows = @(Get-AuthentikSeededObject -Type Flows -Connection $connection)
    $stageNameByPk = @{}
    foreach ($stage in @(Get-AuthentikSeededObject -Type Stages -Connection $connection)) {
        $stageNameByPk[[string]$stage.pk] = $stage.name
    }
    $keypairs = @(Get-AuthentikSeededObject -Type Certificates -Connection $connection)
    $providerNameByPk = @{}
    foreach ($application in $applications) {
        if ($application.provider -and $application.provider_obj) {
            $providerNameByPk[[string]$application.provider] = $application.provider_obj.name
        }
    }
    $entitlements = @(Get-AuthentikSeededObject -Type Entitlements -Connection $connection)
    $mappings = @(Get-AuthentikSeededObject -Type ScopeMappings -Connection $connection)
    $tokens = @(Get-AuthentikSeededObject -Type Tokens -Connection $connection)
    $invitations = @(Get-AuthentikSeededObject -Type Invitations -Connection $connection)
    $policies = @(Get-AuthentikSeededObject -Type Policies -Connection $connection)
    $rules = @(Get-AuthentikSeededObject -Type NotificationRules -Connection $connection)
    $transports = @(Get-AuthentikSeededObject -Type NotificationTransports -Connection $connection)
    $transportNameByPk = @{}
    foreach ($transport in $transports) { $transportNameByPk[[string]$transport.pk] = $transport.name }

    # Bindings tell which application each policy governs and who is admitted to what. Read
    # per seeded target, which is the side that has a filter.
    $boundTo = @{}
    $grantedTo = @{}
    $subjectOf = {
        param($binding)
        if ($binding.group) {
            if ($groupNameByPk.ContainsKey([string]$binding.group)) {
                return $groupNameByPk[[string]$binding.group]
            } else {
                return "group $($binding.group)"
            }
        }
        if ($binding.user) {
            if ($userNameByPk.ContainsKey([string]$binding.user)) {
                return $userNameByPk[[string]$binding.user]
            } else {
                return "user $($binding.user)"
            }
        }
        $null
    }
    $bindingTargets = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($application in $applications) {
        $bindingTargets.Add(@{ Uuid = [string]$application.pbm_uuid; Label = $application.slug })
    }
    foreach ($entitlement in $entitlements) {
        $label = '{0}/{1}' -f $entitlement.app_slug, $entitlement.name
        $bindingTargets.Add(@{ Uuid = [string]$entitlement.pbm_uuid; Label = $label })
    }
    foreach ($rule in $rules) { $bindingTargets.Add(@{ Uuid = [string]$rule.pk; Label = $rule.name }) }
    $unreadTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $firstError = $null
    foreach ($bindingTarget in $bindingTargets) {
        try {
            $requestArgs = @{
                Method = 'GET'
                Path = '/policies/bindings/'
                Query = @{ target = $bindingTarget.Uuid }
                Connection = $connection
                Paginate = $true
            }
            $bindings = @(Invoke-AuthentikRequest @requestArgs)
            foreach ($binding in $bindings) {
                if ($binding.policy) {
                    $key = [string]$binding.policy
                    if (-not $boundTo.ContainsKey($key)) {
                        $boundTo[$key] = [System.Collections.Generic.List[object]]::new()
                    }
                    $boundTo[$key].Add([PSCustomObject]@{
                            Slug = $bindingTarget.Label
                            Order = $binding.order
                            Enabled = $binding.enabled
                        })
                    continue
                }
                $subject = & $subjectOf $binding
                if (-not $subject) { continue }
                if (-not $grantedTo.ContainsKey($bindingTarget.Uuid)) {
                    $grantedTo[$bindingTarget.Uuid] = [System.Collections.Generic.List[string]]::new()
                }
                $grantedTo[$bindingTarget.Uuid].Add($subject)
            }
        } catch {
            $null = $unreadTargets.Add($bindingTarget.Uuid)
            if ($null -eq $firstError) { $firstError = $_.Exception.Message }
            Write-Verbose "Could not read bindings for $($bindingTarget.Label): $($_.Exception.Message)"
        }
    }
    $warningArgs = @{
        What = 'bindings of {0} out of {1} application(s), entitlement(s) and notification rule(s)'
        UnreadCount = $unreadTargets.Count
        RequestCount = $bindingTargets.Count
        FirstError = $firstError
    }
    Write-TestUnreadWarning @warningArgs

    $attribute = {
        param($object, $name)
        if ($object.attributes -and $object.attributes.PSObject.Properties[$name]) {
            $object.attributes.$name
        } else {
            $null
        }
    }
    # The names of the objects a list of primary keys points at. A key with no object behind it is
    # dropped, or with -KeepUnknown written as it is.
    $namesOf = {
        param($keys, $nameByPk, [switch]$KeepUnknown)
        foreach ($key in $keys) {
            if ($nameByPk.ContainsKey([string]$key)) {
                $nameByPk[[string]$key]
            } elseif ($KeepUnknown) {
                $key
            }
        }
    }

    # PowerShell 7 hands an ISO timestamp back from JSON as a DateTime; 5.1 leaves the string.
    $asOffset = {
        param($value)
        if ($null -eq $value -or '' -eq $value) { return $null }
        if ($value -is [DateTimeOffset]) { return $value }
        if ($value -is [DateTime]) { return [DateTimeOffset]::new($value.ToUniversalTime(), [TimeSpan]::Zero) }
        try {
            $culture = [Globalization.CultureInfo]::InvariantCulture
            $style = [Globalization.DateTimeStyles]::AssumeUniversal
            return [DateTimeOffset]::Parse([string]$value, $culture, $style)
        } catch {
            return $null
        }
    }

    $sections = [ordered]@{
        Users = @($users | Sort-Object username | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportUser'
                    Username = $_.username
                    Name = $_.name
                    Type = $_.type
                    Active = [bool]$_.is_active
                    Groups = (@(& $namesOf $_.groups $groupNameByPk) -join '; ')
                    Department = (& $attribute $_ 'labDepartment')
                    Clearance = (& $attribute $_ 'labClearanceLevel')
                    Contractor = [bool](& $attribute $_ 'labIsContractor')
                    RiskScore = (& $attribute $_ 'labRiskScore')
                }
            })
        Groups = @($groups | Sort-Object name | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportGroup'
                    Name = $_.name
                    Parents = (@(& $namesOf $_.parents $groupNameByPk) -join '; ')
                    MemberCount = $(if ($memberCountByGroup.ContainsKey([string]$_.pk)) {
                            $memberCountByGroup[[string]$_.pk]
                        } else {
                            0
                        })
                    Category = (& $attribute $_ 'labCategory')
                    Roles = (@(& $namesOf $_.roles $roleNameByPk) -join '; ')
                }
            })
        Roles = @($roles | Sort-Object name | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportRole'
                    Name = $_.name
                    Groups = (@($groupsByRole[[string]$_.pk]) -join '; ')
                }
            })
        Applications = @($applications | Sort-Object name | ForEach-Object {
                $isUnread = $unreadTargets.Contains([string]$_.pbm_uuid)
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportApplication'
                    Name = $_.name
                    Slug = $_.slug
                    ProviderType = $(if ($_.provider_obj) { $_.provider_obj.verbose_name } else { 'None' })
                    LaunchUrl = $_.meta_launch_url
                    Hidden = [bool]$_.meta_hide
                    GrantedTo = if ($isUnread) { $null } else { @($grantedTo[[string]$_.pbm_uuid]) -join '; ' }
                    Unread = @(if ($isUnread) { 'GrantedTo' })
                }
            })
        Outposts = @($outposts | Sort-Object name | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportOutpost'
                    Name = $_.name
                    Type = $_.type
                    Providers = (@(& $namesOf $_.providers $providerNameByPk -KeepUnknown) -join '; ')
                    Deployed = [bool]$_.service_connection
                }
            })
        Certificates = @($keypairs | Sort-Object name | ForEach-Object {
                $expiresAt = & $asOffset $_.cert_expiry
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportCertificate'
                    Name = $_.name
                    Subject = $_.cert_subject
                    Expires = $(if ($expiresAt) { $expiresAt.UtcDateTime } else { $null })
                }
            })
        Flows = @($flows | Sort-Object slug | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportFlow'
                    Name = $_.name
                    Slug = $_.slug
                    Designation = $_.designation
                    Stages = (@(& $namesOf $_.stages $stageNameByPk -KeepUnknown) -join ' > ')
                }
            })
        ScopeMappings = @($mappings | Sort-Object name | ForEach-Object {
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportScopeMapping'
                    Name = $_.name
                    Scope = $_.scope_name
                    Description = $_.description
                }
            })
        Entitlements = @($entitlements | Sort-Object app_slug, name | ForEach-Object {
                $isUnread = $unreadTargets.Contains([string]$_.pbm_uuid)
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportEntitlement'
                    Application = $_.app_slug
                    Name = $_.name
                    GrantedTo = if ($isUnread) { $null } else { @($grantedTo[[string]$_.pbm_uuid]) -join '; ' }
                    Unread = @(if ($isUnread) { 'GrantedTo' })
                }
            })
        Policies = @($policies | Sort-Object name | ForEach-Object {
                $bindings = @($boundTo[[string]$_.pk])
                $boundLabels = @($bindings | ForEach-Object { $_.Slug })
                $enabledStates = @($bindings | ForEach-Object { $_.Enabled })
                # A binding is read from its target, so any target that was not read can be bound to it.
                $isUnread = $unreadTargets.Count -gt 0
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportPolicy'
                    Name = $_.name
                    Type = $_.verbose_name
                    BoundTo = if ($isUnread) { $null } else { $boundLabels -join '; ' }
                    Enabled = if ($isUnread) { $null } else { $enabledStates -join '; ' }
                    Unread = @(if ($isUnread) { 'BoundTo', 'Enabled' })
                }
            })
        NotificationRules = @($rules | Sort-Object name | ForEach-Object {
                $isUnread = $unreadTargets.Contains([string]$_.pk)
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportNotificationRule'
                    Name = $_.name
                    Severity = $_.severity
                    Transports = (@(& $namesOf $_.transports $transportNameByPk -KeepUnknown) -join '; ')
                    Triggers = $(
                        $ruleName = $_.name
                        $triggered = @($policies | Where-Object {
                                @($boundTo[[string]$_.pk] | Where-Object { $_.Slug -eq $ruleName }).Count -gt 0
                            })
                        if ($isUnread) { $null } else { @($triggered | ForEach-Object { $_.name }) -join '; ' }
                    )
                    Unread = @(if ($isUnread) { 'Triggers' })
                }
            })
        Tokens = @($tokens | Sort-Object identifier | ForEach-Object {
                $expiresAt = $null
                if ($_.expiring) { $expiresAt = & $asOffset $_.expires }
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportToken'
                    Identifier = $_.identifier
                    User = $(if ($_.user_obj) { $_.user_obj.username } else { $_.user })
                    Intent = $_.intent
                    Expires = $(if ($expiresAt) { $expiresAt.UtcDateTime } else { $null })
                    Expired = ($null -ne $expiresAt -and $expiresAt -lt [DateTimeOffset]::UtcNow)
                }
            })
        Invitations = @($invitations | Sort-Object name | ForEach-Object {
                $expiresAt = & $asOffset $_.expires
                [PSCustomObject]@{
                    PSTypeName = 'AuthentikReportInvitation'
                    Name = $_.name
                    Expires = $(if ($expiresAt) { $expiresAt.UtcDateTime } else { $null })
                    SingleUse = [bool]$_.single_use
                }
            })
    }
    # In the one order the console, the CSV folder and the HTML page all follow.
    $ordered = [ordered]@{}
    foreach ($name in $script:AuthentikReportSections) { $ordered[$name] = $sections[$name] }
    $reportArgs = @{
        Provider = 'Authentik'
        Target = $connection.BaseUrl
        TypeName = 'AuthentikEnvironmentReport'
        Property = ([ordered]@{
                GeneratedUtc = [DateTime]::UtcNow.ToString('o')
                BaseUrl = $connection.BaseUrl
                Prefix = $connection.Prefix
                AuthType = $connection.AuthType
            })
        Section = $ordered
    }
    $report = New-TestEnvironmentReport @reportArgs

    switch ($OutputFormat) {
        'Console' {
            Write-TestMessage -Message "Authentik Test Environment Report ($($connection.BaseUrl))" -Type Header
            foreach ($section in $script:AuthentikReportSections) {
                Write-TestInformation "$section ($(@($report.$section).Count)):" -ForegroundColor Cyan
                if (@($report.$section).Count -gt 0) {
                    $report.$section | ConvertTo-TestConsoleRow | Format-Table -AutoSize |
                        Out-String -Width 200 | Write-TestInformation
                } else { Write-TestInformation '' }
            }
        }
        default {
            $reportArgs = @{
                Report = $report
                OutputFormat = $OutputFormat
                OutputPath = $reportPath
                FilePrefix = 'AuthentikLab'
                Title = 'Authentik Test Environment Report'
            }
            Export-TestEnvironmentReport @reportArgs
        }
    }

    if ($PassThru) { return $report }
}
