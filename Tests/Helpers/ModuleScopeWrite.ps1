function Get-TestScriptScopeWrite {
    <#
    .SYNOPSIS
    Gives the script-scope variables a node of a syntax tree writes, if any.

    .DESCRIPTION
    The one reading of a $script: write for the test contracts, so that the contract on what a
    test file leaves in the module and the contract on provider connections agree on what a
    write is. A node writes when it is an assignment to $script:<name>, typed or not; an
    increment or decrement of one, which creates it as well; or a call of Set-Variable,
    New-Variable, Remove-Variable or Clear-Variable bound with -Scope Script. The command's
    names are read from the constants given to -Name; a name given as an expression cannot be
    read and is not listed.

    .PARAMETER Node
    The node to read. Any other kind of node writes nothing.

    .EXAMPLE
    $ast.FindAll({ $true }, $true) | ForEach-Object { Get-TestScriptScopeWrite -Node $_ }

    Lists every script-scope write in a file.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.PSCustomObject. Name and Kind: Assign, Step, Set, New, Remove
    or Clear.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Node
    )

    $target = $null
    $kind = $null
    if ($Node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
        $target = $Node.Left
        $kind = 'Assign'
    } elseif ($Node -is [System.Management.Automation.Language.UnaryExpressionAst] -and
        $Node.TokenKind -in 'PlusPlus', 'MinusMinus', 'PostfixPlusPlus', 'PostfixMinusMinus') {
        $target = $Node.Child
        $kind = 'Step'
    }
    if ($null -ne $kind) {
        # A cast and a type constraint both wrap the variable.
        while ($target -is [System.Management.Automation.Language.AttributedExpressionAst]) {
            $target = $target.Child
        }
        if ($target -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $target.VariablePath.IsScript) {
            [PSCustomObject]@{
                Name = $target.VariablePath.UserPath -replace '^script:', ''
                Kind = $kind
            }
        }
        return
    }

    if ($Node -isnot [System.Management.Automation.Language.CommandAst]) { return }
    $commandName = $Node.GetCommandName()
    if ($commandName -notin 'Set-Variable', 'New-Variable', 'Remove-Variable', 'Clear-Variable') { return }
    $bound = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($Node, $true)
    $scope = $bound.BoundParameters['Scope']
    $nameArgument = $bound.BoundParameters['Name']
    if ($null -eq $scope -or $null -eq $nameArgument -or
        -not ($scope.Value -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
            $scope.Value.Value -eq 'Script')) {
        return
    }
    $constants = @($nameArgument.Value.FindAll({
                param($child)
                $child -is [System.Management.Automation.Language.StringConstantExpressionAst]
            }, $true))
    foreach ($constant in $constants) {
        [PSCustomObject]@{
            Name = $constant.Value
            Kind = ($commandName -split '-')[0]
        }
    }
}


function Test-TestModuleScopeBlock {
    <#
    .SYNOPSIS
    Tells whether a piece of a test file runs in the module's scope.

    .DESCRIPTION
    Walks up from the node and answers true when it sits in the script block of InModuleScope.
    A $script: variable assigned there is the module's, and stays after the test. The body of a
    Mock declared there runs in the module too. A Mock declared in the file, with -ModuleName or
    without, does not: on Pester 6 its body writes $script: into the test file's own scope, so
    it is not counted.

    .PARAMETER Node
    The node of the test file's syntax tree.

    .EXAMPLE
    Test-TestModuleScopeBlock -Node $assignment

    Returns true for an assignment written inside InModuleScope TestEnvironment { }.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Node
    )

    $parent = $Node.Parent
    while ($null -ne $parent) {
        if ($parent -is [System.Management.Automation.Language.CommandAst] -and
            $parent.GetCommandName() -eq 'InModuleScope') {
            return $true
        }
        $parent = $parent.Parent
    }
    $false
}


function Get-TestModuleScopeWrite {
    <#
    .SYNOPSIS
    Lists the variables a test file writes into the module's scope.

    .DESCRIPTION
    Emits one object for each write Get-TestScriptScopeWrite reads, other than a removal or a
    clearing, that runs in the module's scope: inside InModuleScope. The suite shares one import
    of the module across its files, so such a variable is met by whichever file runs next.

    .PARAMETER Ast
    The syntax tree of the test file.

    .EXAMPLE
    Get-TestModuleScopeWrite -Ast $ast

    Lists Name and Line for each module-scope write in the file.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.PSCustomObject. Name and Line.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $nodes = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -or
            $node -is [System.Management.Automation.Language.UnaryExpressionAst] -or
            $node -is [System.Management.Automation.Language.CommandAst]
        }, $true)
    foreach ($node in $nodes) {
        $writes = @(Get-TestScriptScopeWrite -Node $node | Where-Object { $_.Kind -notin 'Remove', 'Clear' })
        if ($writes.Count -eq 0 -or -not (Test-TestModuleScopeBlock -Node $node)) {
            continue
        }
        foreach ($write in $writes) {
            [PSCustomObject]@{
                Name = $write.Name
                Line = $node.Extent.StartLineNumber
            }
        }
    }
}


function Get-TestModuleScopeCleanup {
    <#
    .SYNOPSIS
    Lists the module variables a test file removes once its tests have run.

    .DESCRIPTION
    Emits each name given as a constant to Remove-Variable with -Scope Script inside
    InModuleScope, inside an AfterAll at the top of the file, outside every Describe and
    Context, which Pester runs after the last test of the file. A removal anywhere else either
    leaves the module's variable or may run before a later test of the same file writes it
    again, and is not counted.

    .PARAMETER Ast
    The syntax tree of the test file.

    .EXAMPLE
    Get-TestModuleScopeCleanup -Ast $ast

    Lists the names the file's top-level AfterAll removes.

    .INPUTS
    None.

    .OUTPUTS
    System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.Ast]$Ast
    )

    $topLevel = @($Ast.FindAll({
                param($node)
                if (-not ($node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -eq 'AfterAll')) {
                    return $false
                }
                $parent = $node.Parent
                while ($null -ne $parent) {
                    if ($parent -is [System.Management.Automation.Language.CommandAst]) {
                        return $false
                    }
                    $parent = $parent.Parent
                }
                $true
            }, $true))

    foreach ($afterAll in $topLevel) {
        $removals = $afterAll.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Remove-Variable'
            }, $true)
        foreach ($removal in $removals) {
            # Outside InModuleScope the call removes the test file's own variable and leaves the
            # module's.
            if (-not (Test-TestModuleScopeBlock -Node $removal)) { continue }
            Get-TestScriptScopeWrite -Node $removal | ForEach-Object { $_.Name }
        }
    }
}
