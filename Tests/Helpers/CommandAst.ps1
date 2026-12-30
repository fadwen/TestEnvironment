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


# Follows one variable through a script block and collects what it can hold where a call reads it.
# Get-TestSplatTable builds it and describes the rules. A state is the set of values the variable
# can hold at a point, one bit for each: 1 is a table no literal shows, 2 is no value at all, and
# each hashtable literal has a bit of its own. 0 is a point no path reaches.
class TestSplatFlow {
    static [System.Runtime.CompilerServices.ConditionalWeakTable[object, object]]$Candidates =
        [System.Runtime.CompilerServices.ConditionalWeakTable[object, object]]::new()

    [string]$Name
    # The call, or the script block around it when the variable belongs to the code outside.
    [object]$Target
    # The nodes that assign, change, read or jump, and everything that holds one, each with the
    # nodes of that kind directly under it. The rest of the source can only throw.
    [System.Collections.Generic.Dictionary[object, object]]$Children
    # How a nested script block runs, for the blocks above: EachItem, Once, or '' for its own scope.
    [hashtable]$InlineKind
    # The nested blocks with a scope of their own that change this scope's table.
    [System.Collections.Generic.HashSet[object]]$Changing
    # Whether the block in Target can run at any time after it is reached, as a function can.
    [bool]$RunsLater
    # The literal each bit of a state from the third on stands for, and what reached the target.
    [System.Collections.Generic.List[object]]$Tables = [System.Collections.Generic.List[object]]::new()
    [long]$Reached = 0
    hidden [bool]$IsOpen
    hidden [bool]$IsSpoiled
    # The states in which the code being read is left other than by its end, by the kind of jump.
    hidden [hashtable]$Exits = @{}

    hidden [void] Leave([string]$Kind, [long]$State) {
        if ($State -ne 0) {
            $this.Exits[$Kind] = [long]$this.Exits[$Kind] -bor $State
        }
    }

    # Takes the jumps of the given kinds out of the current ones and returns their states.
    hidden [long] Take([string[]]$Kinds) {
        [long]$taken = 0
        foreach ($kind in $Kinds) {
            $taken = $taken -bor [long]$this.Exits[$kind]
            $this.Exits.Remove($kind)
        }
        return $taken
    }

    # Runs a node with no jumps pending and hands back those it made, which Merge puts back.
    hidden [hashtable] Isolate() {
        $outer = $this.Exits
        $this.Exits = @{}
        return $outer
    }

    hidden [void] Merge([hashtable]$Other) {
        foreach ($kind in @($Other.Keys)) {
            $this.Leave($kind, $Other[$kind])
        }
    }

    hidden [void] Note([long]$State) {
        if ($this.IsOpen) {
            $this.Reached = $this.Reached -bor $State
        }
    }

    hidden [long] RunChildren([object]$Node, [long]$State) {
        $current = $State
        foreach ($child in $this.Children[$Node]) {
            $current = $this.Run($child, $current)
        }
        return $current
    }

    [long] Run([object]$Node, [long]$State) {
        if ($null -eq $Node -or $State -eq 0) {
            return $State
        }
        # Any statement can fail before it has done anything.
        $this.Leave('Throw', $State)
        $this.Note($State)
        if (-not $this.Children.ContainsKey($Node)) {
            return $State
        }
        $result = $this.RunKnown($Node, $State)
        $this.Note($result)
        return $result
    }

    hidden [long] RunKnown([object]$Node, [long]$State) {
        if ($Node -is [System.Management.Automation.Language.StatementBlockAst] -or
            $Node -is [System.Management.Automation.Language.NamedBlockAst]) {
            return $this.RunBlock($Node, $State)
        }
        if ($Node -is [System.Management.Automation.Language.ScriptBlockAst]) {
            return $this.RunScriptBlock($Node, $State)
        }
        if ($Node -is [System.Management.Automation.Language.IfStatementAst]) {
            return $this.RunIf($Node, $State)
        }
        if ($Node -is [System.Management.Automation.Language.SwitchStatementAst]) {
            return $this.RunSwitch($Node, $State)
        }
        if ($Node -is [System.Management.Automation.Language.LoopStatementAst]) {
            return $this.RunLoop($Node, $State)
        }
        if ($Node -is [System.Management.Automation.Language.TryStatementAst]) {
            return $this.RunTry($Node, $State)
        }
        if ($Node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            return $this.RunAssignment($Node, $State)
        }

        $after = $this.RunChildren($Node, $State)
        $kind = $this.JumpKind($Node)
        if ($kind) {
            $this.Leave($kind, $after)
            return 0
        }
        if ($Node -eq $this.Target) {
            $this.Reached = $this.Reached -bor $after
        }
        if ($Node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
            $this.IsName($Node.Expression)) {
            $after = 1
        }
        # The right side of these may not run.
        $isShort = $Node.GetType().Name -in 'PipelineChainAst', 'TernaryExpressionAst' -or
            ($Node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
            $Node.Operator -in 'And', 'Or')
        if ($isShort) {
            $after = $State -bor $after
        }
        $this.Leave('Throw', $after)
        return $after
    }

    hidden [bool] IsName([object]$Expression) {
        return ($Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $Expression.VariablePath.UserPath -eq $this.Name)
    }

