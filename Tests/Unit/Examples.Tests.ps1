#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Every usage example the repository shows a reader parses, names only commands that exist,
    and calls this module and its scripts with parameters they have (TST-45).

    Get-DocumentedExample.ps1 says where the examples come from: the README files, the help
    Markdown, the comment-based help of every function and script, and the about topics. None
    of them can be run as written here, because each reaches a tenant, a domain or an org, so
    each is checked statically instead:

    - no line types a PS> prompt, which Get-Help adds itself (DOC-08);
    - it parses, so a placeholder such as <tenant-guid> fails;
    - every command it names resolves, inside the module so that private functions count, and a
      script path resolves beside the file the example came from or at the module root, so a
      renamed command fails, and so does a description written on the code side of an example;
    - every call to a function of the module or to one of its scripts binds against the real
      command, so a renamed or removed parameter fails;
    - a splat names a hashtable the example writes out, and its keys bind as the parameters they
      stand for, because the binder cannot see into a variable;
    - a call of Join-Path, Split-Path or Where-Object names its parameters (STY-14), as the contract
      test asks of the source, because an example is code that a reader copies.

    The shared commands (New-TestEnvironment and the rest) declare the parameters of whichever
    provider is connected, so an example is bound once for each provider it could be meant for:
    the provider its own Connect-TestEnvironment line names, or every provider when it names
    none. It passes when its calls bind for at least one of them.

    Every example is checked once, in one pass before the tests run, and each test only reads its
    own result: checking inside each test cost about 40 ms an example in Pester's own work.
#>

