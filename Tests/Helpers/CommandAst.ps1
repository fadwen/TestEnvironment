function Get-TestEnclosingScriptBlock {
    <#
    .SYNOPSIS
    Gets the script block a piece of source belongs to.

    .DESCRIPTION
    Walks up from a node of a parsed source to the nearest ScriptBlockAst that holds it: the body
    of the function, the script block or the file it is written in. Two nodes with the same
    enclosing script block share a variable scope when the source runs; a node in a nested
    script block does not share its scope with the code around it.

    .PARAMETER Ast
    The node whose script block is wanted.

    .EXAMPLE
    Get-TestEnclosingScriptBlock -Ast $assignment

    Gets the body of the function, script block or file the assignment is written in.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.Language.ScriptBlockAst.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.Language.ScriptBlockAst])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $node = $Ast.Parent
    while ($null -ne $node -and $node -isnot [System.Management.Automation.Language.ScriptBlockAst]) {
        $node = $node.Parent
    }
    $node
}

function Get-TestInlineBlockKind {
    <#
    .SYNOPSIS
    Says whether a script block runs in its caller's scope, and how often.

    .DESCRIPTION
    Most nested script blocks get a scope of their own when they run: a function body, a job or
    worker body, a block run with &. A few run in their caller's scope, so a variable they assign
    is the caller's variable: the block given to ForEach-Object or Where-Object (and their
    aliases %, foreach, ? and where), to the ForEach() and Where() methods, and a block
    dot-sourced with ". { }". Measured on PowerShell 7.6 and Windows PowerShell 5.1.

    EachItem is returned for the blocks that run once for each input item, which may be any
    number of times, none included; Once for a dot-sourced block; and an empty string for a block
    with a scope of its own.

    .PARAMETER Block
    The ScriptBlockAst to judge.

    .EXAMPLE
    Get-TestInlineBlockKind -Block $scriptBlock

    Returns EachItem for the body of 1..3 | ForEach-Object { ... }.

    .INPUTS
    None.

    .OUTPUTS
    System.String. EachItem, Once, or an empty string.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Block
    )

    $expression = $Block.Parent
    if ($expression -isnot [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
        return ''
    }

    $holder = $expression.Parent
    if ($holder -is [System.Management.Automation.Language.CommandAst]) {
        $isDotSourced = $holder.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and
            $holder.CommandElements[0] -eq $expression
        if ($isDotSourced) {
            return 'Once'
        }
        $perItem = @('ForEach-Object', '%', 'foreach', 'Where-Object', '?', 'where')
        if ($perItem -contains $holder.GetCommandName()) {
            return 'EachItem'
        }
    } elseif ($holder -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
        $holder.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
        @('ForEach', 'Where', 'PSForEach', 'PSWhere') -contains $holder.Member.Value) {
        return 'EachItem'
    }
    ''
}


function Get-TestVariableScope {
    <#
    .SYNOPSIS
    Gets the script block whose scope a variable assigned at a node lives in.

    .DESCRIPTION
    Walks up from the node to the nearest enclosing script block, and on past every block that
    runs in its caller's scope, as Get-TestInlineBlockKind judges it. A variable assigned inside
    1 | ForEach-Object { ... } is the variable of the code around the pipeline, so its scope is
    the block that code is written in.

    .PARAMETER Ast
    The node whose variable scope is wanted.

    .EXAMPLE
    Get-TestVariableScope -Ast $assignment

    Gets the function body, job body or file an assignment's variable lives in.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.Language.ScriptBlockAst.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.Language.ScriptBlockAst])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $block = Get-TestEnclosingScriptBlock -Ast $Ast
    while ($null -ne $block -and (Get-TestInlineBlockKind -Block $block)) {
        $block = Get-TestEnclosingScriptBlock -Ast $block
    }
    $block
}