    hidden [string] JumpKind([object]$Node) {
        if ($Node -is [System.Management.Automation.Language.ThrowStatementAst]) {
            return 'Throw'
        }
        if ($Node -is [System.Management.Automation.Language.ExitStatementAst]) {
            return 'Exit'
        }
        if ($Node -is [System.Management.Automation.Language.ReturnStatementAst]) {
            return 'Return'
        }
        if ($Node -is [System.Management.Automation.Language.BreakStatementAst]) {
            return "Break:$($Node.Label)".Trim('''"')
        }
        if ($Node -is [System.Management.Automation.Language.ContinueStatementAst]) {
            return "Continue:$($Node.Label)".Trim('''"')
        }
        if ($Node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
            $Node.Member.Extent.Text -eq 'ThrowTerminatingError') {
            return 'Throw'
        }
        return ''
    }

    hidden [long] RunBlock([object]$Node, [long]$State) {
        $outer = $this.Isolate()
        $result = $State
        # A process block runs once for each item, and what one leaves the next one finds.
        $isProcess = $Node -is [System.Management.Automation.Language.NamedBlockAst] -and
            $Node.BlockKind -eq 'Process'
        $entry = $State
        do {
            $before = $entry
            $result = $entry
            foreach ($statement in $Node.Statements) {
                $result = $this.Run($statement, $result)
            }
            if ($Node -is [System.Management.Automation.Language.NamedBlockAst]) {
                # A return ends its own block only: the process and end blocks still run.
                $result = $result -bor $this.Take('Return')
            }
            $entry = $entry -bor $result
        } while ($isProcess -and $entry -ne $before)

        $inner = $this.Exits
        $this.Exits = $outer
        $this.Merge($inner)
        return $result
    }

    hidden [long] RunScriptBlock([object]$Node, [long]$State) {
        $kind = $this.InlineKind[$Node]
        if ($kind -eq 'Once') {
            return $this.RunChildren($Node, $State)
        }
        if ($kind -eq 'EachItem') {
            $items = $State
            do {
                $before = $items
                $items = $items -bor $this.RunChildren($Node, $items)
            } while ($items -ne $before)
            return $items
        }

        # The block has a scope of its own. What it does to this one is read the table or change it.
        if ($Node -eq $this.Target) {
            $this.Reached = $this.Reached -bor $State
            $this.IsOpen = $this.IsOpen -or $this.RunsLater
        }
        if (-not $this.Changing.Contains($Node)) {
            return $State
        }
        # The change may not run, so the tables stay as well. A function may run again after the
        # next assignment, so no later table is safe from it either.
        $this.IsSpoiled = $this.IsSpoiled -or
            $Node.Parent -is [System.Management.Automation.Language.FunctionDefinitionAst]
        return $State -bor 1
    }

    hidden [long] RunIf([object]$Node, [long]$State) {
        $current = $State
        $result = 0
        foreach ($clause in $Node.Clauses) {
            $current = $this.Run($clause.Item1, $current)
            $result = $result -bor $this.Run($clause.Item2, $current)
        }
        # With no else, the state after the last condition goes through.
        return $result -bor $this.Run($Node.ElseClause, $current)
    }

    hidden [long] RunSwitch([object]$Node, [long]$State) {
        $start = $this.Run($Node.Condition, $State)
        $outer = $this.Isolate()
        # It runs once for each item and can run several clauses for one, so a clause can follow
        # any other. Break leaves it, and continue goes on to the next item.
        $after = 0
        $left = 0
        do {
            $before = $after, $left
            foreach ($clause in $Node.Clauses) {
                $entry = $this.Run($clause.Item1, $start -bor $after)
                $after = $after -bor $this.Run($clause.Item2, $entry)
            }
            if ($null -ne $Node.Default) {
                $entry = $start -bor $after
                $after = $after -bor $this.Run($Node.Default, $entry)
            }
            $after = $after -bor $this.Take(@('Continue:', "Continue:$($Node.Label)"))
            $left = $left -bor $this.Take(@('Break:', "Break:$($Node.Label)"))
        } while ($after -ne $before[0] -or $left -ne $before[1])

        $inner = $this.Exits
        $this.Exits = $outer
        $this.Merge($inner)
        $result = $after -bor $left
        if ($null -eq $Node.Default) {
            $result = $result -bor $start
        }
        return $result
    }

    hidden [long] RunLoop([object]$Node, [long]$State) {
        $isEach = $Node -is [System.Management.Automation.Language.ForEachStatementAst]
        $isFor = $Node -is [System.Management.Automation.Language.ForStatementAst]
        $isDo = $Node -is [System.Management.Automation.Language.DoWhileStatementAst] -or
            $Node -is [System.Management.Automation.Language.DoUntilStatementAst]
        $head = $State
        if ($isEach) {
            $head = $this.Run($Node.Condition, $head)
        } elseif ($isFor) {
            $head = $this.Run($Node.Initializer, $head)
        }
        # A loop with no way out but a break does not go on from its condition.
        $isEndless = (-not $isEach -and $null -eq $Node.Condition) -or
            ($Node -is [System.Management.Automation.Language.WhileStatementAst] -and
            $Node.Condition.Extent.Text -eq '$true')

        $outer = $this.Isolate()
        $left = 0
        $done = 0
        do {
            $before = $head, $left, $done
            $entry = $head
            if (-not $isEach -and -not $isDo) {
                $entry = $this.Run($Node.Condition, $entry)
            }
            if (-not $isDo -and -not $isEndless) {
                $done = $done -bor $entry
            }
            if ($isEach -and $this.IsName($Node.Variable)) {
                $entry = 1
            }
            $next = $this.Run($Node.Body, $entry)
            $next = $next -bor $this.Take(@('Continue:', "Continue:$($Node.Label)"))
            if ($isFor) {
                $next = $this.Run($Node.Iterator, $next)
            } elseif ($isDo) {
                $next = $this.Run($Node.Condition, $next)
                $done = $done -bor $next
            }
            $left = $left -bor $this.Take(@('Break:', "Break:$($Node.Label)"))
            $head = $head -bor $next
        } while ($head -ne $before[0] -or $left -ne $before[1] -or $done -ne $before[2])

        $inner = $this.Exits
        $this.Exits = $outer
        $this.Merge($inner)
        return $done -bor $left
    }

    hidden [long] RunTry([object]$Node, [long]$State) {
        $outer = $this.Isolate()
        $result = $this.Run($Node.Body, $State)
        if ($Node.CatchClauses.Count -gt 0) {
            # A catch starts from any state the body can fail in, and may fail itself.
            $failed = $this.Take('Throw')
            foreach ($clause in $Node.CatchClauses) {
                $result = $result -bor $this.Run($clause.Body, $failed)
            }
            if (@($Node.CatchClauses | Where-Object { $_.IsCatchAll }).Count -eq 0) {
                $this.Leave('Throw', $failed)
            }
        }

        $inner = $this.Exits
        $this.Exits = $outer
        if ($null -eq $Node.Finally) {
            $this.Merge($inner)
            return $result
        }
        # The finally runs on every way out, and a jump goes on from where it ends.
        foreach ($kind in @($inner.Keys)) {
            $this.Leave($kind, $this.Run($Node.Finally, $inner[$kind]))
        }
        return $this.Run($Node.Finally, $result)
    }

    hidden [long] RunAssignment([object]$Node, [long]$State) {
        $after = $this.RunChildren($Node, $State)
        if ($after -eq 0) {
            return $after
        }
        $this.Leave('Throw', $after)
        $left = $Node.Left
        while ($left -is [System.Management.Automation.Language.AttributedExpressionAst]) {
            $left = $left.Child
        }
        if ($left -is [System.Management.Automation.Language.MemberExpressionAst]) {
            $left = $left.Expression
        } elseif ($left -is [System.Management.Automation.Language.IndexExpressionAst]) {
            $left = $left.Target
        } elseif ($this.IsName($left)) {
            return $this.Assign($Node)
        } elseif ($left -is [System.Management.Automation.Language.ArrayLiteralAst]) {
            $left = $left.Elements | Where-Object { $this.IsName($_) } | Select-Object -First 1
        }
        if ($this.IsName($left)) {
            return 1
        }
        return $after
    }

    # Only = with one hashtable literal, bare or cast, gives a table whose keys are all shown.
    static [object] LiteralOf([object]$Node) {
        $expression = $null
        if ($Node.Operator -eq 'Equals' -and
            $Node.Right -is [System.Management.Automation.Language.CommandExpressionAst]) {
            $expression = $Node.Right.Expression
        }
        if ($expression -is [System.Management.Automation.Language.ConvertExpressionAst]) {
            $expression = $expression.Child
        }
        if ($expression -is [System.Management.Automation.Language.HashtableAst]) {
            return $expression
        }
        return $null
    }

    # Whether the first node is a statement that has run whenever the second one does.
    static [bool] RunsBefore([object]$First, [object]$Second) {
        $list = $First.Parent
        return (($list -is [System.Management.Automation.Language.NamedBlockAst] -or
                $list -is [System.Management.Automation.Language.StatementBlockAst]) -and
            $First.Extent.EndOffset -le $Second.Extent.StartOffset -and
            $list.Extent.EndOffset -ge $Second.Extent.EndOffset)
    }

    # The nodes of a script block that can matter to some variable. One block holds many calls,
    # and the search for them takes most of the time, so each block is searched once.
    static [object[]] CandidatesIn([object]$Block) {
        $known = $null
        if (-not [TestSplatFlow]::Candidates.TryGetValue($Block, [ref]$known)) {
            $known = @($Block.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -or
                        $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -or
                        $node -is [System.Management.Automation.Language.ReturnStatementAst] -or
                        $node -is [System.Management.Automation.Language.ThrowStatementAst] -or
                        $node -is [System.Management.Automation.Language.ExitStatementAst] -or
                        $node -is [System.Management.Automation.Language.BreakStatementAst] -or
                        $node -is [System.Management.Automation.Language.ContinueStatementAst] -or
                        $node -is [System.Management.Automation.Language.TrapStatementAst] -or
                        $node -is [System.Management.Automation.Language.ForEachStatementAst]
                    }, $true))
            [TestSplatFlow]::Candidates.Add($Block, $known)
        }
        return $known
    }

    hidden [long] Assign([object]$Node) {
        $expression = [TestSplatFlow]::LiteralOf($Node)
        if ($null -eq $expression) {
            return 1
        }
        $index = $this.Tables.IndexOf($expression)
        if ($index -lt 0) {
            $index = $this.Tables.Count
            $this.Tables.Add($expression)
        }
        # A state has 64 bits. No source here comes near that, and one that does is not read.
        $value = if ($index -lt 60) { [long]4 -shl $index } else { [long]1 }
        if ($this.IsSpoiled) {
            return $value -bor 1
        }
        return $value
    }
}


