function Get-TestSplatTable {
    <#
    .SYNOPSIS
    Finds the hashtable each splatted variable of a command call was assigned.

    .DESCRIPTION
    A suite that reads the module's source to judge a command call sees only the call's own
    elements. A parameter passed through a splatted table is not among them, so a suite that
    looks only at the call misses it and passes with nothing to judge.

    For each splatted variable on the call, this finds the assignment to that variable inside
    the scope that ends last before the call starts, among the assignments whose right side holds
    a hashtable, and emits that hashtable. A step reuses one name for several tables, which is
    why the last one before the call is the one that counts. A splatted variable with no such
    assignment is emitted with an empty Table, so the caller can report a call it cannot read
    instead of judging the rest of it.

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
    HashtableAst, or $null when no assignment of a hashtable precedes the call.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.Tests.SplatTable')]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$Command,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Scope
    )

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
    Finds the script blocks a command call is given, on the call or in a splatted table.

    .DESCRIPTION
    Emits every script block written on the call itself, positional or after a parameter name,
    and the value of the ScriptBlock key of every table splatted into the call, as Get-TestSplatTable
    resolves them. A contract test that judges what runs in a job or a worker reads these blocks;
    one that read only the call would find nothing in a call whose block moved into its table,
    and pass.

    A call that yields no block is one the caller cannot judge, and the caller should fail on it
    rather than pass.

    .PARAMETER Command
    The command call, such as Start-Job or Invoke-TestParallel.

    .PARAMETER Scope
    The part of the source the splatted tables are looked for in, usually the whole file.

    .EXAMPLE
    Get-TestCommandScriptBlock -Command $call -Scope $fileAst

    Emits the script block the call runs, wherever it was written.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.Language.ScriptBlockExpressionAst.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.Language.ScriptBlockExpressionAst])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$Command,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Scope
    )

    foreach ($element in $Command.CommandElements) {
        if ($element -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
            $element
        }
    }

    foreach ($splat in @(Get-TestSplatTable -Command $Command -Scope $Scope)) {
        if ($null -eq $splat.Table) {
            continue
        }
        foreach ($pair in $splat.Table.KeyValuePairs) {
            if ($pair.Item1.Extent.Text.Trim("'", '"') -ne 'ScriptBlock') {
                continue
            }
            $block = $pair.Item2.Find({
                    param($node) $node -is [System.Management.Automation.Language.ScriptBlockExpressionAst]
                }, $true)
            if ($null -ne $block) {
                $block
            }
        }
    }
}
