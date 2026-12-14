<#
.SYNOPSIS
Gets every usage example the repository shows a reader.

.DESCRIPTION
Defines Get-DocumentedExample, which Examples.Tests.ps1 dot-sources twice: at discovery, to make
one test per example, and before the tests run, to check every example in one pass. Each example
is a hashtable with Source (the file, relative to the module root), Line, Name and Text. Also
defines Expand-DocumentedExampleSplat, which writes a splat out as the parameters its hashtable
names so they can be bound, and Test-DocumentedExamplePrompt, the one place the suite decides
that an example types a prompt.

The examples are the fenced PowerShell blocks of every README.md and of the Markdown under docs,
the .EXAMPLE sections of the comment-based help of every function and script under Core,
Providers, Public, Build, Verify and Tests, and each line of an about topic under en-US that calls
a command the module exports.

.EXAMPLE
. ./Tests/Unit/Get-DocumentedExample.ps1; Get-DocumentedExample -ModuleRoot (Get-Location).Path

Lists every documented example of the module in the current folder.

.INPUTS
None.

.OUTPUTS
System.Collections.Hashtable.
#>

# The README walk below leaves out a checkout nested in the repository, as the contract tests do.
. (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/RepositoryFile.ps1')


function Get-DocumentedExample {
    <#
    .SYNOPSIS
    Gets every usage example the repository shows a reader.

    .DESCRIPTION
    Reads the README files, the help Markdown, the comment-based help of every function and script,
    and the about topics, and emits one hashtable for each example: Source, Line, Name and Text.
    The code of a comment-based example is the lines before its first blank line, which is what
    Get-Help shows as the command. From every source, a prompt typed in front of the command is
    kept as written, so Test-DocumentedExamplePrompt can refuse it: Get-Help adds its own
    (DOC-08).

    .PARAMETER ModuleRoot
    The root folder of the module, the folder that holds TestEnvironment.psd1.

    .EXAMPLE
    Get-DocumentedExample -ModuleRoot $moduleRoot | Measure-Object

    Counts the documented examples.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$ModuleRoot
    )

    $relative = { param([string]$Path) $Path.Substring($ModuleRoot.Length + 1).Replace('\', '/') }
    $excluded = '[\\/](\.git|\.github|\.claude|\.agents|out)[\\/]'

    # The fenced PowerShell blocks of README files and of the help Markdown.
    $markdown = @(
        Get-TestRepositoryFile -RepositoryRoot $ModuleRoot -Filter 'README.md' |
            Where-Object { $_.FullName -notmatch $excluded }
        Get-ChildItem -LiteralPath (Join-Path -Path $ModuleRoot -ChildPath 'docs') -Filter '*.md' -Recurse -File
    )
    foreach ($file in $markdown) {
        $lines = [System.IO.File]::ReadAllLines($file.FullName)
        $inside = $false
        $start = 0
        $buffer = $null
        for ($index = 0; $index -lt $lines.Count; $index++) {
            $line = $lines[$index]
            if (-not $inside -and $line -match '^\s*```powershell\s*$') {
                $inside = $true
                $start = $index + 2
                $buffer = [System.Collections.Generic.List[string]]::new()
                continue
            }
            if ($inside -and $line -match '^\s*```\s*$') {
                $inside = $false
                @{ Source = & $relative $file.FullName; Line = $start; Name = 'block'; Text = ($buffer -join "`n") }
                continue
            }
            if ($inside) { $buffer.Add($line) }
        }
    }

    # The .EXAMPLE sections of comment-based help, of functions and of whole scripts.
    $scriptFolder = foreach ($folder in 'Core', 'Providers', 'Public', 'Build', 'Verify', 'Tests') {
        Join-Path -Path $ModuleRoot -ChildPath $folder
    }
    foreach ($file in (Get-ChildItem -LiteralPath $scriptFolder -Filter '*.ps1' -Recurse -File)) {
        if ($file.Name -like '*.Tests.ps1') { continue }
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
        $owners = @($ast) + @($ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
                }, $true))
        foreach ($owner in $owners) {
            $help = $owner.GetHelpContent()
            if (-not $help) { continue }
            $ownerName = '(script)'
            if ($owner -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $ownerName = $owner.Name }
            $number = 0
            foreach ($example in $help.Examples) {
                $number++
                $code = [System.Collections.Generic.List[string]]::new()
                foreach ($line in (($example -replace "`r", '') -split "`n")) {
                    if (-not $line.Trim()) {
                        if ($code.Count -gt 0) { break }
                        continue
                    }
                    $code.Add($line)
                }
                @{
                    Source = & $relative $file.FullName
                    Line = $owner.Extent.StartLineNumber
                    Name = '{0} example {1}' -f $ownerName, $number
                    Text = ($code -join "`n")
                }
            }
        }
    }

    # The about topics have no fences. Their prose is indented four spaces and their code eight,
    # so each line indented eight or more that starts with an exported command is an example. A
    # prompt in front of the command does not hide it: the line is returned as written, so the
    # suite refuses the prompt rather than never seeing the example.
    $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $ModuleRoot -ChildPath 'TestEnvironment.psd1')
    $exported = @($manifest.FunctionsToExport)
    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path -Path $ModuleRoot -ChildPath 'en-US') -Filter 'about_*.help.txt' -File)) {
        $lines = [System.IO.File]::ReadAllLines($file.FullName)
        for ($index = 0; $index -lt $lines.Count; $index++) {
            if ($lines[$index] -notmatch '^ {8}') { continue }
            $firstWord = (($lines[$index].Trim() -replace '^PS[^>]*>\s*', '') -split '\s+')[0]
            if ($exported -notcontains $firstWord) { continue }
            @{ Source = & $relative $file.FullName; Line = $index + 1; Name = 'line'; Text = $lines[$index].Trim() }
        }
    }
}