function Get-TestSplatTable {
    <#
    .SYNOPSIS
    Finds the hashtables each splatted variable of a command call can hold.

    .DESCRIPTION
    A suite that reads the module's source to judge a command call sees only the call's own
    elements. A parameter passed through a splatted table is not among them, so a suite that
    looks only at the call misses it and passes with nothing to judge.

    For each splatted variable on the call, this follows the variable through the source, along
    every path that can lead to the call, and finds every hashtable literal it can hold there. A
    step reuses one name for several tables, so a later assignment replaces an earlier one; where
    paths meet, the tables of all of them count:

    - Each branch of an if is a path, and so is skipping it when it has no else. The clauses of a
      switch can follow each other in any order, because it runs once for each item.
    - A loop, or a block that runs once for each item, may run no times, and what one pass leaves
      the next one finds.
    - The body of a try can fail at any statement, a catch starts from any of those points and
      may fail itself, and a finally runs on every way out.
    - A throw, a return, an exit, a break, a continue and $PSCmdlet.ThrowTerminatingError() go
      where PowerShell takes them, so a branch that leaves before the call gives it nothing.

    The table is read only when an assignment gives the variable one hashtable literal, as in
    $t = @{ ... } or $t = [ordered]@{ ... }, and nothing changes it on the way to the call. A
    table built from another, such as $t = $base + @{ ... } or $t = $base.Clone(), holds keys no
    literal shows, and so does one changed after its literal by $t.Key = ..., $t['Key'] = ..., or
    a call of its Add, Remove, Clear, Insert or RemoveAt method.

    A variable lives in the scope of the script block its assignment is written in, which for a
    block given to ForEach-Object, Where-Object, ForEach() or Where(), or dot-sourced, is the scope
    around it (Get-TestVariableScope). One assigned in a sibling function, or in a nested block
    with a scope of its own such as another job's body, is a variable the call never sees. Where
    the call's own scope can reach it without assigning the name, the scope around it is followed
    to the block that holds the call. A function may run any time after it is defined, so there
    every table the variable holds from then on counts. A nested block that changes the table
    around it counts as a change where it is written, and from then on when it is a function.

    What a reader of the source cannot see is not looked for: the same table changed through
    another variable, as in $u = $t; $u.Key = 1, or by a function it is passed to; a variable set
    by Set-Variable; and a switch whose input is empty, which runs no clause, its default
    included. Source with a trap in it is not followed, and its tables cannot be read.

    One object is emitted for each table found. When the variable can also hold one that cannot
    be read, or nothing at all, one more is emitted for it with an empty Table, so the caller can
    report a call it cannot read instead of judging it by keys that are not all there.

    .PARAMETER Command
    The command call whose splatted variables are resolved.

    .PARAMETER Scope
    The part of the source the tables are looked for in: the whole file, or the body of the job
    the call runs in.

    .EXAMPLE
    Get-TestSplatTable -Command $call -Scope $fileAst

    Emits one object for each table a splatted variable on the call can hold.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.SplatTable, one for each table a splatted variable can hold at the call,
    the last written first. Name is the variable name without the @, and Table is the
    HashtableAst, or $null in the one object that stands for everything that cannot be read,
    which comes before the tables.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.SplatTable')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$Command,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Scope
    )

    $isNamed = {
        param($expression, $name)
        $expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $expression.VariablePath.UserPath -eq $name
    }
    # Whether a script block has a parameter of the name, which then is a variable of its own.
    $hasParameter = {
        param($block, $name)
        $declared = @(
            if ($null -ne $block.ParamBlock) { $block.ParamBlock.Parameters }
            if ($block.Parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                $block.Parent.Parameters
            }
        )
        @($declared | Where-Object { $_ -and $_.Name.VariablePath.UserPath -eq $name }).Count -gt 0
    }
    $mutators = 'Add', 'Remove', 'Clear', 'Insert', 'RemoveAt'

    foreach ($element in $Command.CommandElements) {
        $isSplat = $element -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $element.Splatted
        if (-not $isSplat) {
            continue
        }

        $name = $element.VariablePath.UserPath
        $tables = @{}
        $isUnread = $false
        $target = $Command
        $region = Get-TestVariableScope -Ast $Command
        while ($null -ne $target) {
            $isInScope = $null -ne $region -and $region.Extent.StartOffset -ge $Scope.Extent.StartOffset -and
                $region.Extent.EndOffset -le $Scope.Extent.EndOffset
            if (-not $isInScope) {
                # The variable is assigned nowhere the caller asked to look.
                $isUnread = $true
                break
            }

            $jumps = [System.Collections.Generic.List[object]]::new()
            $events = [System.Collections.Generic.List[object]]::new()
            foreach ($node in [TestSplatFlow]::CandidatesIn($region)) {
                if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                    if ($node.Left.Extent.Text.IndexOf($name, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                        $null -ne $node.Left.Find({ param($part) & $isNamed $part $name }, $true)) {
                        $events.Add($node)
                    }
                } elseif ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
                    if ((& $isNamed $node.Expression $name) -and $mutators -contains $node.Member.Extent.Text) {
                        $events.Add($node)
                    } elseif ($node.Member.Extent.Text -eq 'ThrowTerminatingError') {
                        $jumps.Add($node)
                    }
                } elseif ($node -is [System.Management.Automation.Language.ForEachStatementAst]) {
                    if (& $isNamed $node.Variable $name) {
                        $events.Add($node)
                    }
                } elseif ($node -is [System.Management.Automation.Language.TrapStatementAst]) {
                    $isUnread = $true
                } else {
                    $jumps.Add($node)
                }
            }

            if ($events.Count -eq 0) {
                # Nothing here gives the variable a value, unless it is a parameter.
                if (& $hasParameter $region $name) {
                    $isUnread = $true
                    break
                }
                $target = $region
                $region = Get-TestVariableScope -Ast $region
                continue
            }

            # Most calls are given one literal, written before them in the same list of statements
            # and never touched again. No path changes what they get, so none is followed.
            if ($events.Count -eq 1 -and
                $events[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                (& $isNamed $events[0].Left $name) -and
                [TestSplatFlow]::RunsBefore($events[0], $target) -and
                (Get-TestVariableScope -Ast $events[0]) -eq $region) {
                $literal = [TestSplatFlow]::LiteralOf($events[0])
                if ($null -ne $literal) {
                    $tables[$literal.Extent.StartOffset] = $literal
                    break
                }
            }

            $flow = [TestSplatFlow]::new()
            $flow.Name = $name
            $flow.Target = $target
            $flow.InlineKind = @{}
            $flow.Children = [System.Collections.Generic.Dictionary[object, object]]::new()
            $flow.Changing = [System.Collections.Generic.HashSet[object]]::new()
            # A block that is an argument of a call, or is called itself, runs where it is written.
            $flow.RunsLater = $target -is [System.Management.Automation.Language.ScriptBlockAst] -and
                $target.Parent.Parent -isnot [System.Management.Automation.Language.CommandAst] -and
                $target.Parent.Parent -isnot [System.Management.Automation.Language.InvokeMemberExpressionAst]

            $found = @($target) + $events.ToArray() + $jumps.ToArray()
            foreach ($node in $found) {
                $block = Get-TestVariableScope -Ast $node
                if ($node -ne $target -and $block -ne $region) {
                    # In a nested block with a scope of its own, only a change of this scope's table
                    # matters here. One sure to assign the name first has a table of its own.
                    $isChange = $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                        (& $isNamed $node.Expression $name)
                    if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                        $isChange = $node.Left -is [System.Management.Automation.Language.MemberExpressionAst] -or
                            $node.Left -is [System.Management.Automation.Language.IndexExpressionAst]
                    }
                    while ($isChange -and $block -ne $region) {
                        $own = @($found | Where-Object {
                                $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                                (& $isNamed $_.Left $name) -and
                                [TestSplatFlow]::RunsBefore($_, $node) -and
                                (Get-TestVariableScope -Ast $_) -eq $block
                            })
                        if ($own.Count -gt 0 -or (& $hasParameter $block $name)) {
                            $isChange = $false
                        } else {
                            $outermost = $block
                            $block = Get-TestVariableScope -Ast $block
                        }
                    }
                    if (-not $isChange) {
                        continue
                    }
                    $null = $flow.Changing.Add($outermost)
                    $node = $outermost
                }

                # The node and everything around it, down from the region.
                $child = $null
                while ($null -ne $node) {
                    $isKnown = $flow.Children.ContainsKey($node)
                    if (-not $isKnown) {
                        $flow.Children[$node] = [System.Collections.Generic.List[object]]::new()
                        if ($node -is [System.Management.Automation.Language.ScriptBlockAst]) {
                            $flow.InlineKind[$node] = Get-TestInlineBlockKind -Block $node
                        }
                    }
                    if ($null -ne $child) {
                        $flow.Children[$node].Add($child)
                    }
                    if ($isKnown -or $node -eq $region) {
                        break
                    }
                    $child = $node
                    $node = $node.Parent
                }
            }
            foreach ($list in $flow.Children.Values) {
                if ($list.Count -lt 2) {
                    continue
                }
                $list.Sort([System.Comparison[object]] {
                        param($first, $second)
                        $first.Extent.StartOffset.CompareTo($second.Extent.StartOffset)
                    })
            }

            # The region itself runs once, as a dot-sourced block would.
            $flow.InlineKind[$region] = 'Once'
            $entry = if (& $hasParameter $region $name) { 1 } else { 2 }
            $null = $flow.Run($region, $entry)

            for ($index = 0; $index -lt $flow.Tables.Count -and $index -lt 60; $index++) {
                if ($flow.Reached -band ([long]4 -shl $index)) {
                    $tables[$flow.Tables[$index].Extent.StartOffset] = $flow.Tables[$index]
                }
            }
            # A call no path reaches is one this cannot judge.
            if (($flow.Reached -band 1) -or $flow.Reached -eq 0) {
                $isUnread = $true
            }
            if (-not ($flow.Reached -band 2)) {
                break
            }
            $target = $region
            $region = Get-TestVariableScope -Ast $region
        }

        if ($isUnread) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.SplatTable'
                Name = $name
                Table = $null
            }
        }
        foreach ($offset in @($tables.Keys | Sort-Object -Descending)) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.SplatTable'
                Name = $name
                Table = $tables[$offset]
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


