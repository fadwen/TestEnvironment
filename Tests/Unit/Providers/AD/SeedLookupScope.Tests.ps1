#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Every directory search the AD seed runs inside a background job has to be scoped to the
    seed's own OU.

    The group membership step once searched the whole domain, so a group such as Email Users took
    in every enabled account the domain held. A live run added twelve real accounts, Administrator
    among them, to seeded groups 108 times, and on a production domain it would have added
    everyone. Nothing failed and the counts looked plausible. The manager lookup in the user step
    had the same shape: a display name matched across the whole domain.

    These read the source rather than run it. The searches happen inside Start-Job, where no mock
    can reach, so the shape of each call is the only thing a unit test can pin.

    The second group of tests covers the lookups outside jobs: a device's assigned user, a service
    account's manager, a group's owner, the groups a nesting or a password policy names. Each finds
    an object by display name, and a real account of the same name must never be linked to a seeded
    object, so each is scoped to the seed OU as well. A sAMAccountName is unique across the domain,
    so the checks that an account name is free are the one kind of lookup allowed to search it. The
    user and device steps ask Request-ADTestNewRow for those before their jobs start, and a test
    counts its two searches, so that another search of the whole domain there is noticed.
#>

BeforeDiscovery {
    # The group step no longer runs anything in a job: its membership rules are data, read by
    # Resolve-ADTestGroupMember in process, which the second group of tests covers. JobCount is
    # the number of jobs the file starts, exact for the same reason as LookupCount below: a job
    # whose body this file stopped finding would otherwise drop out while the other kept the
    # search count above zero.
    $script:JobFile = @(
        @{ Name = 'New-ADTestUser'; JobCount = 2 }
    )
    # LookupCount is the number of lookups of a user or group by display name the file holds. It is
    # exact on purpose: a lookup the reader below stops recognising would otherwise leave the
    # test passing with nothing to judge, and a new lookup has to be counted here to be added.
    $script:SeedFile = @(
        @{ Name = 'New-ADTestSecurityGroups'; LookupCount = 5 }
        @{ Name = 'Resolve-ADTestGroupMember'; LookupCount = 1 }
        @{ Name = 'New-ADTestUser'; LookupCount = 1 }
        @{ Name = 'New-ADTestDevice'; LookupCount = 1 }
        @{ Name = 'New-ADTestServiceAccount'; LookupCount = 1 }
        @{ Name = 'New-ADTestPasswordPolicy'; LookupCount = 1 }
        @{ Name = 'New-ADTestEdgeCase'; LookupCount = 0 }
        @{ Name = 'Request-ADTestNewRow'; LookupCount = 0 }
    )
}

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/CommandAst.ps1')

    # Each Start-Job call in a file, with the blocks it is given, on the call or in a splatted
    # table, and the splats whose table could not be found.
    $script:GetJob = {
        param([System.Management.Automation.Language.Ast]$Ast)

        foreach ($call in $Ast.FindAll({
                    param($node) $node -is [System.Management.Automation.Language.CommandAst]
                }, $true)) {
            if ($call.GetCommandName() -eq 'Start-Job') {
                Get-TestCommandScriptBlock -Command $call -Scope $Ast
            }
        }
    }

    $script:ParseSeedFile = {
        param([string]$Name)

        $providerPath = Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\AD'
        $path = @(Get-ChildItem -Path $providerPath -Filter "$Name.ps1" -Recurse)[0].FullName
        [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
    }

    # Every search inside a Start-Job script block, or with -WholeFile every search in the file:
    # the command, whether it is scoped, and why. -ParsedSource reads a parsed source in place of
    # a file.
    $script:GetJobSearch = {
        param([string]$Name, [switch]$WholeFile, [System.Management.Automation.Language.Ast]$ParsedSource)

        $ast = if ($null -ne $ParsedSource) { $ParsedSource } else { & $script:ParseSeedFile $Name }

        # A job's body is found wherever it was written, on the call or in a splatted table.
        $scopes = if ($WholeFile) { @($ast) } else {
            @(& $script:GetJob $ast | ForEach-Object { $_.Blocks })
        }

        foreach ($body in $scopes) {
            foreach ($call in $body.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -in 'Get-ADUser', 'Get-ADComputer', 'Get-ADGroup', 'Get-ADObject'
                    }, $true)) {
                $parameters = @($call.CommandElements |
                        Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
                        ForEach-Object { $_.ParameterName })
                # A splat with no table assigned before the call cannot be read, and a call that
                # cannot be read is reported rather than judged on the rest of its text. A step
                # reuses one name for several tables, so the table assigned last before the call
                # is the one that counts, with every other one a branch can leave there, which is
                # the rule Get-TestSplatTable applies. Each set of tables the call can get is
                # judged on its own: merged, one branch's SearchBase, or its check that an account
                # name is free, would speak for a search in another.
                $judged = @(foreach ($set in @(Get-TestSplatSet -Command $call -Scope $body)) {
                        $tables = @($set.Splats | ForEach-Object { $_.Table } | Where-Object { $_ })
                        $keys = @($parameters) + @($tables | ForEach-Object { $_.KeyValuePairs } |
                                ForEach-Object { $_.Item1.Extent.Text.Trim("'", '"') })
                        # The call as a reader has to take it in: its own text and what it splats.
                        $text = (@($call.Extent.Text) + @($tables | ForEach-Object { $_.Extent.Text })) -join ' '

                        # A sAMAccountName is unique across the whole domain, so the check that an
                        # account already exists before creating it has to search the domain, not
                        # the seed OU.
                        $uniquenessCheck = $text -match '-?Filter\s*=?\s*\(?\s*"SamAccountName -eq '
                        [PSCustomObject]@{
                            Text = $text
                            Unread = @($set.Splats | Where-Object { $null -eq $_.Table } |
                                    ForEach-Object { '@' + $_.Name })
                            Searches = -not $uniquenessCheck -and
                                ($keys -contains 'Filter' -or $keys -contains 'LDAPFilter')
                            Scoped = $keys -contains 'SearchBase'
                        }
                    })

                # One object per call, so LookupCount counts calls: it searches when any set does,
                # and is scoped when every set that searches is.
                [PSCustomObject]@{
                    Text = (@($judged | ForEach-Object { $_.Text }) -join ' | ')
                    Unread = (@($judged | ForEach-Object { $_.Unread } | Select-Object -Unique) -join ', ')
                    Searches = @($judged | Where-Object { $_.Searches }).Count -gt 0
                    Scoped = @($judged | Where-Object { $_.Searches -and -not $_.Scoped }).Count -eq 0
                }
            }
        }
    }
}