function Get-TestSplatTable {
    <#
    .SYNOPSIS
    Finds the hashtable each splatted variable of a command call was assigned.

    .DESCRIPTION
    A suite that reads the module's source to judge a command call sees only the call's own
    elements. A parameter passed through a splatted table is not among them, so a suite that
    looks only at the call misses it and passes with nothing to judge.

    For each splatted variable on the call, this finds every hashtable the call can splat. That is
    the last assignment to the variable that ends before the call starts, among the assignments
    the call can see, and, when that assignment sits in a branch of an if, a switch or a try that
    does not hold the call, the last assignment in each other branch as well. A branch with none,
    and an if with no else or a switch with no default, let the value from before the statement
    through, so the last assignment before the statement is found too, and so on outwards. The
    branches of a try are its body and its catch blocks; a finally always runs, so it is not one.
    The body can stop anywhere, so where a catch that assigns nothing goes on to the call, or the
    call is in a catch or the finally, every assignment in the body is found, and the one before
    the statement. A branch that ends in a throw, a return, an exit, a continue or a break that
    skips the call, or $PSCmdlet.ThrowTerminatingError(), never goes on to the call and lets
    nothing through. An assignment in a branch that cannot have run before the call is never the
    one before it. An assignment is visible when it is written in the script block the call is in
    or in one that encloses it; one in a sibling function, or inside a nested script block such as
    another job's body, sets a variable the call never sees. A step reuses one name for several
    tables, which is why the last one before the call is the one that counts.

    The table is read only when that last assignment gives the variable one hashtable literal, as
    in $t = @{ ... } or $t = [ordered]@{ ... }, and nothing changes it before the call. A table
    built from another, such as $t = $base + @{ ... } or $t = $base.Clone(), holds keys no literal
    shows, and so does one changed after its literal by $t.Key = ..., $t['Key'] = ..., or a call
    of its Add, Remove, Clear, Insert or RemoveAt method.

    A variable lives in the scope of the script block its assignment is written in, which for a
    block given to ForEach-Object, Where-Object, ForEach() or Where(), or dot-sourced, is the scope
    around it (Get-TestVariableScope). An assignment written in a loop or a per-item block that does
    not also hold the call may run no times, and the table is not read. A change anywhere in the
    variable's scope counts, in a nested block too, unless that block has a scope of its own and
    assigns the name itself first, as a sibling function does, or the change is in another branch
    of an if or a switch, or another catch, than the assignment; so does a second assignment to
    the name in that scope that is not itself one of the tables found. A change counts when it can
    run between the assignment and the call: written between them, unless it is in another branch
    of an if, or another catch, than the call; written anywhere inside a loop or per-item block
    that holds the call and the change but not the assignment, so it runs before the next call; or
    written anywhere after the assignment when the call is in a function defined in that scope,
    which may run at any later time. A switch counts as a loop here, because it runs once for each
    item it is given.

    What a reader of the source cannot see is not looked for: the same table changed through
    another variable, as in $u = $t; $u.Key = 1, or by a function it is passed to; and a switch
    whose input is empty, which runs no clause, its default included.

    One object is emitted for each table found, so a variable given a table in each branch of an
    if is emitted once for each. When any of them cannot be read this way, or the variable has no
    assignment at all on a path to the call, one more is emitted for the variable with an empty
    Table, so the caller can report a call it cannot read instead of judging it by keys that are
    not all there.

    .PARAMETER Command
    The command call whose splatted variables are resolved.

    .PARAMETER Scope
    The part of the source the tables are looked for in: the whole file, or the body of the job
    the call runs in.

    .EXAMPLE
    Get-TestSplatTable -Command $call -Scope $fileAst

    Emits one object for each splatted variable on the call, with the hashtable it was given.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.SplatTable, one for each table a splatted variable can hold at the call.
    Name is the variable name without the @, and Table is the HashtableAst, or $null in the one
    object that stands for every table of the variable that cannot be read.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.SplatTable')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$Command,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Scope
    )

    # The script blocks whose variables the call can see: its own and every one around it.
    $visible = [System.Collections.Generic.HashSet[object]]::new()
    $node = Get-TestVariableScope -Ast $Command
    while ($null -ne $node) {
        $null = $visible.Add($node)
        $node = Get-TestVariableScope -Ast $node
    }

    $assignments = @($Scope.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left -is [System.Management.Automation.Language.VariableExpressionAst]
            }, $true))

    # What changes a table in place: an assignment to one of its keys, and its mutating methods.
    $changes = @($Scope.FindAll({
                param($node)
                $target = $null
                if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                    if ($node.Left -is [System.Management.Automation.Language.MemberExpressionAst]) {
                        $target = $node.Left.Expression
                    } elseif ($node.Left -is [System.Management.Automation.Language.IndexExpressionAst]) {
                        $target = $node.Left.Target
                    }
                } elseif ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                    $node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                    @('Add', 'Remove', 'Clear', 'Insert', 'RemoveAt') -contains $node.Member.Value) {
                    $target = $node.Expression
                }
                $target -is [System.Management.Automation.Language.VariableExpressionAst]
            }, $true))

    $contains = {
        param($outer, $inner)
        $inner.Extent.StartOffset -ge $outer.Extent.StartOffset -and
            $inner.Extent.EndOffset -le $outer.Extent.EndOffset
    }

    # The if, switch or try statement a block is a branch of, or nothing. A finally always runs,
    # so it is no branch.
    $branchStatement = {
        param($block)
        if ($block -isnot [System.Management.Automation.Language.StatementBlockAst]) {
            return $null
        }
        $parent = $block.Parent
        if ($parent -is [System.Management.Automation.Language.CatchClauseAst]) {
            return $parent.Parent
        }
        $isStatement = $parent -is [System.Management.Automation.Language.IfStatementAst] -or
            $parent -is [System.Management.Automation.Language.SwitchStatementAst] -or
            ($parent -is [System.Management.Automation.Language.TryStatementAst] -and $block -eq $parent.Body)
        if ($isStatement) {
            return $parent
        }
        $null
    }

    # The branch blocks of such a statement.
    $branchesOf = {
        param($statement)
        if ($statement -is [System.Management.Automation.Language.TryStatementAst]) {
            $statement.Body
            foreach ($clause in $statement.CatchClauses) { $clause.Body }
            return
        }
        foreach ($clause in $statement.Clauses) { $clause.Item2 }
        if ($statement -is [System.Management.Automation.Language.IfStatementAst]) {
            if ($null -ne $statement.ElseClause) { $statement.ElseClause }
        } elseif ($null -ne $statement.Default) {
            $statement.Default
        }
    }

    # Whether a branch ends by leaving the code the call is in, so it never goes on to the call.
    $isLeaving = {
        param($branch)
        $final = @($branch.Statements) | Select-Object -Last 1
        if ($null -eq $final) {
            return $false
        }
        # A finally that holds the call runs however the code inside its try is left.
        $around = $branch.Parent
        while ($null -ne $around) {
            $isHeld = $around -is [System.Management.Automation.Language.TryStatementAst] -and
                $null -ne $around.Finally -and (& $contains $around.Finally $Command)
            if ($isHeld) {
                return $false
            }
            $around = $around.Parent
        }
        if ($final -is [System.Management.Automation.Language.ThrowStatementAst] -or
            $final -is [System.Management.Automation.Language.ExitStatementAst]) {
            return $true
        }
        if ($final -is [System.Management.Automation.Language.ReturnStatementAst]) {
            # A return in a block that does not hold the call ends that block only.
            return (& $contains (Get-TestEnclosingScriptBlock -Ast $final) $Command)
        }
        if ($final -is [System.Management.Automation.Language.ContinueStatementAst] -or
            $final -is [System.Management.Automation.Language.BreakStatementAst]) {
            # It skips the rest of the nearest loop or switch, and the call only when that holds it.
            # A label can name one further out, and is not followed.
            $around = $final.Parent
            while ($null -ne $around -and
                $around -isnot [System.Management.Automation.Language.LoopStatementAst] -and
                $around -isnot [System.Management.Automation.Language.SwitchStatementAst] -and
                $around -isnot [System.Management.Automation.Language.ScriptBlockAst]) {
                $around = $around.Parent
            }
            return ($null -eq $final.Label -and
                $around -isnot [System.Management.Automation.Language.ScriptBlockAst] -and
                (& $contains $around $Command))
        }
        $final.Extent.Text -match '^\$PSCmdlet\.ThrowTerminatingError\('
    }

    # Whether one node sits in a branch that the other is outside of, while the statement holds
    # them both, so that the two do not both run. Two branches of an if never do, nor do two catch
    # blocks; the body of a try and its catch can. Two clauses of a switch can as well, when one
    # value matches both or the switch is given several items. They still count as apart here,
    # because a clause that assigns nothing lets the table from before the switch through, and a
    # change in that clause then spoils the one from before. NeverBoth leaves the switch out, for
    # a question that has no such second answer.
    $isExclusive = {
        param($node, $other, $neverBoth)
        $walk = $node.Parent
        while ($null -ne $walk) {
            $statement = & $branchStatement $walk
            $isApart = $null -ne $statement -and (& $contains $statement $other) -and
                -not (& $contains $walk $other)
            if ($isApart -and $statement -is [System.Management.Automation.Language.TryStatementAst]) {
                $isApart = $walk -ne $statement.Body -and
                    @($statement.CatchClauses | Where-Object { & $contains $_ $other }).Count -gt 0
            } elseif ($isApart -and $neverBoth) {
                $isApart = $statement -is [System.Management.Automation.Language.IfStatementAst]
            }
            if ($isApart) {
                return $true
            }
            $walk = $walk.Parent
        }
        $false
    }

    foreach ($element in $Command.CommandElements) {
        $isSplat = $element -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $element.Splatted
        if (-not $isSplat) {
            continue
        }

        $name = $element.VariablePath.UserPath

        # The last visible assignment to the name that ends before a node starts, leaving out one
        # in a branch the node is not in, and, when Within is given, one outside that block.
        $lastBefore = {
            param($Before, $Within)
            $found = $null
            foreach ($assignment in $assignments) {
                $end = $assignment.Extent.EndOffset
                if ($assignment.Left.VariablePath.UserPath -ne $name -or $end -gt $Before.Extent.StartOffset) {
                    continue
                }
                if ($null -ne $found -and $end -le $found.Extent.EndOffset) {
                    continue
                }
                if ($null -ne $Within -and -not (& $contains $Within $assignment)) {
                    continue
                }
                if ($null -eq $Within -and (& $isExclusive $assignment $Before)) {
                    continue
                }
                if ($visible.Contains((Get-TestVariableScope -Ast $assignment))) {
                    $found = $assignment
                }
            }
            $found
        }

        # Every assignment whose table can reach the call: the last one before it, and for each
        # if, switch or try that assignment is in a branch of, without holding the call, the last
        # one in every other branch, and the one before the statement when a path skips them all.
        $reaching = [System.Collections.Generic.List[object]]::new()
        $isMissing = $false
        $pending = [System.Collections.Generic.Queue[object]]::new()
        $first = & $lastBefore $Command $null
        if ($null -eq $first) {
            $isMissing = $true
        } else {
            $pending.Enqueue($first)
        }
        while ($pending.Count -gt 0) {
            $candidate = $pending.Dequeue()
            if ($reaching.Contains($candidate)) {
                continue
            }
            $reaching.Add($candidate)
            $walk = $candidate.Parent
            while ($null -ne $walk) {
                $statement = & $branchStatement $walk
                $isTry = $statement -is [System.Management.Automation.Language.TryStatementAst]
                $holdsCall = $null -ne $statement -and (& $contains $statement $Command)
                # The call is in a catch or the finally, so it runs after a body that may have
                # stopped anywhere, and a finally runs after a branch that leaves as well.
                $isInside = $isTry -and $holdsCall -and -not (& $contains $walk $Command)
                if ($null -ne $statement -and ($isInside -or -not $holdsCall)) {
                    $isCutShort = $isInside
                    $skipped = $isInside
                    if ($statement -is [System.Management.Automation.Language.IfStatementAst]) {
                        $skipped = $null -eq $statement.ElseClause
                    } elseif ($statement -is [System.Management.Automation.Language.SwitchStatementAst]) {
                        $skipped = $null -eq $statement.Default
                    }
                    foreach ($branch in @(& $branchesOf $statement)) {
                        if ($branch -eq $walk -or (-not $isInside -and (& $isLeaving $branch))) {
                            continue
                        }
                        $inBranch = & $lastBefore $Command $branch
                        if ($null -eq $inBranch) {
                            $skipped = $true
                            if ($isTry -and $branch -ne $statement.Body) {
                                $isCutShort = $true
                            }
                        } elseif (-not (& $isExclusive $inBranch $Command)) {
                            $pending.Enqueue($inBranch)
                        }
                    }
                    if ($isCutShort) {
                        foreach ($assignment in $assignments) {
                            if ($assignment.Left.VariablePath.UserPath -eq $name -and
                                (& $contains $statement.Body $assignment) -and
                                $visible.Contains((Get-TestVariableScope -Ast $assignment))) {
                                $pending.Enqueue($assignment)
                            }
                        }
                    }
                    if ($skipped) {
                        $before = & $lastBefore $statement $null
                        if ($null -eq $before) {
                            $isMissing = $true
                        } else {
                            $pending.Enqueue($before)
                        }
                    }
                }
                $walk = $walk.Parent
            }
        }

        $tables = [System.Collections.Generic.List[object]]::new()
        $isUnread = $isMissing
        foreach ($last in $reaching) {
            # Only = with one hashtable literal, bare or cast, gives a table whose keys are all shown.
            $table = $null
            $isPlain = $null -ne $last -and
                $last.Operator -eq [System.Management.Automation.Language.TokenKind]::Equals -and
                $last.Right -is [System.Management.Automation.Language.CommandExpressionAst]
            if ($isPlain) {
                $expression = $last.Right.Expression
                if ($expression -is [System.Management.Automation.Language.ConvertExpressionAst]) {
                    $expression = $expression.Child
                }
                if ($expression -is [System.Management.Automation.Language.HashtableAst]) {
                    $table = $expression
                }
            }

            if ($null -ne $table) {
                # The block the variable lives in. Between it and the call: whether the call is in a
                # function, which may run any time after the assignment, and the loops that run the
                # call again after a change written below it.
                $region = Get-TestVariableScope -Ast $last
                $callInFunction = $false
                $loops = [System.Collections.Generic.List[object]]::new()
                $node = $Command.Parent
                while ($null -ne $node -and $node -ne $region) {
                    if ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                        $callInFunction = $true
                    }
                    $isLoop = $node -is [System.Management.Automation.Language.LoopStatementAst] -or
                        $node -is [System.Management.Automation.Language.SwitchStatementAst] -or (
                        $node -is [System.Management.Automation.Language.ScriptBlockAst] -and
                        (Get-TestInlineBlockKind -Block $node) -eq 'EachItem')
                    if ($isLoop -and -not (& $contains $node $last)) {
                        $loops.Add($node)
                    }
                    $node = $node.Parent
                }

                # A loop or a per-item block that holds the assignment and not the call may run no
                # times, and then the call splats whatever the variable held before, which is not
                # among the tables found. A branch of an if, a switch or a try is not judged here:
                # the tables of the other branches, and the one from before, were found above.
                $node = $last.Parent
                while ($null -ne $node -and $node -ne $region -and $null -ne $table) {
                    $isConditional = $node -is [System.Management.Automation.Language.LoopStatementAst] -or (
                            $node -is [System.Management.Automation.Language.ScriptBlockAst] -and
                            (Get-TestInlineBlockKind -Block $node) -eq 'EachItem')
                    if ($isConditional -and -not (& $contains $node $Command)) {
                        $table = $null
                    }
                    $node = $node.Parent
                }

                # A second assignment to the name in the same scope replaces the table as a change
                # does, unless it is one of the tables found, which is judged on its own. One in a
                # nested block with a scope of its own sets that block's variable.
                $sameScopeAssignments = @($assignments | Where-Object {
                        -not $reaching.Contains($_) -and $_.Left.VariablePath.UserPath -eq $name -and
                        (Get-TestVariableScope -Ast $_) -eq $region
                    })

                foreach ($change in @(@($changes) + $sameScopeAssignments)) {
                    if ($null -eq $table) {
                        break
                    }
                    $target = if ($change -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                        if ($change.Left -is [System.Management.Automation.Language.MemberExpressionAst]) {
                            $change.Left.Expression
                        } elseif ($change.Left -is [System.Management.Automation.Language.IndexExpressionAst]) {
                            $change.Left.Target
                        } else {
                            $change.Left
                        }
                    } else {
                        $change.Expression
                    }
                    if ($target.VariablePath.UserPath -ne $name -or -not (& $contains $region $change)) {
                        continue
                    }
                    # A change in another branch than the assignment never runs after it on one pass.
                    if (& $isExclusive $change $last) {
                        continue
                    }

                    # A nested block with a scope of its own that assigns the name before this change
                    # has a table of its own.
                    $isShadowed = $false
                    $block = Get-TestVariableScope -Ast $change
                    while ($null -ne $block -and $block -ne $region -and -not $isShadowed) {
                        foreach ($assignment in $assignments) {
                            if ($assignment.Left.VariablePath.UserPath -eq $name -and
                                $assignment.Extent.EndOffset -le $change.Extent.StartOffset -and
                                (Get-TestVariableScope -Ast $assignment) -eq $block) {
                                $isShadowed = $true
                                break
                            }
                        }
                        $block = Get-TestVariableScope -Ast $block
                    }
                    if ($isShadowed) {
                        continue
                    }

                    $isAfterAssignment = $change.Extent.StartOffset -ge $last.Extent.EndOffset
                    $isBeforeCall = $change.Extent.EndOffset -le $Command.Extent.StartOffset
                    $isRepeated = @($loops | Where-Object { & $contains $_ $change }).Count -gt 0
                    # Written above the call, but in a branch that rules the call out.
                    if ($isBeforeCall -and (& $isExclusive $change $Command $true)) {
                        $isBeforeCall = $false
                    }
                    if ($isAfterAssignment -and ($isBeforeCall -or $callInFunction -or $isRepeated)) {
                        $table = $null
                        break
                    }
                }
            }

            if ($null -eq $table) {
                $isUnread = $true
            } else {
                $tables.Add($table)
            }
        }

        if ($isUnread) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.SplatTable'
                Name = $name
                Table = $null
            }
        }
        foreach ($table in $tables) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.SplatTable'
                Name = $name
                Table = $table
            }
        }
    }
}


