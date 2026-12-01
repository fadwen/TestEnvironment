#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Every usage example the repository shows a reader parses, and every call it makes to this
    module, or to one of its scripts, names parameters that command has (TST-45).

    The examples come from three places: the fenced PowerShell blocks of each README and of
    the help Markdown under docs/TestEnvironment, and the .EXAMPLE sections of the comment-based
    help of every function in the module and of every script. None of them can be run as
    written here, because they reach a tenant, a domain or an org, so each is bound statically
    against the real command instead: a renamed or removed parameter, a typo, or a placeholder
    that does not parse fails here rather than in front of a reader.

    The shared commands (New-TestEnvironment and the rest) declare the parameters of whichever
    provider is connected, so an example is bound once for each provider it could be meant for:
    the provider its own Connect-TestEnvironment line names, or every provider when it names
    none. It passes when the calls bind for at least one of them.
#>

BeforeDiscovery {
    $moduleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent

    # The fenced PowerShell blocks of a Markdown file, with the line each one starts on.
    $getFencedBlock = {
        param([string]$Path)

        $lines = [System.IO.File]::ReadAllLines($Path)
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
                @{ Line = $start; Text = ($buffer -join "`n") }
                continue
            }
            if ($inside) { $buffer.Add($line) }
        }
    }

    # The code of each .EXAMPLE in a file's comment-based help: the lines before the first
    # blank line, without a PS> prompt, which is what Get-Help shows as the command.
    $getHelpExample = {
        param([string]$Path)

        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        $owners = @($ast) + @($ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
                }, $true))
        foreach ($owner in $owners) {
            $help = $owner.GetHelpContent()
            if (-not $help) { continue }
            $name = if ($owner -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $owner.Name } else { '(script)' }
            $number = 0
            foreach ($example in $help.Examples) {
                $number++
                $code = [System.Collections.Generic.List[string]]::new()
                foreach ($line in (($example -replace "`r", '') -split "`n")) {
                    if (-not $line.Trim()) {
                        if ($code.Count -gt 0) { break }
                        continue
                    }
                    $code.Add(($line -replace '^\s*PS[^>]*>\s?', ''))
                }
                @{ Line = $owner.Extent.StartLineNumber; Name = '{0} example {1}' -f $name, $number; Text = ($code -join "`n") }
            }
        }
    }

    $relative = { param([string]$Path) $Path.Substring($moduleRoot.Length + 1).Replace('\', '/') }

    $markdown = @(
        Get-ChildItem -LiteralPath $moduleRoot -Filter 'README.md' -Recurse -File |
            Where-Object { $_.FullName -notmatch '[\\/](\.git|\.github|\.claude|\.agents|out)[\\/]' }
        Get-ChildItem -LiteralPath (Join-Path $moduleRoot 'docs') -Filter '*.md' -Recurse -File
    )
    $script:MarkdownExample = @(
        foreach ($file in $markdown) {
            foreach ($block in (& $getFencedBlock $file.FullName)) {
                @{ Source = & $relative $file.FullName; Line = $block.Line; Text = $block.Text }
            }
        }
    )

    $scriptFolder = foreach ($folder in 'Core', 'Providers', 'Public', 'Build', 'Verify', 'Tests') {
        Join-Path $moduleRoot $folder
    }
    $script:HelpExample = @(
        foreach ($file in (Get-ChildItem -LiteralPath $scriptFolder -Filter '*.ps1' -Recurse -File)) {
            if ($file.Name -like '*.Tests.ps1') { continue }
            foreach ($example in (& $getHelpExample $file.FullName)) {
                @{ Source = & $relative $file.FullName; Line = $example.Line; Name = $example.Name; Text = $example.Text }
            }
        }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) { Import-Module (Join-Path $script:ModuleRoot 'TestEnvironment.psd1') }

    # Binds every call in an example to a command of this module, or to one of its scripts, and
    # returns one line for each parameter that did not bind. It runs inside the module because a
    # private function resolves only there, and a call to a command that does not resolve binds
    # every name it is given without complaint.
    $script:GetBindingFailure = {
        param([string]$Text, [string]$ModuleRoot)

        InModuleScope TestEnvironment -Parameters @{ Text = $Text; ModuleRoot = $ModuleRoot } {
            param($Text, $ModuleRoot)

            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst]
                    }, $true) | Where-Object {
                    $name = $_.GetCommandName()
                    if (-not $name) { return $false }
                    if ($name -like '*.ps1') {
                        return Test-Path -LiteralPath (Join-Path $ModuleRoot $name)
                    }
                    $command = Get-Command -Name $name -CommandType Function -ErrorAction SilentlyContinue
                    $null -ne $command -and $command.ModuleName -eq 'TestEnvironment'
                })
            if ($calls.Count -eq 0) { return }

            # The provider an example is meant for is the one its own connect line names. The
            # shared commands mirror the connected provider's parameters, so without one every
            # provider is tried and the example has to bind for at least one of them.
            $named = @($calls | Where-Object { $_.GetCommandName() -eq 'Connect-TestEnvironment' } | ForEach-Object {
                    $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($_, $true)
                    if ($binding.BoundParameters.ContainsKey('Provider')) { $binding.BoundParameters['Provider'].ConstantValue }
                } | Where-Object { $_ })
            $all = @((Get-Command -Name Connect-TestEnvironment).Parameters['Provider'].Attributes |
                    Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } |
                    ForEach-Object { $_.ValidValues })
            $candidates = if ($named.Count -gt 0) { $named } else { $all }

            $savedProvider = $script:ActiveProvider
            Push-Location -LiteralPath $ModuleRoot
            try {
                $best = $null
                foreach ($provider in $candidates) {
                    $script:ActiveProvider = $provider
                    $failures = @(foreach ($call in $calls) {
                            $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($call, $true)
                            foreach ($key in $binding.BindingExceptions.Keys) {
                                '{0} -{1}: {2}' -f $call.GetCommandName(), $key,
                                $binding.BindingExceptions[$key].BindingException.Message
                            }
                        })
                    if ($failures.Count -eq 0) { return }
                    if ($null -eq $best -or $failures.Count -lt $best.Count) { $best = $failures }
                }
                $best
            } finally {
                Pop-Location
                $script:ActiveProvider = $savedProvider
            }
        }
    }
}

Describe 'Examples in the README files and the help Markdown' -Tag 'Unit', 'Contract' {

    It '<Source> line <Line> parses and binds' -ForEach $script:MarkdownExample {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errors)
        @($errors | ForEach-Object Message) | Should-BeCollection -Count 0

        @(& $script:GetBindingFailure $Text $script:ModuleRoot) | Should-BeCollection -Count 0
    }
}

Describe 'Examples in comment-based help' -Tag 'Unit', 'Contract' {

    It '<Source>, <Name>, parses and binds' -ForEach $script:HelpExample {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errors)
        @($errors | ForEach-Object Message) | Should-BeCollection -Count 0

        @(& $script:GetBindingFailure $Text $script:ModuleRoot) | Should-BeCollection -Count 0
    }
}