function Get-TestSeedStep {
    <#
    .SYNOPSIS
    Reads the steps of a provider's seed from the source of its orchestrator.

    .DESCRIPTION
    A step is a table that holds a name, under Name or Key, and a script block to run. Each one is
    emitted in the order in which it is written, which is the order in which the seed runs it, with
    the names of the commands that its block calls. How a block hands its arguments over does not
    matter, so a step that is written differently from the others is found as well.

    .PARAMETER Ast
    The parsed source of the orchestrator.

    .EXAMPLE
    Get-TestSeedStep -Ast $fileAst

    Emits one object for each step, such as Users with the command New-EntraUser.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.SeedStep. Name is the name of the step, and Command holds the name of each
    command in its block once.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.SeedStep')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    foreach ($table in $Ast.FindAll({ param($node) $node -is "$language.HashtableAst" }, $true)) {
        $block = $null
        $stepName = $null
        foreach ($pair in $table.KeyValuePairs) {
            if ($pair.Item2 -isnot "$language.PipelineAst") { continue }
            $value = $pair.Item2.PipelineElements[0].Expression
            if ($value -is "$language.ScriptBlockExpressionAst") { $block = $value }
            if ($pair.Item1.Value -in 'Key', 'Name' -and
                $value -is "$language.StringConstantExpressionAst") { $stepName = $value.Value }
        }
        if ($null -eq $block -or -not $stepName) { continue }

        $calls = $block.FindAll({ param($node) $node -is "$language.CommandAst" }, $true)
        [PSCustomObject]@{
            PSTypeName = 'TestEnvironment.Tests.SeedStep'
            Name = $stepName
            Command = @($calls | ForEach-Object { $_.GetCommandName() } | Select-Object -Unique)
        }
    }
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