function Get-TestSplatSet {
    <#
    .SYNOPSIS
    Lists the sets of splatted tables one command call can be given.

    .DESCRIPTION
    A splatted variable can hold a different table in each branch of an if, a switch or a try, so
    one written call is several calls to judge. Merging the tables would judge a call by keys it
    never gets together. This emits one set for each combination of the tables
    Get-TestSplatTable finds, with one entry for each splatted variable, and one empty set for a
    call that splats nothing.

    Two variables assigned in the same branches are combined freely, so a set can hold a pair of
    tables that never meet. A caller that judges every set then judges more than can happen,
    never less.

    .PARAMETER Command
    The command call whose splatted variables are resolved.

    .PARAMETER Scope
    The part of the source the tables are looked for in, as for Get-TestSplatTable.

    .EXAMPLE
    Get-TestSplatSet -Command $call -Scope $fileAst

    Emits one set for each way the branches before the call can fill its splatted variables.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.SplatSet. Splats holds the TestEnvironment.Tests.SplatTable objects of
    the set, one for each splatted variable.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.SplatSet')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$Command,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Scope
    )

    $sets = @([PSCustomObject]@{ PSTypeName = 'TestEnvironment.Tests.SplatSet'; Splats = @() })
    foreach ($group in @(Get-TestSplatTable -Command $Command -Scope $Scope | Group-Object -Property Name)) {
        $sets = @(
            foreach ($set in $sets) {
                foreach ($splat in $group.Group) {
                    [PSCustomObject]@{
                        PSTypeName = 'TestEnvironment.Tests.SplatSet'
                        Splats = @($set.Splats) + $splat
                    }
                }
            }
        )
    }
    $sets
}


