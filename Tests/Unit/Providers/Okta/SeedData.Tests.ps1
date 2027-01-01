#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Contract tests for the Okta provider's seed data.

    These are here rather than with the seeding tests because a shifted CSV column is a data
    defect, not a logic one, and it is silent: Import-Csv reports nothing at all when a row is
    short, and the missing value falls through to whatever the code treats as absent. One
    missing empty field in the middle of a 34-column row shifted six users by one, and a blank
    lifecycle state falls through to "create it active" - so nothing failed and nothing said so.

    They came across from the module's own contract suite when the provider moved, because
    every assertion below is about Okta specifically: the eight-user licence ceiling, the
    lifecycle states this org can create, the seed tag teardown identifies users by.

    No org is needed. Every assertion reads a CSV off disk.
#>

BeforeAll {
    # Tests/Unit/Providers/Okta -> the module root is four folders up. The data sits beside the
    # provider's code rather than at the module root, which is the point of the provider
    # folders: an Okta CSV is shared with nothing.
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
}

BeforeDiscovery {
    # Each seed data file this suite reads, with every column its New-Okta* step reads from a
    # row. A file whose header loses one of these is a step that reads an empty value for every
    # row, which Import-Csv reports as nothing at all. The columns a step never reads are left
    # out: Purpose in apps, zones, event hooks and trusted origins, Proxies in zones and
    # Description in group rules, which only document the row. NameColumn is the column the step
    # builds the object's name from, so it must be unique.
    $script:DataFile = @(
        @{
            File = 'OktaUsers.csv'
            NameColumn = 'LoginPrefix'
            Columns = @('LoginPrefix', 'FirstName', 'MiddleName', 'LastName', 'DisplayName', 'NickName',
                'HonorificPrefix', 'Title', 'UserType', 'Department', 'Division', 'Organization', 'CostCenter',
                'EmployeeNumber', 'ManagerLoginPrefix', 'MobilePhone', 'PrimaryPhone', 'StreetAddress', 'City',
                'State', 'ZipCode', 'CountryCode', 'PreferredLanguage', 'Locale', 'Timezone', 'LabBadgeId',
                'LabClearanceLevel', 'LabIsContractor', 'LabRiskScore', 'LabContractEndDate', 'LabEntitlements',
                'LabCostCenterOwner', 'Groups', 'LifecycleState', 'OktaUserType', 'LabAgencyName',
                'LabPurchaseOrder', 'Tier')
        }
        @{
            File = 'OktaGroups.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'DisplayName', 'Description', 'Category', 'Assignment', 'Members')
        }
        @{
            File = 'OktaGroupRules.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'TargetGroup', 'Expression', 'Activate')
        }
        @{
            File = 'OktaProfileAttributes.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'Title', 'Description', 'Type', 'ItemType', 'EnumValues', 'Required', 'MinLength',
                'MaxLength', 'Scope', 'Master', 'SelfPermission', 'UserType')
        }
        @{
            File = 'OktaApps.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'Label', 'Template', 'SignOnMode', 'Url', 'Category', 'Groups', 'DirectUsers')
        }
        @{
            File = 'OktaPolicies.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'Type', 'Description', 'Groups', 'RuleName', 'RuleZone', 'RuleAccess',
                'MinLength', 'MaxAgeDays', 'MaxSessionIdleMinutes', 'MaxSessionLifetimeMinutes')
        }
        @{
            File = 'OktaNetworkZones.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'Type', 'Usage', 'Gateways')
        }
        @{
            File = 'OktaUserTypes.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'DisplayName', 'Description')
        }
        @{
            File = 'OktaEventHooks.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'Uri', 'Events')
        }
        @{
            File = 'OktaLinkedObjects.csv'
            NameColumn = 'PrimaryName'
            Columns = @('PrimaryName', 'PrimaryTitle', 'PrimaryDescription', 'AssociatedName', 'AssociatedTitle',
                'AssociatedDescription', 'Links')
        }
        @{
            File = 'OktaTrustedOrigins.csv'
            NameColumn = 'Name'
            Columns = @('Name', 'Origin', 'Scopes')
        }
    )
}