BeforeDiscovery {
    $moduleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    . (Join-Path -Path $PSScriptRoot -ChildPath 'Get-DocumentedExample.ps1')
    $script:Example = @(
        foreach ($example in (Get-DocumentedExample -ModuleRoot $moduleRoot)) {
            @{
                Source = $example.Source
                Line = $example.Line
                Name = $example.Name
                Key = '{0}|{1}|{2}' -f $example.Source, $example.Line, $example.Name
            }
        }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath 'Get-DocumentedExample.ps1')
    . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers\CommandAst.ps1')
    $examples = @(Get-DocumentedExample -ModuleRoot $script:ModuleRoot)
    $script:ExampleCount = $examples.Count
    $script:KeyCount = @($examples | ForEach-Object { '{0}|{1}|{2}' -f $_.Source, $_.Line, $_.Name } | Sort-Object -Unique).Count

    $script:PositionalCall = @(
        foreach ($example in $examples) {
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($example.Text, [ref]$null, [ref]$null)
            foreach ($found in @(Get-TestPositionalArgument -Ast $ast)) {
                '{0}:{1} ({2}) {3}' -f $example.Source, $example.Line, $example.Name, $found.Text
            }
        }
    )

    # Commands the examples use from modules a host may not have: RSAT on every runner,
    # PSResourceGet on the Windows PowerShell 5.1 one, and PSScriptAnalyzer wherever only Pester
    # was installed for the edition that runs the suite, which is what the 5.1 job installs and
    # what a workstation's Windows PowerShell usually has. Each is a real command of the module
    # named beside it; nothing else is accepted unresolved.
    $external = @{
        'Get-ADDomain' = 'ActiveDirectory'
        'Get-ADObject' = 'ActiveDirectory'
        'Get-ADUser' = 'ActiveDirectory'
        'Get-GPO' = 'GroupPolicy'
        'Get-Secret' = 'Microsoft.PowerShell.SecretManagement'
        'Install-PSResource' = 'Microsoft.PowerShell.PSResourceGet'
        'Invoke-ScriptAnalyzer' = 'PSScriptAnalyzer'
    }

    # Checks every example in one pass inside the module, where a private function resolves, and
    # returns each example's problems by key. A call to a command that does not resolve would
    # bind any parameter name without complaint, which is why resolving comes first.
    # The prompt check is decided here, because the helper that makes it is defined in this file's
    # scope and not inside the module.
    $prompted = @($examples | Where-Object { Test-DocumentedExamplePrompt -Text $_.Text } |
            ForEach-Object { '{0}|{1}|{2}' -f $_.Source, $_.Line, $_.Name })
    # A splat is written out as the parameters its hashtable names, so the binder below checks
    # them; a splat it cannot write out is a problem of its own.
    $splatProblem = @{}
    $checked = foreach ($example in $examples) {
        $expansion = Expand-DocumentedExampleSplat -Text $example.Text
        if ($expansion.Problem.Count -gt 0) {
            $splatProblem['{0}|{1}|{2}' -f $example.Source, $example.Line, $example.Name] = $expansion.Problem
        }
        @{ Source = $example.Source; Line = $example.Line; Name = $example.Name; Text = $expansion.Text }
    }
    $checkArgs = @{
        Example = @($checked)
        ModuleRoot = $script:ModuleRoot
        External = @($external.Keys)
        Prompted = $prompted
        SplatProblem = $splatProblem
    }
    $script:Result = InModuleScope TestEnvironment -Parameters $checkArgs {
        param($Example, $ModuleRoot, $External, $Prompted, $SplatProblem)

        $providers = @((Get-Command -Name Connect-TestEnvironment).Parameters['Provider'].Attributes |
                Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } |
                ForEach-Object { $_.ValidValues })
        $result = @{}
        # Looking a name up searches every module on the path when it is not found, so each name
        # is looked up once.
        $commandOf = @{}
        $stubRoot = Join-Path -Path $ModuleRoot -ChildPath 'Tests\Stubs'
        # A helper's examples may call the functions its own file defines.
        $definedIn = @{}
        $savedProvider = $script:ActiveProvider
        try {
            foreach ($item in $Example) {
                $key = '{0}|{1}|{2}' -f $item.Source, $item.Line, $item.Name
                $problems = [System.Collections.Generic.List[string]]::new()
                if ($SplatProblem.ContainsKey($key)) { $problems.AddRange([string[]]$SplatProblem[$key]) }
                if ($Prompted -contains $key) {
                    $result[$key] = @('Starts a line with a PS> prompt, which Get-Help adds itself (DOC-08)')
                    continue
                }
                $errors = $null
                $ast = [System.Management.Automation.Language.Parser]::ParseInput($item.Text, [ref]$null, [ref]$errors)
                foreach ($parseError in @($errors)) { $problems.Add(('Does not parse: {0}' -f $parseError.Message)) }
                if ($problems.Count -gt 0) {
                    $result[$key] = $problems.ToArray()
                    continue
                }

                $sourcePath = Join-Path -Path $ModuleRoot -ChildPath $item.Source
                $sourceFolder = Split-Path -Path $sourcePath -Parent
                if (-not $definedIn.ContainsKey($item.Source)) {
                    $definedIn[$item.Source] = @()
                    if ($item.Source -like '*.ps1') {
                        $sourceAst = [System.Management.Automation.Language.Parser]::ParseFile($sourcePath, [ref]$null, [ref]$null)
                        $definedIn[$item.Source] = @($sourceAst.FindAll({
                                    param($node)
                                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
                                }, $true) | ForEach-Object { $_.Name })
                    }
                }
                $toBind = [System.Collections.Generic.List[object]]::new()
                foreach ($call in $ast.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.CommandAst]
                        }, $true)) {
                    $name = $call.GetCommandName()
                    # A script block or a variable invoked with & has no name to resolve.
                    if (-not $name) { continue }

                    if ($name -match '[\\/]' -or $name -like '*.ps1') {
                        $base = $null
                        foreach ($folder in $sourceFolder, $ModuleRoot) {
                            if (Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath $name) -PathType Leaf) {
                                $base = $folder
                                break
                            }
                        }
                        if ($base) {
                            $toBind.Add(@{ Call = $call; Location = $base })
                        } else {
                            $problems.Add(('{0}: no such script beside {1} or at the module root' -f $name, $item.Source))
                        }
                        continue
                    }

                    if (-not $commandOf.ContainsKey($name)) {
                        # A suite that ran earlier may have put Tests\Stubs on PSModulePath. A stub is
                        # no evidence of a command, or a name missing from the table would fail only in
                        # the orders where this file runs first.
                        $commandOf[$name] = @(Get-Command -Name $name -ErrorAction SilentlyContinue |
                                Where-Object { -not $_.Module -or -not $_.Module.ModuleBase.StartsWith($stubRoot, 'OrdinalIgnoreCase') })
                    }
                    $command = $commandOf[$name]
                    if ($command.Count -eq 0) {
                        $known = $External -contains $name -or $definedIn[$item.Source] -contains $name
                        if (-not $known) { $problems.Add(('{0}: not a command' -f $name)) }
                        continue
                    }
                    if ($command[0].CommandType -eq 'Function' -and $command[0].ModuleName -eq 'TestEnvironment') {
                        $toBind.Add(@{ Call = $call; Location = $ModuleRoot })
                    }
                }

                if ($toBind.Count -gt 0) {
                    $named = @($toBind | Where-Object { $_.Call.GetCommandName() -eq 'Connect-TestEnvironment' } | ForEach-Object {
                            $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($_.Call, $true)
                            if ($binding.BoundParameters.ContainsKey('Provider')) {
                                $binding.BoundParameters['Provider'].ConstantValue
                            }
                        } | Where-Object { $_ })
                    $candidates = $providers
                    if ($named.Count -gt 0) { $candidates = $named }

                    $best = $null
                    foreach ($provider in $candidates) {
                        $script:ActiveProvider = $provider
                        $failures = @(foreach ($entry in $toBind) {
                                Push-Location -LiteralPath $entry.Location
                                try {
                                    $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($entry.Call, $true)
                                } finally {
                                    Pop-Location
                                }
                                foreach ($parameter in $binding.BindingExceptions.Keys) {
                                    '{0} -{1}: {2}' -f $entry.Call.GetCommandName(), $parameter,
                                    $binding.BindingExceptions[$parameter].BindingException.Message
                                }
                            })
                        if ($null -eq $best -or $failures.Count -lt $best.Count) { $best = $failures }
                        if ($failures.Count -eq 0) { break }
                    }
                    foreach ($failure in $best) { $problems.Add($failure) }
                }

                $result[$key] = $problems.ToArray()
            }
        } finally {
            $script:ActiveProvider = $savedProvider
        }
        $result
    }
}

