#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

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
    # Each seed data file this suite reads, with the columns its step reads from a row. A file
    # whose header loses one of these is a step that reads an empty value for every row, which
    # Import-Csv reports as nothing at all. NameColumn is the column the step builds the object's
    # name from, so it must be unique.
    $script:DataFile = @(
        @{ File = 'OktaUsers.csv'; NameColumn = 'LoginPrefix'
            Columns = @('LoginPrefix', 'DisplayName', 'ManagerLoginPrefix', 'LifecycleState', 'OktaUserType',
                'Tier') }
        @{ File = 'OktaGroups.csv'; NameColumn = 'Name'
            Columns = @('Name', 'DisplayName', 'Description', 'Category', 'Assignment', 'Members') }
        @{ File = 'OktaGroupRules.csv'; NameColumn = 'Name'; Columns = @('Name', 'TargetGroup') }
        @{ File = 'OktaProfileAttributes.csv'; NameColumn = 'Name'; Columns = @('Name', 'Type') }
        @{ File = 'OktaApps.csv'; NameColumn = 'Name'
            Columns = @('Name', 'Label', 'Template', 'SignOnMode', 'Url', 'Category', 'Groups', 'DirectUsers') }
        @{ File = 'OktaPolicies.csv'; NameColumn = 'Name'
            Columns = @('Name', 'Type', 'Description', 'Groups', 'RuleName', 'RuleZone', 'RuleAccess',
                'MinLength', 'MaxAgeDays', 'MaxSessionIdleMinutes', 'MaxSessionLifetimeMinutes') }
        @{ File = 'OktaNetworkZones.csv'; NameColumn = 'Name'; Columns = @('Name', 'Type', 'Usage', 'Gateways') }
        @{ File = 'OktaUserTypes.csv'; NameColumn = 'Name'; Columns = @('Name', 'DisplayName', 'Description') }
        @{ File = 'OktaEventHooks.csv'; NameColumn = 'Name'; Columns = @('Name', 'Uri', 'Events') }
        @{ File = 'OktaLinkedObjects.csv'; NameColumn = 'PrimaryName'
            Columns = @('PrimaryName', 'PrimaryTitle', 'PrimaryDescription', 'AssociatedName', 'AssociatedTitle',
                'AssociatedDescription', 'Links') }
        @{ File = 'OktaTrustedOrigins.csv'; NameColumn = 'Name'; Columns = @('Name', 'Origin', 'Scopes') }
    )
}

# Exception to TST-01: this suite tests every seed data file under Providers/Okta/Data together,
# so no one file name fits it.
Describe 'Okta seed data' -Tag 'Unit', 'Contract' {

    BeforeAll {
        $script:DataPath = Join-Path $script:ModuleRoot 'Providers\Okta\Data'
        $script:Users = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaUsers.csv') -Encoding UTF8)
        $script:Groups = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaGroups.csv') -Encoding UTF8)
        $script:Rules = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaGroupRules.csv') -Encoding UTF8)
        $script:Attributes = @(
            Import-Csv -Path (Join-Path $script:DataPath 'OktaProfileAttributes.csv') -Encoding UTF8)
        $script:Apps = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaApps.csv') -Encoding UTF8)
        $script:Policies = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaPolicies.csv') -Encoding UTF8)
        $script:Zones = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaNetworkZones.csv') -Encoding UTF8)
        $script:UserTypes = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaUserTypes.csv') -Encoding UTF8)
        $script:Hooks = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaEventHooks.csv') -Encoding UTF8)
        $script:LinkedObjects = @(
            Import-Csv -Path (Join-Path $script:DataPath 'OktaLinkedObjects.csv') -Encoding UTF8)
        $script:Origins = @(Import-Csv -Path (Join-Path $script:DataPath 'OktaTrustedOrigins.csv') -Encoding UTF8)

        # A URL the seed sends to Okta, or an event hook Okta will post to, must be on a domain
        # reserved for documentation (RFC 2606), so nothing seeded can reach a real host.
        $script:IsReservedHost = {
            param([string]$Url)
            $uri = $null
            if (-not [uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) {
                return $false
            }
            $uri.Scheme -eq 'https' -and ($uri.Host -eq 'example.com' -or $uri.Host.EndsWith('.example.com'))
        }
    }

    It 'reads every seed data file the provider ships' -ForEach @(
        @{ ReadFile = @($script:DataFile | ForEach-Object { $_.File }) }
    ) {
        # A file added under Data with no entry above would be seeded with no check at all, which
        # is how seven of these eleven files went unread.
        $shipped = @(Get-ChildItem -Path $script:DataPath -Filter *.csv | ForEach-Object Name | Sort-Object)
        $read = @($ReadFile | Sort-Object)

        $shipped.Count | Should-BeGreaterThan 0
        ($shipped -join ', ') | Should-Be ($read -join ', ')
    }

    It '<File> has every column its step reads, at least one row, and unique names' -ForEach $script:DataFile {
        $rows = @(Import-Csv -Path (Join-Path $script:DataPath $File) -Encoding UTF8)
        $header = @($rows[0].PSObject.Properties.Name)
        $names = @($rows | ForEach-Object { $_.$NameColumn })

        $rows.Count | Should-BeGreaterThan 0
        (@($Columns | Where-Object { $header -notcontains $_ }) -join ', ') | Should-Be ''
        @($names | Where-Object { [string]::IsNullOrWhiteSpace($_) }) | Should-BeCollection -Count 0
        $duplicates = @($names | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object Name)
        ($duplicates -join ', ') | Should-Be ''
    }

    It '<File> carries no prefix, because the step applies it' -ForEach $script:DataFile {
        # The prefix comes from the connection at creation time. A literal in the data would be
        # doubled on create and survive a prefix change, so teardown would stop matching it.
        $text = [System.IO.File]::ReadAllText((Join-Path $script:DataPath $File))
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

    It 'points every app at an https address on a reserved example domain' {
        $bad = @($script:Apps | Where-Object { -not (& $script:IsReservedHost $_.Url) } | ForEach-Object Name)
        ($bad -join ', ') | Should-Be ''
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
        # 192.0.2.0/24, 198.51.100.0/24 and 203.0.113.0/24 are reserved for documentation (RFC
        # 5737), so a zone the seed creates, a blocklist above all, can never match a real
        # address.
        $range = '(192\.0\.2|198\.51\.100|203\.0\.113)\.\d{1,3}'
        $documentation = '^{0}(/2[4-9]|/3[0-2]|-{0})?$' -f $range
        $bad = foreach ($zone in $script:Zones) {
            if ($zone.Type -cne 'IP' -or $zone.Usage -cnotin 'POLICY', 'BLOCKLIST') { $zone.Name }
            $gateways = @($zone.Gateways -split ';' | Where-Object { $_ })
            if ($gateways.Count -eq 0) { "$($zone.Name): no gateways" }
            foreach ($gateway in $gateways) {
                if ($gateway -notmatch $documentation) { "$($zone.Name):$gateway" }
            }
        }

        (@($bad) -join ', ') | Should-Be ''
    }

    It 'names every user type as an identifier, and gives every typed user one that exists' {
        # The API name is the sanitised prefix followed by this name, and Okta accepts letters
        # and digits only. A user whose type is missing makes the user step throw.
        $typeNames = @($script:UserTypes.Name)
        $bad = @(
            $script:UserTypes | Where-Object { $_.Name -cnotmatch '^[A-Za-z][A-Za-z0-9]*$' } | ForEach-Object Name
            $script:Users | Where-Object { $_.OktaUserType -and $typeNames -cnotcontains $_.OktaUserType } |
                ForEach-Object LoginPrefix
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
