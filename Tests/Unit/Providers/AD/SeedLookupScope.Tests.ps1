#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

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
    so the checks that an account name is free are the one kind of lookup allowed to search it.
#>

BeforeDiscovery {
    # The group step no longer runs anything in a job: its membership rules are data, read by
    # Resolve-ADTestGroupMember in process, which the second group of tests covers.
    $script:JobFile = @(
        @{ Name = 'New-ADTestUser' }
    )
    # LookupCount is the number of lookups of a user or group by display name the file holds. It is
    # exact on purpose: a lookup the reader below stops recognising would otherwise leave the
    # test passing with nothing to judge, and a new lookup has to be counted here to be added.
    $script:SeedFile = @(
        @{ Name = 'New-ADTestSecurityGroups'; LookupCount = 5 }
        @{ Name = 'Resolve-ADTestGroupMember'; LookupCount = 1 }
        @{ Name = 'New-ADTestUser'; LookupCount = 1 }
        @{ Name = 'New-ADTestDevice'; LookupCount = 2 }
        @{ Name = 'New-ADTestServiceAccount'; LookupCount = 1 }
        @{ Name = 'New-ADTestPasswordPolicy'; LookupCount = 1 }
        @{ Name = 'New-ADTestEdgeCase'; LookupCount = 1 }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent

    # Every search inside a Start-Job script block, or with -WholeFile every search in the file:
    # the command, whether it is scoped, and why.
    $script:GetJobSearch = {
        param([string]$Name, [switch]$WholeFile)

        $path = @(Get-ChildItem -Path (Join-Path $script:ModuleRoot 'Providers\AD') -Filter "$Name.ps1" -Recurse)[0].FullName
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)

        $scopes = if ($WholeFile) { @($ast) } else {
            @($ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -eq 'Start-Job'
                    }, $true) | ForEach-Object {
                    @($_.CommandElements |
                            Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] })[0]
                    })
        }

        foreach ($body in $scopes) {
            # Splat tables defined in the scope, in the order they are assigned. A step reuses one
            # name for several tables, so a call is judged by the table assigned last before it.
            $tables = @(foreach ($assignment in $body.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                            $node.Left -is [System.Management.Automation.Language.VariableExpressionAst]
                        }, $true)) {
                    $table = $assignment.Right.Find({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $true)
                    if (-not $table) { continue }
                    $keys = @($table.KeyValuePairs | ForEach-Object { $_.Item1.Extent.Text.Trim("'", '"') })
                    [PSCustomObject]@{
                        Name = $assignment.Left.VariablePath.UserPath
                        End = $assignment.Extent.EndOffset
                        SearchBase = $keys -contains 'SearchBase'
                        Filter = $keys -contains 'Filter' -or $keys -contains 'LDAPFilter'
                        Text = $table.Extent.Text
                    }
                })

            foreach ($call in $body.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -in 'Get-ADUser', 'Get-ADComputer', 'Get-ADGroup', 'Get-ADObject'
                    }, $true)) {
                $parameters = @($call.CommandElements |
                        Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
                        ForEach-Object { $_.ParameterName })
                # A splat with no table assigned before the call cannot be read, and a call that
                # cannot be read is reported rather than judged on the rest of its text.
                $unread = [System.Collections.Generic.List[string]]::new()
                $splats = @(foreach ($element in $call.CommandElements) {
                        if ($element -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
                        if (-not $element.Splatted) { continue }
                        $table = $tables |
                            Where-Object { $_.Name -eq $element.VariablePath.UserPath -and $_.End -le $call.Extent.StartOffset } |
                            Sort-Object -Property End | Select-Object -Last 1
                        if ($table) { $table } else { $unread.Add('@' + $element.VariablePath.UserPath) }
                    })

                # The call as a reader has to take it in: its own text and the tables it splats.
                $text = (@($call.Extent.Text) + @($splats | ForEach-Object { $_.Text })) -join ' '

                # A sAMAccountName is unique across the whole domain, so the check that an account
                # already exists before creating it has to search the domain, not the seed OU.
                $uniquenessCheck = $text -match '-?Filter\s*=?\s*\(?\s*"SamAccountName -eq '

                [PSCustomObject]@{
                    Text = $text
                    Unread = ($unread -join ', ')
                    Searches = (-not $uniquenessCheck) -and ($parameters -contains 'Filter' -or $parameters -contains 'LDAPFilter' -or
                        @($splats | Where-Object { $_.Filter }).Count -gt 0)
                    Scoped = ($parameters -contains 'SearchBase' -or @($splats | Where-Object { $_.SearchBase }).Count -gt 0)
                }
            }
        }
    }
}

# Exception to TST-01: this suite tests every directory search in the AD seed step files together,
# so no one file name fits it.
Describe 'AD seed lookups inside background jobs' -Tag 'Unit', 'Contract' {

    It '<Name> scopes every search it runs in a job to the seed OU' -ForEach $script:JobFile {
        $searches = @(& $script:GetJobSearch $Name | Where-Object Searches)

        $searches.Count | Should-BeGreaterThan 0
        @($searches | Where-Object { -not $_.Scoped } | ForEach-Object Text) | Should-BeCollection -Count 0
    }

    It '<Name> splats no table into a directory read that this file cannot find' -ForEach $script:SeedFile {
        $unread = @(& $script:GetJobSearch $Name -WholeFile | Where-Object Unread)

        @($unread | ForEach-Object { '{0} in: {1}' -f $_.Unread, $_.Text }) | Should-BeCollection -Count 0
    }

    It '<Name> scopes every lookup of a user or group by display name to the seed OU' -ForEach $script:SeedFile {
        $lookups = @(& $script:GetJobSearch $Name -WholeFile | Where-Object {
                $_.Searches -and $_.Text -match 'Get-AD(User|Group) ' -and $_.Text -match 'Name -eq|\$\w*Filter'
            })

        $lookups.Count | Should-Be $LookupCount
        @($lookups | Where-Object { -not $_.Scoped } | ForEach-Object Text) | Should-BeCollection -Count 0
    }

    It 'passes the seed root OU into the manager job' {
        $text = Get-Content -LiteralPath (Join-Path $script:ModuleRoot 'Providers\AD\Public\New-ADTestUser.ps1') -Raw
        $text | Should-MatchString 'param\([^)]*\$SeedRoot\)'
        $text | Should-MatchString '"OU=\$\(\$script:ADTestRootName\),\$\(\$domain\.DomainDN\)"'
    }

    It 'keeps a device owner found by identity only when it sits inside the seed OU' {
        # -Identity cannot be combined with -SearchBase, so the resolver checks the owner's
        # distinguished name instead. Without the check a device managed by a real account would
        # put that account in a seeded group. Resolve-ADTestGroupMember.Tests.ps1 runs the case;
        # this pins that the check is still in the source.
        $text = Get-Content -LiteralPath (Join-Path $script:ModuleRoot 'Providers\AD\Private\Resolve-ADTestGroupMember.ps1') -Raw
        $text | Should-MatchString 'if \(\$owner -notlike "\*,\$SeedRoot"\) \{ continue \}'
    }
}