# Exception to TST-01: this suite tests every documented example in the repository, not one file.
Describe 'Documented examples' -Tag 'Unit', 'Contract' {

    It 'finds the examples, each under a key of its own' {
        $script:ExampleCount | Should-BeGreaterThan 600
        $script:KeyCount | Should-Be $script:ExampleCount
        $script:Result.Count | Should-Be $script:ExampleCount
    }

    It 'puts the command of every help page example in a fenced block under a titled heading' {
        # The suite reads only fenced blocks from the Markdown, so an example written as bare
        # text is never checked, and PlatyPS compiles it as a paragraph (PLT-05).
        $docs = Join-Path -Path $script:ModuleRoot -ChildPath 'docs'
        $unfenced = foreach ($file in (Get-ChildItem -LiteralPath $docs -Filter '*.md' -Recurse -File)) {
            $text = [System.IO.File]::ReadAllText($file.FullName).Replace("`r`n", "`n")
            $sections = [regex]::Split($text, '(?m)^(?=#{2,3} )')
            foreach ($section in $sections) {
                if ($section -notmatch '^### Example') { continue }
                $heading = ($section -split "`n")[0]
                $titled = $heading -cmatch '^### Example \d+: \S'
                $fenced = $section -match '(?m)^```powershell[ \t]*$'
                if (-not ($titled -and $fenced)) { '{0}: {1}' -f $file.Name, $heading }
            }
        }

        @($unfenced) | Should-BeCollection -Count 0
    }

    It '<Source> line <Line> (<Name>) parses, names commands that exist, and binds' -ForEach $script:Example {
        $script:Result.ContainsKey($Key) | Should-BeTrue
        @($script:Result[$Key]) | Should-BeCollection -Count 0
    }

    It 'names the parameters of every Join-Path, Split-Path and Where-Object call in an example' {
        $script:ExampleCount | Should-BeGreaterThan 600

        $script:PositionalCall | Should-BeCollection @()
    }

    It 'writes a splat out as the parameters of its hashtable, so a key that is no parameter fails to bind' {
        $text = "`$query = [ordered]@{ Uri = 'https://a.example/x'; Bogus = 1 }`nTest-Thing -Reference `$r @query"

        $expansion = Expand-DocumentedExampleSplat -Text $text

        $expansion.Problem | Should-BeCollection -Count 0
        $call = ($expansion.Text -split "`n")[1]
        $call | Should-Be "Test-Thing -Reference `$r -Uri:`$('https://a.example/x') -Bogus:`$(1)"
        InModuleScope TestEnvironment -Parameters @{ Call = $call } {
            param($Call)
            $ast = [System.Management.Automation.Language.Parser]::ParseInput(
                $Call.Replace('Test-Thing', 'Test-TestSameOrigin'), [ref]$null, [ref]$null)
            $command = $ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst]
                }, $true)
            $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($command, $true)
            @($binding.BindingExceptions.Keys) | Should-BeCollection @('Bogus')
            $binding.BoundParameters.ContainsKey('Uri') | Should-BeTrue
        }
    }

    It 'reports a splat of anything but a hashtable the example writes out' {
        $cases = @(
            @{ Text = 'Get-Thing @fromElsewhere'; Name = 'fromElsewhere' }
            @{ Text = "`$p = Get-Settings`nGet-Thing @p"; Name = 'p' }
            @{ Text = "`$p = @{ A = 1 }`n`$p = `$other`nGet-Thing @p"; Name = 'p' }
            # Assigned only after the splat, so at run time the splat passes nothing.
            @{ Text = "Get-Thing @p`n`$p = @{ Name = 'a' }"; Name = 'p' }
        )
        $problems = @(foreach ($case in $cases) { (Expand-DocumentedExampleSplat -Text $case.Text).Problem })

        $problems | Should-BeCollection -Count 4
        $problems[0] | Should-BeLikeString '*@fromElsewhere,*hashtable literal*'
        $problems[1] | Should-BeLikeString '*@p,*hashtable literal*'
        $problems[2] | Should-BeLikeString '*@p,*hashtable literal*'
        $problems[3] | Should-BeLikeString '*@p,*hashtable literal*'
    }

    It 'expands each splat from the hashtable assigned before it, not the last in the example' {
        $text = "`$p = @{ Name = 'a' }`nGet-Thing @p`n`$p = @{ Other = 'b' }`nGet-Thing @p"

        $expansion = Expand-DocumentedExampleSplat -Text $text

        $expansion.Problem | Should-BeCollection -Count 0
        $lines = @($expansion.Text -split "`n")
        $lines | Should-BeCollection -Count 4
        $lines[1] | Should-Be "Get-Thing -Name:`$('a')"
        $lines[3] | Should-Be "Get-Thing -Other:`$('b')"
    }

    It 'reports a key <Key> that is not a plain parameter name' -ForEach @(
        @{ Key = "'Display Name'" }
        @{ Key = "'Bad-Key'" }
        @{ Key = '1' }
    ) {
        $text = "`$p = @{ $Key = 'a'; Name = 'b' }`nGet-Thing @p"

        $expansion = Expand-DocumentedExampleSplat -Text $text

        @($expansion.Problem) | Should-BeCollection -Count 1
        $expansion.Problem[0] | Should-BeLikeString "*@p, whose key $Key is not a plain name*"
        ($expansion.Text -split "`n")[1] | Should-Be "Get-Thing -Name:`$('b')"
    }

    It 'returns an about topic line with its prompt, and the prompt check refuses it' {
        $root = Join-Path -Path $TestDrive -ChildPath 'PromptedAbout'
        foreach ($folder in 'docs', 'Core', 'Providers', 'Public', 'Build', 'Verify', 'Tests', 'en-US') {
            $null = New-Item -Path (Join-Path -Path $root -ChildPath $folder) -ItemType Directory -Force
        }
        Set-Content -LiteralPath (Join-Path -Path $root -ChildPath 'TestEnvironment.psd1') -Encoding ascii -Value @(
            "@{ FunctionsToExport = @('Connect-TestEnvironment') }"
        )
        Set-Content -LiteralPath (Join-Path -Path $root -ChildPath 'en-US/about_Prompted.help.txt') -Encoding ascii -Value @(
            'TOPIC'
            '    about_Prompted'
            ''
            '        PS> Connect-TestEnvironment -Provider Okta'
        )

        $found = @(Get-DocumentedExample -ModuleRoot $root)

        $found | Should-BeCollection -Count 1
        $found[0].Source | Should-Be 'en-US/about_Prompted.help.txt'
        $found[0].Line | Should-Be 4
        $found[0].Text | Should-Be 'PS> Connect-TestEnvironment -Provider Okta'
        Test-DocumentedExamplePrompt -Text $found[0].Text | Should-BeTrue
        Test-DocumentedExamplePrompt -Text 'Connect-TestEnvironment -Provider Okta' | Should-BeFalse
    }
}
