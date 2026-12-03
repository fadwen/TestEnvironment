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


function Get-TestSplatTable {
    <#
    .SYNOPSIS
    Finds the hashtable each splatted variable of a command call was assigned.

    .DESCRIPTION
    A suite that reads the module's source to judge a command call sees only the call's own
    elements. A parameter passed through a splatted table is not among them, so a suite that
    looks only at the call misses it and passes with nothing to judge.

    For each splatted variable on the call, this finds the hashtable the call would splat: the
    last assignment of a hashtable to that variable that ends before the call starts, among the
    assignments the call can see. An assignment is visible when it is written in the script block
    the call is in or in one that encloses it; one in a sibling function, or inside a nested
    script block such as another job's body, sets a variable the call never sees. A step reuses
    one name for several tables, which is why the last one before the call is the one that
    counts. A splatted variable with no such assignment is emitted with an empty Table, so the
    caller can report a call it cannot read instead of judging the rest of it.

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
    TestEnvironment.Tests.SplatTable. Name is the variable name without the @, and Table is the
    HashtableAst, or $null when no visible assignment of a hashtable precedes the call.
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
    $node = Get-TestEnclosingScriptBlock -Ast $Command
    while ($null -ne $node) {
        $null = $visible.Add($node)
        $node = Get-TestEnclosingScriptBlock -Ast $node
    }

    $assignments = @($Scope.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                $node.Left -is [System.Management.Automation.Language.VariableExpressionAst]
            }, $true))

    foreach ($element in $Command.CommandElements) {
        $isSplat = $element -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $element.Splatted
        if (-not $isSplat) {
            continue
        }

        $name = $element.VariablePath.UserPath
        $table = $null
        $tableEnd = -1
        foreach ($assignment in $assignments) {
            $end = $assignment.Extent.EndOffset
            if ($assignment.Left.VariablePath.UserPath -ne $name -or $end -gt $Command.Extent.StartOffset -or
                $end -le $tableEnd) {
                continue
            }
            if (-not $visible.Contains((Get-TestEnclosingScriptBlock -Ast $assignment))) {
                continue
            }
            $candidate = $assignment.Right.Find({
                    param($node) $node -is [System.Management.Automation.Language.HashtableAst]
                }, $true)
            if ($null -ne $candidate) {
                $table = $candidate
                $tableEnd = $end
            }
        }

        [PSCustomObject]@{
            PSTypeName = 'TestEnvironment.Tests.SplatTable'
            Name = $name
            Table = $table
        }
    }
}


function Get-TestCommandScriptBlock {
    <#
    .SYNOPSIS
    Finds the script blocks a command call is given, and the splats it could not read.

    .DESCRIPTION
    Collects every script block written on the call itself, whatever parameter it is bound to,
    and every script block value of every table splatted into the call, whatever its key, as
    Get-TestSplatTable resolves them. A job runs its InitializationScript as well as its
    ScriptBlock, so every block is one to judge.

    A splatted variable whose table cannot be found is listed in Unread. The call may be getting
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
    Unread the names of the splatted variables whose table was not found.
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
            $unread.Add($splat.Name)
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