# Filled by the first call of Get-TestWildcardPathParameter.
$script:TestWildcardPathParameter = $null


function Get-TestWildcardPathParameter {
    <#
    .SYNOPSIS
    Maps each in-box cmdlet that has -LiteralPath to its wildcard parameter.

    .DESCRIPTION
    Lists the cmdlets of the Management, Utility and Security modules that take -LiteralPath,
    with the name of the parameter that reads wildcards beside it: Path, or FilePath for Out-File
    and Tee-Object. Split-Path is left out: without -Resolve it works on the string alone, and its
    -LiteralPath cannot be combined with -Parent or -Leaf.

    The modules are listed once and the map is kept for the calls that follow. Looking each name
    up with Get-Command instead is slow, because a name that is no cmdlet, such as a function of
    this module, makes it search every module installed.

    .EXAMPLE
    (Get-TestWildcardPathParameter)['Out-File']

    Returns FilePath.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable. The parameter's name is the value. Each cmdlet has two keys, in
    any letter case: its name, and its name after its module's, as a call can write it.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    if ($null -eq $script:TestWildcardPathParameter) {
        $map = @{}
        $inBox = 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Security'
        # A cmdlet of a module that is not loaded is listed without its parameters.
        Import-Module -Name $inBox -ErrorAction Stop
        foreach ($command in Get-Command -Module $inBox -CommandType Cmdlet -ErrorAction Stop) {
            if ($command.Name -eq 'Split-Path' -or -not $command.Parameters.ContainsKey('LiteralPath')) {
                continue
            }
            foreach ($parameter in 'Path', 'FilePath') {
                if ($command.Parameters.ContainsKey($parameter)) {
                    $map[$command.Name] = $parameter
                    $map['{0}\{1}' -f $command.ModuleName, $command.Name] = $parameter
                    break
                }
            }
        }
        $script:TestWildcardPathParameter = $map
    }
    $script:TestWildcardPathParameter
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
    the path it may carry has not been read. Get-TestWildcardPathParameter says which cmdlets
    are read.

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
    $judged = Get-TestWildcardPathParameter
    $calls = $Ast.FindAll({
            param($node) $node -is [System.Management.Automation.Language.CommandAst]
        }, $true)
    foreach ($call in $calls) {
        $name = $call.GetCommandName()
        if (-not $name) {
            continue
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

function Get-TestPositionalArgument {
    <#
    .SYNOPSIS
    Finds calls of the path commands and Where-Object that pass a value by position.

    .DESCRIPTION
    STY-14 asks for named parameters, and allows one leading positional argument only where it
    cannot be misread. Join-Path and Split-Path take a path beside other arguments, and the
    comparison form of Where-Object takes a property and a value, so a call that leaves one unnamed
    has to be read against the order of the parameters. The module once wrote each both ways.

    This reads every call of Join-Path, Split-Path and Where-Object in the source and emits each
    one in which an argument is given without its parameter name, also when the call is written
    with its module's name, as Microsoft.PowerShell.Management\Join-Path. One script block given to
    Where-Object by position is not reported: it is the leading argument the rule allows. The
    value of a parameter is skipped as the value it is, also when the name is abbreviated or is an
    alias: the parameters that take one are read from the command itself, the common ones among
    them, and every one that is not a switch does. A name that is written in full is taken for that
    parameter before any that it abbreviates, because -In is a parameter and begins -InputObject.
    -AdditionalChildPath is added by name, because Windows PowerShell 5.1 has no such parameter
    and reads the build scripts, which run on PowerShell 7 alone and use it. An argument that is
    splatted is not a positional one.

    .PARAMETER Ast
    The parsed source to read.

    .EXAMPLE
    Get-TestPositionalArgument -Ast $ast

    Emits one object for each call of the three commands in $ast that has a positional argument.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.PositionalArgument. Line, the line of the call, and Text, the call.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.PositionalArgument')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $commandNames = 'Join-Path', 'Split-Path', 'Where-Object'
    $calls = @($Ast.FindAll({
                param($node)
                if ($node -isnot "$language.CommandAst") { return $false }
                # A call through a variable has no name. A module-qualified name ends in the command's.
                $name = $node.GetCommandName()
                $null -ne $name -and ($name -split '\\')[-1] -in $commandNames
            }, $true))
    if ($calls.Count -eq 0) { return }

    # The names and aliases of each command's parameters, and whether each takes a value.
    $takesValueByCommand = @{}
    foreach ($commandName in $commandNames) {
        $takesValueByName = @{}
        foreach ($parameter in (Get-Command -Name $commandName -CommandType Cmdlet).Parameters.Values) {
            foreach ($parameterName in @($parameter.Name) + @($parameter.Aliases)) {
                $takesValueByName[$parameterName] = $parameter.ParameterType -ne [switch]
            }
        }
        $takesValueByCommand[$commandName] = $takesValueByName
    }
    $takesValueByCommand['Join-Path']['AdditionalChildPath'] = $true

    foreach ($call in $calls) {
        $commandName = ($call.GetCommandName() -split '\\')[-1]
        $takesValueByName = $takesValueByCommand[$commandName]
        $positional = [System.Collections.Generic.List[object]]::new()
        $expectsValue = $false
        foreach ($element in @($call.CommandElements | Select-Object -Skip 1)) {
            if ($element -is "$language.CommandParameterAst") {
                $written = $element.ParameterName
                $takesValue = if ($takesValueByName.ContainsKey($written)) {
                    $takesValueByName[$written]
                } else {
                    @($takesValueByName.Keys | Where-Object {
                            $_ -like "$written*" -and $takesValueByName[$_]
                        }).Count -gt 0
                }
                # A parameter written -Name:value carries its value in Argument.
                $expectsValue = $takesValue -and $null -eq $element.Argument
            } elseif ($expectsValue) {
                $expectsValue = $false
            } elseif (-not ($element -is "$language.VariableExpressionAst" -and $element.Splatted)) {
                $positional.Add($element)
            }
        }

        $isFilterBlock = ($commandName -eq 'Where-Object' -and $positional.Count -eq 1 -and
            $positional[0] -is "$language.ScriptBlockExpressionAst")
        if ($positional.Count -gt 0 -and -not $isFilterBlock) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.PositionalArgument'
                Line = $call.Extent.StartLineNumber
                Text = $call.Extent.Text
            }
        }
    }
}