function Get-TestCommandScriptBlock {
    <#
    .SYNOPSIS
    Finds the script blocks a command call is given and the splats it cannot read.

    .DESCRIPTION
    Collects every script block written on the call itself, whatever parameter it is bound to,
    and every script block value of every table splatted into the call, whatever its key, as
    Get-TestSplatTable resolves them. A job runs its InitializationScript as well as its
    ScriptBlock, so every block is one to judge.

    A splatted variable whose table cannot be read, because it was not found or holds keys no
    literal shows, is listed in Unread. The call may be getting
    a block from it that nobody has read, so a caller should fail on an unread splat as it fails
    on a call that yields no block at all, rather than pass on the blocks it did find.

    .PARAMETER Command
    The command call, such as Start-Job or Invoke-TestParallel.

    .PARAMETER Scope
    The part of the source the splatted tables are looked for in, usually the whole file.

    .EXAMPLE
    Get-TestCommandScriptBlock -Command $call -Scope $fileAst

    Gets the script blocks the call runs, wherever they were written, and the splats it could not
    read.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.CommandScriptBlock. Blocks holds the ScriptBlockExpressionAst nodes, and
    Unread the names of the splatted variables whose table cannot be read.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.CommandScriptBlock')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$Command,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Scope
    )

    $blocks = [System.Collections.Generic.List[object]]::new()
    $unread = [System.Collections.Generic.List[string]]::new()

    foreach ($element in $Command.CommandElements) {
        if ($element -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
            $blocks.Add($element)
        }
    }

    foreach ($splat in @(Get-TestSplatTable -Command $Command -Scope $Scope)) {
        if ($null -eq $splat.Table) {
            if (-not $unread.Contains($splat.Name)) {
                $unread.Add($splat.Name)
            }
            continue
        }
        foreach ($pair in $splat.Table.KeyValuePairs) {
            # Not searched inside a block, so a block nested in another is judged as part of it.
            foreach ($block in $pair.Item2.FindAll({
                        param($node) $node -is [System.Management.Automation.Language.ScriptBlockExpressionAst]
                    }, $false)) {
                $blocks.Add($block)
            }
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Tests.CommandScriptBlock'
        Blocks = $blocks.ToArray()
        Unread = $unread.ToArray()
    }
}