function Expand-DocumentedExampleSplat {
    <#
    .SYNOPSIS
    Writes each splat of an example out as the parameters its hashtable names.

    .DESCRIPTION
    The static parameter binder cannot see into a splatted variable, so a call written with
    @parameters would bind any key without complaint. An example that splats therefore has to
    define the hashtable itself, as a literal; this replaces each @name with -Key:$(value) for
    every key of the literal last assigned to $name before that splat, so the binder checks the
    keys as parameters. A splat of anything else, a splat of a variable assigned only after it,
    and a key that is not a plain parameter name, is returned as a problem. Text
    that does not parse is returned unchanged with no problem, because the caller reports that.

    .PARAMETER Text
    The example's code, as Get-DocumentedExample returns it.

    .EXAMPLE
    Expand-DocumentedExampleSplat -Text "`$p = @{ Name = 'x' }`nGet-Thing @p"

    Returns a Text in which the call reads Get-Thing -Name:$('x'), and no Problem.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable. Text, the expanded code, and Problem, an array of strings.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )

    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$parseErrors)
    if (@($parseErrors).Count -gt 0) {
        return @{ Text = $Text; Problem = @() }
    }

    # Every assignment to each variable, in the order the example makes them: the hashtable literal
    # assigned, or $null when the value was not one, and where the assignment ends.
    $tables = @{}
    $assignments = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst]
        }, $true)
    foreach ($assignment in ($assignments | Sort-Object -Property { $_.Extent.StartOffset })) {
        if ($assignment.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
        $expression = $null
        $right = $assignment.Right
        if ($right -is [System.Management.Automation.Language.CommandExpressionAst]) {
            $expression = $right.Expression
        } elseif ($right -is [System.Management.Automation.Language.PipelineAst] -and
            $right.PipelineElements.Count -eq 1 -and
            $right.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]) {
            $expression = $right.PipelineElements[0].Expression
        }
        if ($expression -is [System.Management.Automation.Language.ConvertExpressionAst]) {
            $expression = $expression.Child
        }
        $table = $null
        if ($expression -is [System.Management.Automation.Language.HashtableAst]) { $table = $expression }
        $variable = $assignment.Left.VariablePath.UserPath
        if (-not $tables.ContainsKey($variable)) {
            $tables[$variable] = [System.Collections.Generic.List[object]]::new()
        }
        $tables[$variable].Add(@{ End = $assignment.Extent.EndOffset; Table = $table })
    }

    $problems = [System.Collections.Generic.List[string]]::new()
    $splats = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.VariableExpressionAst] -and $node.Splatted
        }, $true)
    # Replaced from the end, so each earlier extent still points at its own text.
    $expanded = $Text
    foreach ($splat in ($splats | Sort-Object -Property { $_.Extent.StartOffset } -Descending)) {
        $name = $splat.VariablePath.UserPath
        $start = $splat.Extent.StartOffset
        # The example runs top to bottom, so the value a splat passes is the one last assigned
        # before it, not the last one anywhere in the text.
        $table = $null
        if ($tables.ContainsKey($name)) {
            foreach ($assigned in $tables[$name]) {
                if ($assigned.End -le $start) { $table = $assigned.Table }
            }
        }
        if ($null -eq $table) {
            $problems.Add(('Splats @{0}, which the example does not define as a hashtable literal' -f $name))
            continue
        }
        $parameters = foreach ($pair in $table.KeyValuePairs) {
            $key = $pair.Item1
            # A quoted key is a string constant too, and 'Display Name' would expand to a parameter
            # and a stray positional argument, so the key's text is checked as well as its type.
            $isPlainName = $key -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $key.Value -match '^[A-Za-z_][A-Za-z0-9_]*$'
            if (-not $isPlainName) {
                $problems.Add(('Splats @{0}, whose key {1} is not a plain name' -f $name, $key.Extent.Text))
                continue
            }
            '-{0}:$({1})' -f $key.Value, $pair.Item2.Extent.Text
        }
        $before = $expanded.Substring(0, $start)
        $after = $expanded.Substring($splat.Extent.EndOffset)
        $expanded = $before + (@($parameters) -join ' ') + $after
    }

    @{ Text = $expanded; Problem = $problems.ToArray() }
}


function Test-DocumentedExamplePrompt {
    <#
    .SYNOPSIS
    Tests whether an example types a PS> prompt on any of its lines.

    .DESCRIPTION
    Get-Help adds its own prompt to an example, so one typed in the help is printed twice and a
    copied line does not run (DOC-08). The prompt is tested by name rather than left to the
    parser, because PS> command parses as a command named PS redirected to a file.

    .PARAMETER Text
    The example's code, as Get-DocumentedExample returns it.

    .EXAMPLE
    Test-DocumentedExamplePrompt -Text 'PS> Get-TestEnvironmentRuntime'

    Returns $true.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )

    $Text -match '(?m)^\s*PS[^>\r\n]*>'
}