# Exception to TST-01: this suite tests every seed data file under Providers/Okta/Data together,
# so no one file name fits it.
Describe 'Okta seed data' -Tag 'Unit', 'Contract' {

    BeforeAll {
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Helpers\CsvField.ps1')
        if (-not (Get-Module -Name TestEnvironment)) {
            Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
        }

        $script:DataPath = Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\Okta\Data'
        $script:ReadData = {
            param([string]$File)
            # A file of one row comes back as one object; every caller wraps the call in @().
            Import-Csv -LiteralPath (Join-Path -Path $script:DataPath -ChildPath $File) -Encoding UTF8
        }
        $script:Users = @(& $script:ReadData 'OktaUsers.csv')
        $script:Groups = @(& $script:ReadData 'OktaGroups.csv')
        $script:Rules = @(& $script:ReadData 'OktaGroupRules.csv')
        $script:Attributes = @(& $script:ReadData 'OktaProfileAttributes.csv')
        $script:Apps = @(& $script:ReadData 'OktaApps.csv')
        $script:Policies = @(& $script:ReadData 'OktaPolicies.csv')
        $script:Zones = @(& $script:ReadData 'OktaNetworkZones.csv')
        $script:UserTypes = @(& $script:ReadData 'OktaUserTypes.csv')
        $script:Hooks = @(& $script:ReadData 'OktaEventHooks.csv')
        $script:LinkedObjects = @(& $script:ReadData 'OktaLinkedObjects.csv')
        $script:Origins = @(& $script:ReadData 'OktaTrustedOrigins.csv')

        # The domain New-OktaApp rewrites to the connection's email domain. An app URL is the only
        # marker teardown can find every app type by, so it has to be on this domain; read from
        # the module so the test follows the value if it changes.
        $script:SeedDomain = InModuleScope -ModuleName TestEnvironment -ScriptBlock { $script:DefaultSeedDomain }

        # An event hook Okta will post to, or an origin it will trust, must be on a domain
        # reserved for documentation (RFC 2606), so nothing seeded can reach a real host.
        $script:IsReservedHost = {
            param([string]$Url)
            $uri = $null
            if (-not [uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) {
                return $false
            }
            $uri.Scheme -eq 'https' -and ($uri.Host -eq 'example.com' -or $uri.Host.EndsWith('.example.com'))
        }

        # A gateway is one address, an address range or a CIDR block, and every address it covers
        # must sit in one documentation /24 (RFC 5737), so a seeded zone, a blocklist above all,
        # can never match a real address.
        $script:IsDocumentationGateway = {
            param([string]$Gateway)
            $blocks = '192.0.2', '198.51.100', '203.0.113'
            $parse = {
                param([string]$Text)
                $address = $null
                $isAddress = [System.Net.IPAddress]::TryParse($Text, [ref]$address) -and
                    $address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and
                    $address.ToString() -eq $Text
                if ($isAddress) { , $address.GetAddressBytes() }
            }
            $blockOf = { param([byte[]]$Bytes) '{0}.{1}.{2}' -f $Bytes[0], $Bytes[1], $Bytes[2] }

            if ($Gateway -match '^([^/]+)/(\d{1,2})$') {
                $base = & $parse $Matches[1]
                $prefix = [int]$Matches[2]
                return $null -ne $base -and $prefix -ge 24 -and $prefix -le 32 -and
                    $blocks -contains (& $blockOf $base)
            }
            $ends = @($Gateway -split '-')
            if ($ends.Count -gt 2) {
                return $false
            }
            $first = & $parse $ends[0]
            $last = & $parse $ends[-1]
            if ($null -eq $first -or $null -eq $last) {
                return $false
            }
            $blocks -contains (& $blockOf $first) -and (& $blockOf $first) -eq (& $blockOf $last) -and
                $first[3] -le $last[3]
        }
    }

    It 'reads every seed data file the provider ships' -ForEach @(
        @{ ReadFile = @($script:DataFile | ForEach-Object { $_.File }) }
    ) {
        # A file added under Data with no entry above would be seeded with no check at all, which
        # is how seven of these eleven files went unread.
        $shipped = @(Get-ChildItem -LiteralPath $script:DataPath -Filter *.csv | ForEach-Object Name | Sort-Object)
        $read = @($ReadFile | Sort-Object)

        $shipped.Count | Should-BeGreaterThan 0
        ($shipped -join ', ') | Should-Be ($read -join ', ')
    }

    It '<File> has every column its step reads, at least one row, and unique names' -ForEach $script:DataFile {
        $rows = @(& $script:ReadData $File)
        $header = @($rows[0].PSObject.Properties.Name)
        $names = @($rows | ForEach-Object { $_.$NameColumn })

        $rows.Count | Should-BeGreaterThan 0
        (@($Columns | Where-Object { $header -notcontains $_ }) -join ', ') | Should-Be ''
        @($names | Where-Object { [string]::IsNullOrWhiteSpace($_) }) | Should-BeCollection -Count 0
        $duplicates = @($names | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object Name)
        ($duplicates -join ', ') | Should-Be ''
    }

    It '<File> has as many fields in every row as in its header' -ForEach $script:DataFile {
        # The defect this suite exists for: a row a field short or long reads every later value
        # under the wrong column, and Import-Csv says nothing. The header check above cannot see
        # it, because the header is the one line that is right.
        $path = Join-Path -Path $script:DataPath -ChildPath $File
        Get-TestCsvFieldCountReport -LiteralPath $path | Should-Be ''
    }

    It 'judges the gateway <Gateway> as documentation-only: <Expected>' -ForEach @(
        @{ Gateway = '192.0.2.0/24'; Expected = $true }
        @{ Gateway = '203.0.113.8/29'; Expected = $true }
        @{ Gateway = '198.51.100.7'; Expected = $true }
        @{ Gateway = '198.51.100.10-198.51.100.20'; Expected = $true }
        @{ Gateway = '198.51.100.20-203.0.113.5'; Expected = $false }
        @{ Gateway = '198.51.100.20-198.51.100.10'; Expected = $false }
        @{ Gateway = '192.0.2.999'; Expected = $false }
        @{ Gateway = '192.0.2.0/16'; Expected = $false }
        @{ Gateway = '10.0.0.0/8'; Expected = $false }
        @{ Gateway = '8.8.8.8'; Expected = $false }
        @{ Gateway = '192.0.2.1-192.0.2.5-192.0.2.9'; Expected = $false }
    ) {
        # The zone test is only as strict as this check, so its edges are pinned here: both
        # ends of a range in one block, in order, and every octet a real one.
        & $script:IsDocumentationGateway $Gateway | Should-Be $Expected
    }

    It 'counts the fields of a short, a long and a quoted row correctly' {
        # The helper the test above relies on, held to a file whose answer is known, so a parser
        # that miscounted could not make that test pass on every file.
        $path = Join-Path -Path $TestDrive -ChildPath 'fields.csv'
        $text = "`"A`",`"B`",`"C`"`n`"1`",`"2`",`"3`"`n`"1`",`"2`"`n`"1`",`"2`",`"3`",`"4`"`n`"1,5`",`"2`",`"3`"`n"
        [System.IO.File]::WriteAllText($path, $text, [System.Text.UTF8Encoding]::new($false))

        $found = @(Get-TestCsvFieldCountMismatch -LiteralPath $path)

        $found | Should-BeCollection -Count 2
        ('{0}:{1}' -f $found[0].Line, $found[0].Actual) | Should-Be '3:2'
        ('{0}:{1}' -f $found[1].Line, $found[1].Actual) | Should-Be '4:4'
        Get-TestCsvFieldCountReport -LiteralPath $path |
            Should-Be 'line 3: 2 fields, header has 3; line 4: 4 fields, header has 3'
    }

    It '<File> carries no prefix, because the step applies it' -ForEach $script:DataFile {
        # The prefix comes from the connection at creation time. A literal in the data would be
        # doubled on create and survive a prefix change, so teardown would stop matching it.
        $text = [System.IO.File]::ReadAllText((Join-Path -Path $script:DataPath -ChildPath $File))
        $text | Should-NotMatchString '(?i)zz-test'
    }

    It 'gives every app a template the app step can build, with the sign-on mode that template has' {
        # New-OktaApp throws on a template it does not know, partway through the seed.
        $modeByTemplate = @{
            bookmark = 'BOOKMARK'
            template_swa = 'BROWSER_PLUGIN'
            oidc_client = 'OPENID_CONNECT'
        }
        $bad = @($script:Apps | Where-Object {
                -not $modeByTemplate.ContainsKey($_.Template) -or $modeByTemplate[$_.Template] -cne $_.SignOnMode
            } | ForEach-Object Name)

        ($bad -join ', ') | Should-Be ''
    }

    It 'assigns apps only to groups and users that exist' {
        $groupNames = @($script:Groups.Name)
        $logins = @($script:Users.LoginPrefix)
        $dangling = foreach ($app in $script:Apps) {
            foreach ($group in @($app.Groups -split ';' | Where-Object { $_ })) {
                if ($groupNames -notcontains $group) { "$($app.Name):$group" }
            }
            foreach ($login in @($app.DirectUsers -split ';' | Where-Object { $_ })) {
                if ($logins -notcontains $login) { "$($app.Name):$login" }
            }
        }

        (@($dangling) -join ', ') | Should-Be ''
    }

    It 'has an app with a direct user who is <Case>' -ForEach @(
        @{ Case = 'in an assigned group as well, so a report has to tell the two apart'; InGroup = $true }
        @{ Case = 'in no assigned group, so a report of the groups alone misses them'; InGroup = $false }
    ) {
        # The help of New-OktaApp names both shapes. Payroll claimed the first for a user who was not
        # in its group, so nobody in the org had both assignments.
        $membersByGroup = @{}
        foreach ($group in $script:Groups) {
            $membersByGroup[$group.Name] = @($group.Members -split ';' | Where-Object { $_ })
        }
        $pairs = @(foreach ($app in $script:Apps) {
                $members = @($app.Groups -split ';' | Where-Object { $_ } | ForEach-Object { $membersByGroup[$_] })
                foreach ($login in @($app.DirectUsers -split ';' | Where-Object { $_ })) {
                    if (($members -contains $login) -eq $InGroup) { "$($app.Name):$login" }
                }
            })

        $expected = if ($InGroup) { 'Payroll:praghunathan' } else { 'Wiki:mbell' }
        $pairs | Should-ContainCollection $expected
    }

    It 'points every app at an https address on the seed domain, which the app step rewrites' {
        # New-OktaApp replaces the seed domain with the connection's email domain, and teardown
        # finds an app by that URL. An app on any other host, even another example.com one,
        # keeps its URL under a custom domain and is never found again.
        $bad = foreach ($app in $script:Apps) {
            $uri = $null
            $onSeedDomain = [uri]::TryCreate($app.Url, [System.UriKind]::Absolute, [ref]$uri) -and
                $uri.Scheme -eq 'https' -and
                ($uri.Host -eq $script:SeedDomain -or $uri.Host.EndsWith(".$($script:SeedDomain)"))
            if (-not $onSeedDomain) { $app.Name }
        }

        $script:SeedDomain | Should-BeLikeString '*.example.com'
        (@($bad) -join ', ') | Should-Be ''
    }

    It 'gives every policy a type the policy step builds, and every sign-on rule a name and an access' {
        $bad = @(foreach ($policy in $script:Policies) {
                if ($policy.Type -cnotin 'OKTA_SIGN_ON', 'PASSWORD') {
                    $policy.Name
                } elseif ($policy.Type -ceq 'OKTA_SIGN_ON' -and
                    (-not $policy.RuleName -or $policy.RuleAccess -cnotin 'ALLOW', 'DENY')) {
                    $policy.Name
                }
            })

        ($bad -join ', ') | Should-Be ''
    }

    It 'keeps every numeric policy setting a whole number or empty' {
        # The step casts each with [int] and leaves an empty one out, so text here ends the step.
        $columns = 'MinLength', 'MaxAgeDays', 'MaxSessionIdleMinutes', 'MaxSessionLifetimeMinutes'
        $bad = foreach ($policy in $script:Policies) {
            foreach ($column in $columns) {
                if ($policy.$column -and $policy.$column -notmatch '^\d+$') { "$($policy.Name).$column" }
            }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'applies policies only to groups that exist, and rules only to zones that exist' {
        # A rule naming a missing zone is created without its network condition, with a warning,
        # so the admin policy would allow sign-in from anywhere.
        $groupNames = @($script:Groups.Name)
        $zoneNames = @($script:Zones.Name)
        $dangling = foreach ($policy in $script:Policies) {
            foreach ($group in @($policy.Groups -split ';' | Where-Object { $_ })) {
                if ($groupNames -notcontains $group) { "$($policy.Name):$group" }
            }
            if ($policy.RuleZone -and $zoneNames -notcontains $policy.RuleZone) {
                "$($policy.Name):$($policy.RuleZone)"
            }
        }

        (@($dangling) -join ', ') | Should-Be ''
    }

    It 'gives every network zone a type and usage Okta takes, and only documentation address ranges' {
        $bad = foreach ($zone in $script:Zones) {
            if ($zone.Type -cne 'IP' -or $zone.Usage -cnotin 'POLICY', 'BLOCKLIST') { $zone.Name }
            $gateways = @($zone.Gateways -split ';' | Where-Object { $_ })
            if ($gateways.Count -eq 0) { "$($zone.Name): no gateways" }
            foreach ($gateway in $gateways) {
                if (-not (& $script:IsDocumentationGateway $gateway)) { "$($zone.Name):$gateway" }
            }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'names every user type as an identifier, and names only user types that exist' {
        # The API name is the sanitised prefix followed by this name, and Okta accepts letters
        # and digits only. A user whose type is missing makes the user step throw, and so does an
        # attribute whose type is missing, when the attribute step asks for that type's schema.
        $typeNames = @($script:UserTypes.Name)
        $bad = @(
            $script:UserTypes | Where-Object { $_.Name -cnotmatch '^[A-Za-z][A-Za-z0-9]*$' } | ForEach-Object Name
            $script:Users | Where-Object { $_.OktaUserType -and $typeNames -cnotcontains $_.OktaUserType } |
                ForEach-Object LoginPrefix
            $script:Attributes | Where-Object { $_.UserType -and $typeNames -cnotcontains $_.UserType } |
                ForEach-Object Name
        )

        ($bad -join ', ') | Should-Be ''
    }

    It 'sends every event hook to a reserved example domain, for at least one well-formed event type' {
        # Okta posts the org's events to this address, user names in them, so it must never be
        # a host that exists.
        $bad = foreach ($hook in $script:Hooks) {
            if (-not (& $script:IsReservedHost $hook.Uri)) { $hook.Name }
            $events = @($hook.Events -split ';' | Where-Object { $_ })
            if ($events.Count -eq 0) { "$($hook.Name): no events" }
            foreach ($eventType in $events) {
                if ($eventType -cnotmatch '^[a-z_]+(\.[a-z_]+)+$') { "$($hook.Name):$eventType" }
            }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'names both sides of every linked object as an identifier, and links only users that exist' {
        # The step skips a link to a missing user with a warning, and a pair without one '>' as
        # malformed, so neither fails; both leave the relationship the row describes unbuilt.
        $logins = @($script:Users.LoginPrefix)
        $bad = foreach ($definition in $script:LinkedObjects) {
            foreach ($name in $definition.PrimaryName, $definition.AssociatedName) {
                if ($name -cnotmatch '^[a-z][A-Za-z0-9]*$') { $name }
            }
            if ($definition.PrimaryName -ceq $definition.AssociatedName) { $definition.PrimaryName }
            foreach ($pair in @($definition.Links -split ';' | Where-Object { $_ })) {
                $parts = @($pair -split '>')
                if ($parts.Count -ne 2 -or $logins -notcontains $parts[0] -or $logins -notcontains $parts[1] -or
                    $parts[0] -eq $parts[1]) {
                    "$($definition.PrimaryName):$pair"
                }
            }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'gives every trusted origin a bare https origin on a reserved example domain, with known scopes' {
        $bad = foreach ($origin in $script:Origins) {
            $isOrigin = (& $script:IsReservedHost $origin.Origin) -and
                ([uri]$origin.Origin).GetLeftPart([System.UriPartial]::Authority) -eq $origin.Origin
            if (-not $isOrigin) { $origin.Name }
            $scopes = @($origin.Scopes -split ';' | Where-Object { $_ })
            if ($scopes.Count -eq 0) { "$($origin.Name): no scopes" }
            foreach ($scope in $scopes) {
                if ($scope -cnotin 'CORS', 'REDIRECT') { "$($origin.Name):$scope" }
            }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'ships exactly eight users, which is what the ten user licence leaves room for' {
        # The single most important number in this module. Nine would leave no slot for a
        # second admin; eleven would fail on creation with a licence error partway through.
        $script:Users.Count | Should-Be 8
    }

    It 'keeps every login ASCII even where the display name is not' {
        # A real directory has accented display names and plain logins. Getting this backwards
        # produces users who cannot sign in and URLs that need escaping everywhere.
        $nonAscii = @($script:Users | Where-Object { $_.LoginPrefix -notmatch '^[a-z0-9._-]+$' })
        @($nonAscii).Count | Should-Be 0
    }

    It 'ships display names that are not all ASCII' {
        # The counterpart: if somebody "cleans up" the accents, the encoding bugs these users
        # exist to expose stop being reachable.
        $accented = @($script:Users | Where-Object { $_.DisplayName -match '[^\x00-\x7F]' })
        @($accented).Count | Should-BeGreaterThan 0
    }

    It 'ships a display name outside the Latin alphabet, which the eight-user cap makes precious' {
        # This provider cannot grow past eight users, so it cannot carry the cohort of
        # writing systems the others hold. hkobayashi is its single non-Latin row, and that
        # is the whole reason she is written in kanji rather than romaji. Folding her back
        # leaves Okta covering accented Latin and nothing else.
        @($script:Users | Where-Object { $_.DisplayName -match '\p{IsCJKUnifiedIdeographs}' }).Count |
            Should-BeGreaterThan 0
    }

    It 'gives every manager reference a user that exists' {
        $logins = @($script:Users.LoginPrefix)
        $dangling = @($script:Users |
                Where-Object { $_.ManagerLoginPrefix -and $logins -notcontains $_.ManagerLoginPrefix })

        @($dangling).Count | Should-Be 0
    }

    It 'gives every group member a user that exists' {
        $logins = @($script:Users.LoginPrefix)
        $dangling = foreach ($group in $script:Groups) {
            foreach ($member in @($group.Members -split ';' | Where-Object { $_ })) {
                if ($logins -notcontains $member) { "$($group.Name):$member" }
            }
        }

        @($dangling) | Should-BeCollection @()
    }

    It 'gives every group rule a target group that exists' {
        $groupNames = @($script:Groups.Name)
        $dangling = @($script:Rules | Where-Object { $groupNames -notcontains $_.TargetGroup })

        @($dangling).Count | Should-Be 0
    }

    It 'writes group rules over custom attributes the schema defines' {
        # A rule naming an attribute the profile does not have is refused when it is created or
        # never matches anyone, and either way the group it fills stays empty.
        $attributeNames = @($script:Attributes.Name)
        $bad = foreach ($rule in $script:Rules) {
            foreach ($reference in [regex]::Matches($rule.Expression, '\buser\.(lab\w+)')) {
                $attribute = $reference.Groups[1].Value
                if ($attributeNames -cnotcontains $attribute) { "$($rule.Name):$attribute" }
            }
        }

        @($script:Rules | Where-Object { $_.Expression -match '\buser\.lab' }).Count | Should-BeGreaterThan 0
        (@($bad) -join ', ') | Should-Be ''
    }

    It 'lists on every user exactly the manual groups that list the user as a member' {
        # New-OktaGroup builds membership from the groups file, and New-OktaUser reports the
        # user's Groups column. Two lists of the same fact drift apart unless something holds
        # them together, and a group named only on the user does not exist at all.
        $bad = foreach ($user in $script:Users) {
            $stated = @($user.Groups -split ';' | Where-Object { $_ } | Sort-Object) -join ';'
            $member = @($script:Groups | Where-Object {
                    $_.Assignment -eq 'Manual' -and @($_.Members -split ';') -contains $user.LoginPrefix
                } | ForEach-Object Name | Sort-Object) -join ';'
            if ($stated -cne $member) { "$($user.LoginPrefix): '$stated' against '$member'" }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'gives every user a lifecycle state the module knows how to create' {
        # This is a column alignment test wearing a different hat, and it earned its place:
        # one missing empty field in the middle of a 34 column row shifted six users by one,
        # which Import-Csv reports as nothing at all. The symptom was a blank lifecycle state,
        # and blank happens to fall through to "create it active", so nothing failed.
        $valid = @('Active', 'Staged', 'Suspended')
        $bad = @($script:Users | Where-Object { $valid -notcontains $_.LifecycleState })

        @($bad).Count | Should-Be 0
    }

    It 'keeps every boolean column parseable as a boolean' {
        # The same alignment failure from the other end of the row.
        $bad = @($script:Users | Where-Object { $_.LabIsContractor -notin @('TRUE', 'FALSE') })
        @($bad).Count | Should-Be 0
    }

    It 'carries a tier on every user, and every one is Core, because eight designed people leave no room for volume' {
        @($script:Users | Where-Object { $_.Tier -ne 'Core' }).Count | Should-Be 0
    }

    It 'ships all three lifecycle states, not just the easy one' {
        @($script:Users | Where-Object { $_.LifecycleState -eq 'Staged' }).Count | Should-Be 1
        @($script:Users | Where-Object { $_.LifecycleState -eq 'Suspended' }).Count | Should-Be 1
    }

    It 'ships a user with a risk score of zero' {
        # Zero is falsy in PowerShell, so a guard written as "if ($value)" drops it silently.
        # The attribute only tests that if a user actually carries the value.
        @($script:Users | Where-Object { $_.LabRiskScore -eq '0' }).Count | Should-BeGreaterThan 0
    }

    It 'ships a user with no entitlements and a user with several' {
        # An array attribute that is always populated does not exercise the empty case, and an
        # array that is always a single value does not exercise the join.
        @($script:Users | Where-Object { -not $_.LabEntitlements }).Count | Should-BeGreaterThan 0
        @($script:Users | Where-Object { @($_.LabEntitlements -split ';').Count -gt 1 }).Count |
            Should-BeGreaterThan 0
    }

    It 'covers more than one attribute type, which is the point of the custom schema' {
        # A schema of nothing but strings would not exercise the array, boolean and numeric
        # handling that flat exports actually break on.
        $types = @($script:Attributes.Type | Sort-Object -Unique)
        @($types).Count | Should-BeGreaterThan 2
    }

    It 'defines the seed tag teardown identifies users by' {
        @($script:Attributes.Name) | Should-ContainCollection 'labSeedTag'
    }

    It 'leaves the rule-driven groups with no manual members' {
        # A rule group with manual members cannot tell you whether the rule is working, which
        # is the only reason those groups exist.
        $contaminated = @($script:Groups | Where-Object { $_.Assignment -eq 'Rule' -and $_.Members })
        @($contaminated).Count | Should-Be 0
    }
}