function Get-TestStubbedMock {
    <#
    .SYNOPSIS
    Lists the stubbed commands that a test file mocks.

    .DESCRIPTION
    Pester cannot mock a command that does not exist, so a test file that mocks a command from
    Tests/Stubs has to add the stub path itself. This reads the Mock calls in a parsed test file
    and emits the name of each mocked command that is one of the stubbed ones.

    The name is read from -CommandName or from the first positional argument. When it is a
    literal, that is the mocked command. When it is not, as in a loop that mocks each name of a
    list through a variable, what is mocked cannot be read from the call, so every string
    constant in the file that is a stubbed name counts as mocked.

    .PARAMETER Ast
    The parsed test file.

    .PARAMETER StubbedName
    The names of the commands the stub modules define.

    .EXAMPLE
    Get-TestStubbedMock -Ast $fileAst -StubbedName 'Get-ADUser', 'Set-Secret'

    Lists which of the two commands the file mocks.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The name of each stubbed command the file mocks, once, sorted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,

        [Parameter(Mandatory)]
        [string[]]$StubbedName
    )

    $mocks = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Mock'
        }, $true)

    $nameUnknown = $false
    $names = @(
        foreach ($mock in $mocks) {
            # The command name is the value of -CommandName, or the first argument that is not
            # the value of another parameter. Verifiable is the one switch Mock has.
            $nameElement = $null
            $elements = @($mock.CommandElements)
            for ($index = 1; $index -lt $elements.Count; $index++) {
                $element = $elements[$index]
                if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                    $isName = 'CommandName' -like "$($element.ParameterName)*"
                    if ($isName -and $null -ne $element.Argument) {
                        $nameElement = $element.Argument
                        break
                    }
                    if ($isName -and $index + 1 -lt $elements.Count) {
                        $nameElement = $elements[$index + 1]
                        break
                    }
                    if ($null -eq $element.Argument -and 'Verifiable' -notlike "$($element.ParameterName)*") {
                        $index++
                    }
                    continue
                }

                $nameElement = $element
                break
            }

            if ($nameElement -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $nameElement.Value
            } else {
                $nameUnknown = $true
            }
        }

        if ($nameUnknown) {
            $constants = $Ast.FindAll({
                    param($node) $node -is [System.Management.Automation.Language.StringConstantExpressionAst]
                }, $true)
            foreach ($constant in $constants) {
                $constant.Value
            }
        }
    )

    $names | Where-Object { $StubbedName -contains $_ } | Sort-Object -Unique
}


