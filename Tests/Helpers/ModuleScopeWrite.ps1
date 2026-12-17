function Test-TestModuleScopeBlock {
    <#
    .SYNOPSIS
    Tells whether a piece of a test file runs in the module's scope.

    .DESCRIPTION
    Walks up from the node and answers true when it sits in the script block of InModuleScope,
    or of a command given -ModuleName, such as a Mock whose body Pester runs inside the module.
    A $script: variable assigned there is the module's, and stays after the test.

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
        if ($parent -is [System.Management.Automation.Language.CommandAst]) {
            if ($parent.GetCommandName() -eq 'InModuleScope') {
                return $true
            }
            foreach ($element in $parent.CommandElements) {
                if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and
                    $element.ParameterName -eq 'ModuleName') {
                    return $true
                }
            }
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
    Emits one object for each assignment to a $script: variable, typed or not, each increment
    or decrement of one, which creates it as well, and each Set-Variable or New-Variable with
    -Scope Script, that runs in the module's scope: inside
    InModuleScope or in the script block of a command given -ModuleName. The suite shares one
    import of the module across its files, so such a variable is met by whichever file runs
    next. A name given to Set-Variable or New-Variable as an expression cannot be read and is
    not listed.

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

    $writes = $Ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -or
            ($node -is [System.Management.Automation.Language.UnaryExpressionAst] -and
                $node.TokenKind -in 'PlusPlus', 'MinusMinus', 'PostfixPlusPlus', 'PostfixMinusMinus') -or
            ($node -is [System.Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -in 'Set-Variable', 'New-Variable')
        }, $true)
    foreach ($write in $writes) {
        $name = $null
        if ($write -is [System.Management.Automation.Language.AssignmentStatementAst] -or
            $write -is [System.Management.Automation.Language.UnaryExpressionAst]) {
            if ($write -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                $target = $write.Left
            } else {
                $target = $write.Child
            }
            while ($target -is [System.Management.Automation.Language.ConvertExpressionAst]) {
                $target = $target.Child
            }
            if ($target -is [System.Management.Automation.Language.VariableExpressionAst] -and
                $target.VariablePath.IsScript) {
                $name = $target.VariablePath.UserPath -replace '^script:', ''
            }
        } else {
            $bound = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($write, $true)
            $scope = $bound.BoundParameters['Scope']
            $nameArgument = $bound.BoundParameters['Name']
            if ($null -ne $scope -and $null -ne $nameArgument -and
                $scope.Value -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $scope.Value.Value -eq 'Script' -and
                $nameArgument.Value -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $name = $nameArgument.Value.Value
            }
        }
        if ($null -eq $name -or -not (Test-TestModuleScopeBlock -Node $write)) {
            continue
        }
        [PSCustomObject]@{
            Name = $name
            Line = $write.Extent.StartLineNumber
        }
    }
}


function Get-TestModuleScopeCleanup {
    <#
    .SYNOPSIS
    Lists the module variables a test file removes once its tests have run.

    .DESCRIPTION
    Emits each name given as a constant to Remove-Variable with -Scope Script inside an
    AfterAll at the top of the file, outside every Describe and Context, which Pester runs
    after the last test of the file. A removal anywhere else may run before a later test of the
    same file writes the variable again, and is not counted.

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
            $bound = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($removal, $true)
            $scope = $bound.BoundParameters['Scope']
            $nameArgument = $bound.BoundParameters['Name']
            if ($null -eq $scope -or $null -eq $nameArgument -or
                -not ($scope.Value -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                    $scope.Value.Value -eq 'Script')) {
                continue
            }
            $constants = $nameArgument.Value.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.StringConstantExpressionAst]
                }, $true)
            foreach ($constant in $constants) {
                $constant.Value
            }
        }
    }
}
