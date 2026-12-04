<#
.SYNOPSIS
Gets every usage example the repository shows a reader.

.DESCRIPTION
Defines Get-DocumentedExample, which Examples.Tests.ps1 dot-sources twice: at discovery, to make
one test per example, and before the tests run, to check every example in one pass. Each example
is a hashtable with Source (the file, relative to the module root), Line, Name and Text. Also
defines Test-DocumentedExamplePrompt, the one place the suite decides that an example types a
prompt.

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
        Get-ChildItem -LiteralPath $ModuleRoot -Filter 'README.md' -Recurse -File |
            Where-Object { $_.FullName -notmatch $excluded }
        Get-ChildItem -LiteralPath (Join-Path $ModuleRoot 'docs') -Filter '*.md' -Recurse -File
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
        Join-Path $ModuleRoot $folder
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
    $manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $ModuleRoot 'TestEnvironment.psd1')
    $exported = @($manifest.FunctionsToExport)
    foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $ModuleRoot 'en-US') -Filter 'about_*.help.txt' -File)) {
        $lines = [System.IO.File]::ReadAllLines($file.FullName)
        for ($index = 0; $index -lt $lines.Count; $index++) {
            if ($lines[$index] -notmatch '^ {8}') { continue }
            $firstWord = (($lines[$index].Trim() -replace '^PS[^>]*>\s*', '') -split '\s+')[0]
            if ($exported -notcontains $firstWord) { continue }
            @{ Source = & $relative $file.FullName; Line = $index + 1; Name = 'line'; Text = $lines[$index].Trim() }
        }
    }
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