function Test-TestStubPathLoaded {
    <#
    .SYNOPSIS
    Tests whether a test file dot-sources the stub path script before its tests run.

    .DESCRIPTION
    A test file adds the stubs by dot-sourcing Tests/Stubs/Add-ADTestStubPath.ps1. This is true
    when the parsed file holds that dot-source inside a BeforeAll block that is not nested in a
    Describe or a Context, which is the one place that runs before every mock in the file.

    A string that only names the script is not a dot-source and does not count. The path may be
    a literal, an expandable string or a Join-Path call: the text of the dot-source statement
    has to name the script.

    .PARAMETER Ast
    The parsed test file.

    .EXAMPLE
    Test-TestStubPathLoaded -Ast $fileAst

    Returns True when the file's top-level BeforeAll dot-sources Add-ADTestStubPath.ps1.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $dotSources = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and
            $node.Extent.Text -like '*Add-ADTestStubPath.ps1*'
        }, $true)

    foreach ($dotSource in $dotSources) {
        $blocks = @(
            for ($parent = $dotSource.Parent; $null -ne $parent; $parent = $parent.Parent) {
                if ($parent -is [System.Management.Automation.Language.CommandAst]) {
                    $parent.GetCommandName()
                }
            }
        )
        if ($blocks -contains 'BeforeAll' -and $blocks -notcontains 'Describe' -and $blocks -notcontains 'Context') {
            return $true
        }
    }

    $false
}