# Exception to TST-01: this suite tests every directory search in the AD seed step files together,
# so no one file name fits it.
Describe 'AD seed lookups inside background jobs' -Tag 'Unit', 'Contract' {

    It '<Name> starts <JobCount> jobs, every one with a body this file can read' -ForEach $script:JobFile {
        # A job whose body cannot be read would add nothing to the searches judged below, and
        # the test would pass on the jobs that remained.
        $jobs = @(& $script:GetJob (& $script:ParseSeedFile $Name))

        $jobs | Should-BeCollection -Count $JobCount
        $jobs | Should-All { $_.Blocks.Count -gt 0 -and $_.Unread.Count -eq 0 }
    }

    It '<Name> scopes every search it runs in a job to the seed OU' -ForEach $script:JobFile {
        $searches = @(& $script:GetJobSearch $Name | Where-Object -Property Searches)

        $searches.Count | Should-BeGreaterThan 0
        @($searches | Where-Object { -not $_.Scoped } | ForEach-Object Text) | Should-BeCollection -Count 0
    }

    It '<Name> splats no table into a directory read that this file cannot read' -ForEach $script:SeedFile {
        $unread = @(& $script:GetJobSearch $Name -WholeFile | Where-Object -Property Unread)

        @($unread | ForEach-Object { '{0} in: {1}' -f $_.Unread, $_.Text }) | Should-BeCollection -Count 0
    }

    It '<Name> scopes every lookup of a user or group by display name to the seed OU' -ForEach $script:SeedFile {
        $lookups = @(& $script:GetJobSearch $Name -WholeFile | Where-Object {
                $_.Searches -and $_.Text -match 'Get-AD(User|Group) ' -and $_.Text -match 'Name -eq|\$\w*Filter'
            })

        $lookups.Count | Should-Be $LookupCount
        @($lookups | Where-Object { -not $_.Scoped } | ForEach-Object Text) | Should-BeCollection -Count 0
    }

    It 'lets Request-ADTestNewRow search the domain for the names of its rows, and for nothing else' {
        # A name that is taken anywhere in the domain is not free, for a user or for a computer.
        $searches = @(& $script:GetJobSearch 'Request-ADTestNewRow' -WholeFile | Where-Object -Property Searches)

        $searches | Should-BeCollection -Count 2
        @($searches | ForEach-Object { ($_.Text -split ' ')[0] } | Sort-Object) |
            Should-BeCollection @('Get-ADComputer', 'Get-ADUser')
        $searches | Should-All { $_.Text.Contains('LDAPFilter = "(|$(-join $clauses))"') }
    }

    It 'counts a search splatted from a branch as scoped only when every branch scopes it: <Case>' -ForEach @(
        @{
            Case = 'the first branch without SearchBase'
            Source = @(
                'if ($byName) {'
                '    $query = @{ Filter = "Name -eq ''x''" }'
                '} else {'
                '    $query = @{ Filter = "Name -eq ''y''"; SearchBase = $SeedRoot }'
                '}'
                'Get-ADUser @query'
            )
            Scoped = $false
        }
        @{
            Case = 'SearchBase in both branches'
            Source = @(
                'if ($byName) {'
                '    $query = @{ Filter = "Name -eq ''x''"; SearchBase = $SeedRoot }'
                '} else {'
                '    $query = @{ Filter = "Name -eq ''y''"; SearchBase = $SeedRoot }'
                '}'
                'Get-ADUser @query'
            )
            Scoped = $true
        }
        @{
            Case = 'an unscoped search beside a check that an account name is free'
            Source = @(
                'if ($byName) {'
                '    $query = @{ Filter = "Name -eq ''x''" }'
                '} else {'
                '    $query = @{ Filter = "SamAccountName -eq ''x''" }'
                '}'
                'Get-ADUser @query'
            )
            Scoped = $false
        }
        @{
            Case = 'a scoped search beside a read by identity, which takes no SearchBase'
            Source = @(
                'if ($byIdentity) {'
                '    $query = @{ Identity = $dn }'
                '} else {'
                '    $query = @{ Filter = "Name -eq ''x''"; SearchBase = $SeedRoot }'
                '}'
                'Get-ADUser @query'
            )
            Scoped = $true
        }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput(
            ($Source -join "`n"), [ref]$null, [ref]$null)

        $searches = @(& $script:GetJobSearch -WholeFile -ParsedSource $ast)

        $searches | Should-BeCollection -Count 1
        $searches[0].Searches | Should-BeTrue
        $searches[0].Scoped | Should-Be $Scoped
    }

    It 'passes the seed root OU into the manager job' {
        $text = Get-Content -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\AD\Public\New-ADTestUser.ps1') -Raw
        $text | Should-MatchString 'param\([^)]*\$SeedRoot[,)]'
        $text | Should-MatchString '"OU=\$\(\$script:ADTestRootName\),\$\(\$domain\.DomainDN\)"'
    }

    It 'keeps a device owner found by identity only when it sits inside the seed OU' {
        # -Identity cannot be combined with -SearchBase, so the resolver checks the owner's
        # distinguished name instead. Without the check a device managed by a real account would
        # put that account in a seeded group. Resolve-ADTestGroupMember.Tests.ps1 runs the case;
        # this pins that the check is still in the source.
        $text = Get-Content -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers\AD\Private\Resolve-ADTestGroupMember.ps1') -Raw
        $text | Should-MatchString 'if \(\$owner -notlike "\*,\$SeedRoot"\) \{ continue \}'
    }
}
