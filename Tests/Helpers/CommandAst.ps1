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
    Finds the script blocks a command call is given and the splats it cannot read.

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
    and it is read the same way. A splat whose table cannot be found is emitted too, because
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
                $values.Add('@{0} (table not found)' -f $splat.Name)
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