function Get-TestPathArgument {
    <#
    .SYNOPSIS
    Finds paths given to -Path, which reads wildcards, where -LiteralPath fits.

    .DESCRIPTION
    STY-32 asks for -LiteralPath whenever a path names one item, because -Path reads [, ], * and
    ? as wildcard characters, so a file named report[1].txt is not found and a folder name with
    brackets matches the wrong item, with no error either way.

    This reads every call in the source of an in-box cmdlet that has both parameters, from the
    Management, Utility and Security modules, and emits each value it is given for -Path: written
    with the parameter name, bound by position, or as a Path key of a table splatted into the call,
    as Get-TestSplatTable resolves it. Out-File and Tee-Object name the same parameter -FilePath,
    and it is read the same way. A splat whose table cannot be read is emitted too, because
    the path it may carry has not been read. Split-Path is left out: without -Resolve it works on
    the string alone, and its -LiteralPath cannot be combined with -Parent or -Leaf.

    A path that is piped to the command as a string, as in $path | Get-Content, binds to -Path as
    well and is not found: the type of what a pipeline carries cannot be read from the source.

    A value is not emitted when it is a wildcard pattern written out whole: a string in it holds
    * or ? and no variable is read in it. A pattern built on a variable folder, such as
    "$root\*.ps1", is emitted, because the folder's own [ or ] are read as wildcards too; list
    the folder with -LiteralPath and match the names with -Filter instead.

    A path on the AD: drive is not emitted either. The ActiveDirectory provider takes no
    -LiteralPath: Get-Acl -LiteralPath on a distinguished name there fails with "Cannot find
    path '//RootDSE/...'" where -Path reads the same object.

    .PARAMETER Ast
    The parsed source to read, usually a whole file.

    .EXAMPLE
    Get-TestPathArgument -Ast $fileAst

    Lists the -Path values in the file that name one item or build a pattern on a variable path.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.PathArgument. Line is the line of the call, Command the cmdlet,
    Parameter the name of its wildcard-reading parameter, Path or FilePath, and Argument the text
    of the value, or of the splat that could not be read.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.PathArgument')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $inBox = 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Security'
    $judged = @{}
    $calls = $Ast.FindAll({
            param($node) $node -is [System.Management.Automation.Language.CommandAst]
        }, $true)
    foreach ($call in $calls) {
        $name = $call.GetCommandName()
        if (-not $name) {
            continue
        }
        if (-not $judged.ContainsKey($name)) {
            $command = Get-Command -Name $name -CommandType Cmdlet -ErrorAction SilentlyContinue |
                Select-Object -First 1
            # The name of the parameter that reads wildcards, or nothing when the command is
            # not judged. Out-File and Tee-Object call theirs FilePath.
            $judged[$name] = $null
            $isJudged = $null -ne $command -and $name -ne 'Split-Path' -and
                $inBox -contains $command.ModuleName -and $command.Parameters.ContainsKey('LiteralPath')
            if ($isJudged) {
                $judged[$name] = 'Path', 'FilePath' |
                    Where-Object { $command.Parameters.ContainsKey($_) } |
                    Select-Object -First 1
            }
        }
        $wildcardName = $judged[$name]
        if (-not $wildcardName) {
            continue
        }

        $values = [System.Collections.Generic.List[object]]::new()
        $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($call, $true)
        if ($binding.BoundParameters.ContainsKey($wildcardName)) {
            # Windows PowerShell binds a splatted variable to the first positional parameter;
            # PowerShell 7 binds it to nothing. Its table is read below on both.
            $bound = $binding.BoundParameters[$wildcardName].Value
            $isSplat = $bound -is [System.Management.Automation.Language.VariableExpressionAst] -and $bound.Splatted
            if (-not $isSplat) {
                $values.Add($bound)
            }
        }
        foreach ($splat in @(Get-TestSplatTable -Command $call -Scope $Ast)) {
            if ($null -eq $splat.Table) {
                $values.Add('@{0} (table cannot be read)' -f $splat.Name)
                continue
            }
            foreach ($pair in $splat.Table.KeyValuePairs) {
                if ($pair.Item1.Extent.Text.Trim("'", '"') -eq $wildcardName) {
                    $values.Add($pair.Item2)
                }
            }
        }

        foreach ($value in $values) {
            if ($value -is [System.Management.Automation.Language.Ast]) {
                $pattern = $value.Find({
                        param($node)
                        ($node -is "$language.StringConstantExpressionAst" -or
                            $node -is "$language.ExpandableStringExpressionAst") -and $node.Value -match '[*?]'
                    }, $true)
                $variable = $value.Find({
                        param($node) $node -is [System.Management.Automation.Language.VariableExpressionAst]
                    }, $true)
                $onAdDrive = ($value -is "$language.StringConstantExpressionAst" -or
                    $value -is "$language.ExpandableStringExpressionAst") -and
                    $value.Value.StartsWith('AD:', [System.StringComparison]::OrdinalIgnoreCase)
                if (($null -ne $pattern -and $null -eq $variable) -or $onAdDrive) {
                    continue
                }
                $text = $value.Extent.Text
            } else {
                $text = $value
            }

            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.PathArgument'
                Line = $call.Extent.StartLineNumber
                Command = $name
                Parameter = $wildcardName
                Argument = $text
            }
        }
    }
}