function Get-TestCutShortFormat {
    <#
    .SYNOPSIS
    Finds method calls in which the argument commas cut an argument's -f short.

    .DESCRIPTION
    In .Add('{0}: {1}' -f $a, $b) the comma ends the argument, so -f is given $a alone and throws
    on {1} the first time the line runs. That is usually an error path no test reached, so a step
    fails at the moment it should be reporting a failure.

    This reads every method call with more than one argument and emits each one that has a -f
    in any argument but the last, outside parentheses of its own. The -f need not be the whole
    argument: 'x: ' + '{0}: {1}' -f $a, $b is cut short in the same way. The last argument is
    safe, because no comma follows it. A -f inside parentheses, a subexpression, an array
    expression, a hashtable, a script block or a nested method call is not cut short by the
    commas of this call; a nested call is judged as a call of its own.

    .PARAMETER Ast
    The parsed source to read.

    .EXAMPLE
    Get-TestCutShortFormat -Ast $ast

    Emits one object for each method call in $ast whose -f the argument commas cut short.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.Tests.CutShortFormat. Line, the line of the call, and Text, the call.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.CutShortFormat')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $enclosing = @(
        "$language.ParenExpressionAst"
        "$language.SubExpressionAst"
        "$language.ArrayExpressionAst"
        "$language.HashtableAst"
        "$language.ScriptBlockAst"
        "$language.InvokeMemberExpressionAst"
    )
    $calls = $Ast.FindAll({
            param($node)
            $node -is "$language.InvokeMemberExpressionAst" -and $node.Arguments.Count -gt 1
        }, $true)

    foreach ($call in $calls) {
        $isCutShort = $false
        $leading = @($call.Arguments | Select-Object -First ($call.Arguments.Count - 1))
        foreach ($argument in $leading) {
            $formats = $argument.FindAll({
                    param($node)
                    $node -is "$language.BinaryExpressionAst" -and $node.Operator -eq 'Format'
                }, $true)
            foreach ($format in $formats) {
                # Walk from the -f up to the argument. Anything that closes the expression on
                # the way keeps this call's commas away from it.
                $isEnclosed = $false
                $node = $format
                while (-not [object]::ReferenceEquals($node, $argument)) {
                    $node = $node.Parent
                    foreach ($typeName in $enclosing) {
                        if ($node -is $typeName) { $isEnclosed = $true }
                    }
                }
                if (-not $isEnclosed) { $isCutShort = $true }
            }
        }

        if ($isCutShort) {
            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Tests.CutShortFormat'
                Line = $call.Extent.StartLineNumber
                Text = $call.Extent.Text
            }
        }
    }
}


