function Find-TestAstNode {
    <#
    .SYNOPSIS
    Lists the nodes of a syntax tree that are of a type, in the order of the source.

    .DESCRIPTION
    Ast.FindAll() calls the block that it is given for every node of the tree, and a contract test walks
    every file of the repository. This function has the type compared by .NET instead: all test files were
    walked in less than 0.1 seconds, where a block took 1.8. The block of -Where then runs for the nodes
    of the right type alone.

    The nodes come in the order in which FindAll() gives them, a node before the nodes in it. Nested
    script blocks are searched.

    .PARAMETER Ast
    The tree to search. The tree itself is among the nodes, as with FindAll().

    .PARAMETER Type
    One or more types of node, by their name without the namespace, such as CommandAst. A node of a
    derived type counts.

    .PARAMETER Where
    A block that gets a node as its argument and answers whether it is wanted. Without it every node of
    the type is.

    .EXAMPLE
    Find-TestAstNode -Ast $ast -Type CommandAst -Where { param($node) $node.GetCommandName() -eq 'Mock' }

    Lists every call of Mock in the tree.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.Language.Ast.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.Language.Ast])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast,

        [Parameter(Mandatory)]
        [string[]]$Type,

        [scriptblock]$Where
    )

    $predicateType = [System.Func[System.Management.Automation.Language.Ast, bool]]
    $nodeTypes = @(foreach ($name in $Type) { [type]"System.Management.Automation.Language.$name" })
    if ($nodeTypes.Count -eq 1) {
        $isWanted = [System.Delegate]::CreateDelegate(
            $predicateType, [object]$nodeTypes[0], [type].GetMethod('IsInstanceOfType'))
    } else {
        # One walk that asks for every type. A walk for each would have to be put in order again, and two
        # nodes can cover the same text, such as a pipeline and the one command in it.
        $candidate = [System.Linq.Expressions.Expression]::Parameter(
            [System.Management.Automation.Language.Ast], 'candidate')
        $condition = [System.Linq.Expressions.Expression]::TypeIs($candidate, $nodeTypes[0])
        foreach ($nodeType in $nodeTypes | Select-Object -Skip 1) {
            $condition = [System.Linq.Expressions.Expression]::OrElse(
                $condition, [System.Linq.Expressions.Expression]::TypeIs($candidate, $nodeType))
        }
        $parameters = [System.Linq.Expressions.ParameterExpression[]]@($candidate)
        $isWanted = [System.Linq.Expressions.Expression]::Lambda($predicateType, $condition, $parameters).Compile()
    }

    foreach ($node in $Ast.FindAll($isWanted, $true)) {
        if ($null -eq $Where -or (& $Where $node)) { $node }
    }
}