function Get-TestSecretParameter {
    <#
    .SYNOPSIS
    Finds parameters that are named for a secret and typed as a string.

    .DESCRIPTION
    SEC-03 asks for a secret to be taken as a SecureString, or as a PSCredential where a user name
    travels with it, and never as a string. This reads every parameter in the source, of a
    function, a script or a script block, and emits the ones whose name says they hold a secret
    and whose type lets a string in: [string], [string[]], [object], or no declared type at all.

    A name says so when it contains Password or ApiKey, or ends in Secret or Token, or in the
    plural of either, which is the name a [string[]] parameter would have. SecretName, TokenId
    and other names that only refer to a secret do not end that way and are not emitted. A name
    that is matched and holds no secret is for the caller to leave out, by name.

    A parameter with no declared type is emitted when it belongs to a function or to a script,
    with <none> as its type: that parameter is the boundary SEC-03 is about, and leaving the type
    off would otherwise be the way past this check. It is not emitted when it belongs to a script
    block written as an expression, such as the block given to Start-Job. Such a block gets its
    values through -ArgumentList, and what they are cannot be read from the source.

    .PARAMETER Ast
    The parsed source to read, usually a whole file.

    .EXAMPLE
    Get-TestSecretParameter -Ast $fileAst

    Lists the string parameters in the file that are named for a secret.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.SecretParameter. Line is the line of the parameter, Name its name and
    Type its declared type.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.SecretParameter')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $parameters = $Ast.FindAll({
            param($node) $node -is [System.Management.Automation.Language.ParameterAst]
        }, $true)
    foreach ($parameter in $parameters) {
        $name = $parameter.Name.VariablePath.UserPath
        if ($name -notmatch 'Password|ApiKey|(Secret|Token)s?$') {
            continue
        }

        $declared = @($parameter.Attributes |
                Where-Object { $_ -is [System.Management.Automation.Language.TypeConstraintAst] })
        if ($declared.Count -eq 0) {
            # function f($x) holds its parameters itself; a param() block sits in the script
            # block of a function, of a script (no parent) or of a script block expression.
            $owner = $parameter.Parent
            if ($owner -is [System.Management.Automation.Language.ParamBlockAst]) {
                $owner = $owner.Parent.Parent
            }
            if ($owner -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
                continue
            }
            $typeName = '<none>'
        } elseif ($parameter.StaticType -in [string], [string[]], [object]) {
            $typeName = $parameter.StaticType.Name
        } else {
            continue
        }

        [PSCustomObject]@{
            PSTypeName = 'TestEnvironment.Tests.SecretParameter'
            Line = $parameter.Extent.StartLineNumber
            Name = $name
            Type = $typeName
        }
    }
}

function Get-TestPositionalJoinPath {
    <#
    .SYNOPSIS
    Finds calls of Join-Path that pass a path by position.

    .DESCRIPTION
    STY-14 asks for named parameters, and allows one leading positional argument only where it
    cannot be misread. Join-Path takes two paths, so a call that leaves either unnamed has to be
    read against the order of its parameters, and the module once wrote the same call both ways.

    This reads every call of Join-Path in the source and emits each one in which an argument is
    given without its parameter name, also when the call is written with its module's name, as
    Microsoft.PowerShell.Management\Join-Path. The value of a parameter is skipped as the value
    it is, also when the name is abbreviated or is an alias: the parameters that take one are read
    from the command itself, the common ones among them, and every one that is not a switch does.
    -AdditionalChildPath is added by name, because Windows PowerShell 5.1 has no such parameter
    and reads the build scripts, which run on PowerShell 7 alone and use it. An argument that is
    splatted is not a positional one.

    .PARAMETER Ast
    The parsed source to read.

    .EXAMPLE
    Get-TestPositionalJoinPath -Ast $ast

    Emits one object for each call of Join-Path in $ast that has a positional argument.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.PositionalJoinPath. Line, the line of the call, and Text, the call.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.PositionalJoinPath')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $valueParameters = @(
        'AdditionalChildPath'
        foreach ($parameter in (Get-Command -Name Join-Path -CommandType Cmdlet).Parameters.Values) {
            if ($parameter.ParameterType -ne [switch]) {
                $parameter.Name
                $parameter.Aliases
            }
        }
    )
    $calls = $Ast.FindAll({
            param($node)
            if ($node -isnot "$language.CommandAst") { return $false }
            # A call through a variable has no name. A module-qualified name ends in the command's.
            $name = $node.GetCommandName()
            $null -ne $name -and ($name -split '\\')[-1] -eq 'Join-Path'
        }, $true)

    foreach ($call in $calls) {
        $positionalCount = 0
        $expectsValue = $false
        foreach ($element in @($call.CommandElements | Select-Object -Skip 1)) {
            if ($element -is "$language.CommandParameterAst") {
                # A parameter written -Name:value carries its value in Argument.
                $written = "$($element.ParameterName)*"
                $takesValue = @($valueParameters | Where-Object { $_ -like $written }).Count -gt 0
                $expectsValue = $takesValue -and $null -eq $element.Argument
            } elseif ($expectsValue) {
                $expectsValue = $false
            } elseif (-not ($element -is "$language.VariableExpressionAst" -and $element.Splatted)) {
                $positionalCount++
            }
        }

        if ($positionalCount -gt 0) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.PositionalJoinPath'
                Line = $call.Extent.StartLineNumber
                Text = $call.Extent.Text
            }
        }
    }
}