function Get-TestUnsafeVaultLookup {
    <#
    .SYNOPSIS
    Gets the Get-SecretVault calls that could read a failure as no vault.

    .DESCRIPTION
    One form of the call is accepted: Get-SecretVault -ErrorAction Stop, which lists every vault
    and throws when it cannot. Every other form is reported, whether it names a vault by a
    parameter, by position or from the pipeline, is splatted, shortens or omits -ErrorAction, or
    gives it another value. A call is judged on how it is written and not on how it binds, so the
    answer is the same where SecretManagement is not installed. A name with a module in front of
    it is the same command.

    .PARAMETER Ast
    The parsed source to read.

    .EXAMPLE
    Get-TestUnsafeVaultLookup -Ast $source.Ast

    Emits the line of each call that is not a listing under -ErrorAction Stop.

    .INPUTS
    None.

    .OUTPUTS
    System.Int32. The line of each call reported.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $calls = $Ast.FindAll({
            param($node)
            $node -is "$language.CommandAst" -and $null -ne $node.GetCommandName() -and
            $node.GetCommandName().Split([char]'\')[-1] -eq 'Get-SecretVault'
        }, $true)

    foreach ($call in $calls) {
        $value = $null
        $elements = @($call.CommandElements | Select-Object -Skip 1)
        $isPreference = ($elements.Count -gt 0 -and $elements[0] -is "$language.CommandParameterAst" -and
            $elements[0].ParameterName -eq 'ErrorAction')
        if ($isPreference -and $elements.Count -eq 1) {
            $value = $elements[0].Argument
        } elseif ($isPreference -and $elements.Count -eq 2 -and $null -eq $elements[0].Argument) {
            $value = $elements[1]
        }

        $isStop = $value -is "$language.StringConstantExpressionAst" -and $value.Value -eq 'Stop'
        $isFirst = ($call.Parent -isnot "$language.PipelineAst" -or
            [object]::ReferenceEquals($call.Parent.PipelineElements[0], $call))
        if (-not ($isStop -and $isFirst)) {
            $call.Extent.StartLineNumber
        }
    }
}


function Test-TestCaughtNode {
    <#
    .SYNOPSIS
    Says whether an error raised at a place in the source is caught there.

    .DESCRIPTION
    An error is caught when the place is in the body of a try that has a catch. A try that has only a
    finally does not count. A function or a script block that is only written inside a try can run after
    it has ended, so the try does not count for the code in it. It counts for a block that & calls where
    it is written, and for one that runs in its caller's scope.

    A block that is assigned to a variable is judged by its calls: it is caught when every other use of the
    variable in the source calls it, and each of those calls is caught. A block given to
    Invoke-TestParallel counts as caught, because it runs in a runspace of its own, where the preference of
    a caller does not reach it.

    .PARAMETER Node
    The node to judge.

    .PARAMETER Root
    The parsed source that holds the node, which is searched for the calls of a block.

    .EXAMPLE
    Test-TestCaughtNode -Node $call -Root $source.Ast

    Says whether the call is in a try with a catch.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Node,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Root
    )

    $language = 'System.Management.Automation.Language'
    $child = $Node
    while ($null -ne $child.Parent) {
        if ($child -is "$language.ScriptBlockAst") {
            $expression = $child.Parent
            $holder = $expression.Parent
            if ($holder -is "$language.CommandAst" -and
                $holder.GetCommandName() -eq 'Invoke-TestParallel') { return $true }

            # A block runs where it is written when & calls it there, or as an inline block does.
            $isCalled = ($holder -is "$language.CommandAst" -and
                $holder.InvocationOperator -eq 'Ampersand' -and
                [object]::ReferenceEquals($holder.CommandElements[0], $expression))
            if (-not $isCalled -and -not (Get-TestInlineBlockKind -Block $child)) {
                if ($holder -isnot "$language.CommandExpressionAst" -or
                    $holder.Parent -isnot "$language.AssignmentStatementAst" -or
                    $holder.Parent.Left -isnot "$language.VariableExpressionAst") { return $false }
                $target = $holder.Parent.Left
                $uses = @($Root.FindAll({ param($other) $other -is "$language.VariableExpressionAst" }, $true) |
                        Where-Object {
                            $_.VariablePath.UserPath -eq $target.VariablePath.UserPath -and
                            -not [object]::ReferenceEquals($_, $target)
                        })
                $uncaught = @($uses | Where-Object {
                        $_.Parent -isnot "$language.CommandAst" -or
                        $_.Parent.InvocationOperator -ne 'Ampersand' -or
                        -not [object]::ReferenceEquals($_.Parent.CommandElements[0], $_) -or
                        -not (Test-TestCaughtNode -Node $_.Parent -Root $Root)
                    })
                return ($uses.Count -gt 0 -and $uncaught.Count -eq 0)
            }
        }
        if ($child.Parent -is "$language.TryStatementAst" -and $child.Parent.CatchClauses.Count -gt 0 -and
            [object]::ReferenceEquals($child.Parent.Body, $child)) { return $true }
        $child = $child.Parent
    }
    $false
}

function Get-TestErrorListName {
    <#
    .SYNOPSIS
    Gets the variables that a result takes its Errors from.

    .DESCRIPTION
    A step can keep its failures in a list of its own and put that into the Errors of its result. This finds
    the list by the Errors key of a table, whatever the name of the variable is.

    .PARAMETER Ast
    The parsed source to read.

    .EXAMPLE
    Get-TestErrorListName -Ast $source.Ast

    Emits $errors for a step that writes Errors = $errors.ToArray().

    .INPUTS
    None.

    .OUTPUTS
    System.String. Each variable once, as it is written in the source.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $Ast.FindAll({ param($node) $node -is "$language.HashtableAst" }, $true) |
        ForEach-Object { $_.KeyValuePairs } | Where-Object { $_.Item1.Extent.Text -eq 'Errors' } |
        ForEach-Object { $_.Item2.Find({ param($node) $node -is "$language.VariableExpressionAst" }, $true) } |
        ForEach-Object { $_.Extent.Text } | Select-Object -Unique
}


function Get-TestUnsaidFailure {
    <#
    .SYNOPSIS
    Gets the failures that a step adds to its Errors and tells nobody.

    .DESCRIPTION
    The Errors of a step leave it only with -PassThru, so each entry is also said. Add-TestStepFailure
    does both. An entry that a step adds by itself is judged on the Errors of a result, on the list that a
    result takes its Errors from, and on a variable that was given either of them.

    It is accepted when the next statement writes the same text with Write-Error, or when the step writes
    everything that its Errors holds as errors at its end: a foreach in the body of the function, over a
    variable that was taken from the whole list. The entry then has to come before the list is taken, and
    nothing in the body may end the function between the entry and the loop. What stands above the entry in a
    loop that holds both runs after it on a later pass, so it counts as well. An error that the step catches
    does not end it.

    .PARAMETER Ast
    The parsed source to read.

    .EXAMPLE
    Get-TestUnsaidFailure -Ast $source.Ast

    Emits the line of each entry that is added and not said.

    .INPUTS
    None.

    .OUTPUTS
    System.Int32. The line of each entry reported.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $language = 'System.Management.Automation.Language'
    $isErrorOf = {
        param($statement, $text)
        $statement -is "$language.PipelineAst" -and $statement.PipelineElements.Count -eq 1 -and
        $statement.PipelineElements[0] -is "$language.CommandAst" -and
        $statement.PipelineElements[0].GetCommandName() -eq 'Write-Error' -and
        $statement.PipelineElements[0].CommandElements.Count -eq 2 -and
        $statement.PipelineElements[0].CommandElements[1].Extent.Text -eq $text
    }
    # A block that is kept in a variable runs where it is called, so its place in the source says nothing.
    $isInOwnBlock = {
        param($node)
        while ($null -ne $node -and $node -isnot "$language.ScriptBlockExpressionAst") { $node = $node.Parent }
        $null -ne $node
    }
    $assignments = @($Ast.FindAll({ param($node) $node -is "$language.AssignmentStatementAst" }, $true))

    # The lists that are written whole, and where each was taken. The loop has to run whatever happened before
    # it, so it counts only as a statement of the function's own body.
    $saidLists = @(foreach ($loop in $Ast.FindAll({ param($node) $node -is "$language.ForEachStatementAst" }, $true)) {
            if ($loop.Parent -isnot "$language.NamedBlockAst") { continue }
            $written = @($loop.Body.Statements)
            if ($written.Count -ne 1 -or -not (& $isErrorOf $written[0] $loop.Variable.Extent.Text)) { continue }
            $taken = $assignments | Where-Object {
                $_.Left.Extent.Text -eq $loop.Condition.Extent.Text -and
                $_.Extent.StartOffset -lt $loop.Extent.StartOffset
            } | Select-Object -Last 1
            if ($null -ne $taken -and $taken.Parent -eq $loop.Parent -and
                $taken.Right.Extent.Text -match '^(?<list>\$\S+)\.ToArray\(\)$') {
                [PSCustomObject]@{
                    List = $Matches['list']
                    TakenAt = $taken.Extent.StartOffset
                    WrittenAt = $loop.Extent.StartOffset
                }
            }
        })
    $ends = @($Ast.FindAll({
                param($node)
                $node -is "$language.ReturnStatementAst" -or $node -is "$language.ThrowStatementAst" -or
                $node -is "$language.ExitStatementAst" -or
                ($node -is "$language.InvokeMemberExpressionAst" -and
                $node.Member.Extent.Text -eq 'ThrowTerminatingError')
            }, $true) | Where-Object {
            $isExit = $_ -is "$language.ReturnStatementAst" -or $_ -is "$language.ExitStatementAst"
            -not (& $isInOwnBlock $_) -and ($isExit -or -not (Test-TestCaughtNode -Node $_ -Root $Ast))
        })
    $loopsOf = {
        param($node)
        while ($null -ne $node) {
            if ($node -is "$language.LoopStatementAst") { $node }
            $node = $node.Parent
        }
    }

    $listNames = @(Get-TestErrorListName -Ast $Ast) + @($assignments | Where-Object {
            $_.Right.Extent.Text -match '^\$\S+\.Errors$' } | ForEach-Object { $_.Left.Extent.Text })
    $isList = { param($node) $text = $node.Extent.Text; $text -match '^\$\S+\.Errors$' -or $text -in $listNames }
    $added = $Ast.FindAll({
            param($node)
            ($node -is "$language.InvokeMemberExpressionAst" -and
            $node.Member.Extent.Text -in 'Add', 'AddRange', 'Insert' -and (& $isList $node.Expression)) -or
            ($node -is "$language.AssignmentStatementAst" -and
            $node.Operator -ne 'Equals' -and (& $isList $node.Left))
        }, $true)
    foreach ($entry in $added) {
        $isCall = $entry -is "$language.InvokeMemberExpressionAst"
        $list = if ($isCall) { $entry.Expression.Extent.Text } else { $entry.Left.Extent.Text }
        $at = $entry.Extent.StartOffset
        $entryLoops = @(& $loopsOf $entry)
        $isWritten = @($saidLists | Where-Object {
                $said = $_
                $said.List -eq $list -and $at -lt $said.TakenAt -and
                @($ends | Where-Object {
                        ($_.Extent.StartOffset -gt $at -and $_.Extent.StartOffset -lt $said.WrittenAt) -or
                        @(& $loopsOf $_ | Where-Object { $entryLoops -contains $_ }).Count -gt 0
                    }).Count -eq 0
            }).Count -gt 0
        if ($isWritten -and -not (& $isInOwnBlock $entry)) { continue }

        if ($isCall -and $entry.Member.Extent.Text -eq 'Add') {
            $statement = $entry
            while ($statement.Parent -isnot "$language.StatementBlockAst" -and
                $statement.Parent -isnot "$language.NamedBlockAst") { $statement = $statement.Parent }
            $siblings = @($statement.Parent.Statements)
            $next = $siblings[[array]::IndexOf($siblings, $statement) + 1]
            if (& $isErrorOf $next $entry.Arguments[0].Extent.Text) { continue }
        }
        $entry.Extent.StartLineNumber
    }
}

function Get-TestUnguardedCall {
    <#
    .SYNOPSIS
    Gets the calls of a command whose failure the code around them could miss.

    .DESCRIPTION
    A call is accepted when it runs in the body of a try that has a catch and is given -ErrorAction Stop,
    on the call or by every table that a splatted variable can hold there. Without such a try, a caller
    that passed -ErrorAction SilentlyContinue has PowerShell step over the throw of the command, and the
    code goes on with no answer as if there were nothing. A try that has only a finally does not prevent
    that. Measured on PowerShell 7.6 and Windows PowerShell 5.1. Test-TestCaughtNode decides which try
    counts. A splat whose table cannot be read is reported.

    With -AnyPreference only the try is asked for. That is enough for a command that raises every failure
    as a terminating error.

    .PARAMETER Ast
    The parsed source to read.

    .PARAMETER Name
    The name of the command.

    .PARAMETER AnyPreference
    Accept a call in a try without -ErrorAction Stop.

    .EXAMPLE
    Get-TestUnguardedCall -Ast $source.Ast -Name 'Get-EntraSeededObject'

    Emits the line of each call that is not guarded.

    .INPUTS
    None.

    .OUTPUTS
    System.Int32. The line of each call reported.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [switch]$AnyPreference
    )

    $language = 'System.Management.Automation.Language'
    $isStop = {
        param($value)
        $value -is "$language.StringConstantExpressionAst" -and $value.Value -eq 'Stop'
    }
    $calls = @($Ast.FindAll({ param($node) $node -is "$language.CommandAst" }, $true) |
            Where-Object { $_.GetCommandName() -eq $Name })

    foreach ($call in $calls) {
        if (-not (Test-TestCaughtNode -Node $call -Root $Ast)) {
            $call.Extent.StartLineNumber
            continue
        }
        if ($AnyPreference) { continue }

        $stops = $false
        $elements = @($call.CommandElements)
        for ($i = 1; $i -lt $elements.Count; $i++) {
            if ($elements[$i] -isnot "$language.CommandParameterAst" -or
                $elements[$i].ParameterName -ne 'ErrorAction') { continue }
            $value = $elements[$i].Argument
            if ($null -eq $value -and $i + 1 -lt $elements.Count) { $value = $elements[$i + 1] }
            $stops = & $isStop $value
        }
        if (-not $stops) {
            # Each set is one way the call can be made, and every one of them has to pass the preference.
            $unsafeSets = @(Get-TestSplatSet -Command $call -Scope $Ast | Where-Object {
                    $given = @($_.Splats | Where-Object { $null -ne $_.Table } |
                            ForEach-Object { $_.Table.KeyValuePairs } |
                            Where-Object { $_.Item1.Extent.Text.Trim("'", '"') -eq 'ErrorAction' } |
                            Where-Object { & $isStop $_.Item2.PipelineElements[0].Expression })
                    $given.Count -eq 0
                })
            $stops = $unsafeSets.Count -eq 0
        }

        if (-not $stops) { $call.Extent.StartLineNumber }
    }
}
