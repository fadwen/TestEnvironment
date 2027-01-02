#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Contract tests for the module itself - manifest, exports and layout.

    Each corresponds to a defect that shows up in modules of this shape: a function exported
    from the root module but absent from the manifest, which exports nothing and fails only
    when somebody calls it; two files holding three functions between them; a private helper
    that shadows a cmdlet. They are cheap, they need no tenant, and they catch the class of
    mistake that is invisible until the module is in use.

    These assertions are provider-agnostic and live at the root of the test tree. Anything true
    of only one provider - the shape of its seed data, the objects it can create - belongs
    under Providers/<name>, beside the provider it describes.

    There are no stubs to load. This module declares no RequiredModules and calls nothing
    absent from a stock host, so it imports on a bare CI runner as-is.
#>

BeforeDiscovery {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent

    # Every folder that may hold function files, including each provider's own. Discovered
    # rather than listed, so a provider added later is covered by these assertions the moment
    # its folder exists rather than whenever somebody remembers to name it here.
    $script:FunctionFolder = @(
        (Join-Path -Path $script:ModuleRoot -ChildPath 'Core')
        (Join-Path -Path $script:ModuleRoot -ChildPath 'Public')
        foreach ($provider in (Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -Directory -ErrorAction SilentlyContinue)) {
            (Join-Path -Path $provider.FullName -ChildPath 'Private')
            (Join-Path -Path $provider.FullName -ChildPath 'Public')
        }
    ) | Where-Object { Test-Path -LiteralPath $_ }

    # Built at discovery time so each file gets its own -ForEach case and a failure names the
    # file rather than burying it in one aggregate assertion. The path is carried rather than
    # the bare file name, because a name no longer identifies a file uniquely once providers
    # exist, and a failure that cannot be traced to one file is half a result.
    $script:FunctionFile = @(
        Get-ChildItem -Path $script:FunctionFolder -Filter *.ps1 -ErrorAction SilentlyContinue |
            ForEach-Object {
                @{
                    Name = $_.FullName.Substring($script:ModuleRoot.Length).TrimStart('\', '/')
                    FullName = $_.FullName
                    BaseName = $_.BaseName
                }
            }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:Manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'

    # The forced import below replaces the module, and with it whatever the files that ran before
    # this one left in its scope. They are judged here first, as Invoke-UnitTest.ps1 judges the
    # files that run after it, so a leftover is found whatever the order of the run.
    . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/UnitTestGate.ps1')
    $script:StateBeforeImport = $null
    $loadedModule = @(Get-Module -Name TestEnvironment)
    if ($loadedModule.Count -gt 0) {
        $script:StateBeforeImport = Get-UnitTestModuleStateCheck -ManifestPath $script:Manifest -Module (
            $loadedModule[0])
    }

    Import-Module $script:Manifest -Force

    . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/CommandAst.ps1')

    # The parameters a command call binds, resolved against the loaded command the way
    # PowerShell would bind them: by position, by abbreviation and as -Name:value. Parameters
    # maps each bound name to its binding, whose ConstantValue holds a literal argument.
    # IsSplatted says the call passes a table whose keys cannot be read from the call.
    $script:BindCall = {
        param([System.Management.Automation.Language.CommandAst]$Call)
        $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($Call, $true)
        $splats = @($Call.CommandElements | Where-Object {
                $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted })
        $parameters = @{}
        foreach ($entry in $binding.BoundParameters.GetEnumerator()) {
            $parameters[$entry.Key] = $entry.Value
        }
        [PSCustomObject]@{
            Parameters = $parameters
            IsSplatted = $splats.Count -gt 0
        }
    }

    # One parsed script, in the one shape every list of source below holds. File is the name,
    # which the tests that allow a named file compare with; Path is the path from the repository
    # root, which tells apart the files that share a name, such as each provider's Initialize.ps1.
    $script:ReadSource = {
        param($File)
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $File.FullName, [ref]$null, [ref]$parseErrors)
        [PSCustomObject]@{
            File = $File.Name
            Path = $File.FullName.Substring($script:ModuleRoot.Length + 1)
            FullName = $File.FullName
            Ast = $ast
            Errors = @($parseErrors)
        }
    }

    # The module's source, parsed once for the tests that read it as source.
    $script:ModuleSource = @(
        foreach ($folder in 'Core', 'Public', 'Providers') {
            $folderPath = Join-Path -Path $script:ModuleRoot -ChildPath $folder
            foreach ($file in Get-ChildItem -Path $folderPath -Filter *.ps1 -Recurse) {
                & $script:ReadSource $file
            }
        }
    )

    # The scripts that ship or build the module and are not its source: the root module and the
    # Build and Verify scripts. The tests whose scope is "every script but the tests" read this
    # with $script:ModuleSource.
    $script:ScriptSource = @(
        & $script:ReadSource (
            Get-Item -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1'))
        foreach ($folder in 'Build', 'Verify') {
            $folderPath = Join-Path -Path $script:ModuleRoot -ChildPath $folder
            foreach ($file in Get-ChildItem -LiteralPath $folderPath -Filter *.ps1 -Recurse) {
                & $script:ReadSource $file
            }
        }
    )

    # The test files and their helpers, for the tests whose scope is every script in the
    # repository.
    $script:TestSource = @(
        $testFolder = Join-Path -Path $script:ModuleRoot -ChildPath 'Tests'
        foreach ($file in Get-ChildItem -LiteralPath $testFolder -Filter *.ps1 -Recurse) {
            & $script:ReadSource $file
        }
    )

    # Every file parsed above, by its full path. A test that walks files of its own asks
    # GetParsed for each, and reads the tree parsed here instead of parsing the file again: the
    # suite's time grows with the size of the source it reads, so each parse a test repeats is
    # paid once for every shipped file (#389). A file outside the lists, such as a stub module,
    # is parsed on its first request and kept. The trees are only read, never changed.
    $script:ParsedSource = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($source in @($script:ModuleSource) + @($script:ScriptSource) + @($script:TestSource)) {
        $script:ParsedSource[$source.FullName] = $source
    }
    $script:GetParsed = {
        param([string]$FullName)
        if (-not $script:ParsedSource.ContainsKey($FullName)) {
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile(
                $FullName, [ref]$null, [ref]$parseErrors)
            $script:ParsedSource[$FullName] = [PSCustomObject]@{
                FullName = $FullName
                Ast = $ast
                Errors = @($parseErrors)
            }
        }
        $script:ParsedSource[$FullName]
    }

    # Every function the module's source defines whose name matches, with its provider.
    $script:GetModuleFunction = {
        param([string]$NamePattern)
        $isFunction = { param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }
        foreach ($source in $script:ModuleSource) {
            foreach ($name in @($source.Ast.FindAll($isFunction, $false).Name) -match $NamePattern) {
                $isInProvider = $source.Path -match '^Providers[\\/]([^\\/]+)[\\/]'
                [PSCustomObject]@{ Name = $name; Provider = if ($isInProvider) { $Matches[1] } }
            }
        }
    }

    # Every Describe in the tests, with its name and its tags.
    $script:GetTestSuite = {
        $isDescribe = {
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Describe'
        }
        $isString = { param($node) $node -is [System.Management.Automation.Language.StringConstantExpressionAst] }
        foreach ($source in $script:TestSource) {
            foreach ($describe in $source.Ast.FindAll($isDescribe, $true)) {
                $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($describe, $true)
                $tag = $binding.BoundParameters['Tag']
                [PSCustomObject]@{
                    Name = [string]$describe.CommandElements[1].Value
                    Tags = @(if ($null -ne $tag) { $tag.Value.FindAll($isString, $true) | ForEach-Object { $_.Value } })
                }
            }
        }
    }

    # Every function the module defines, read from its source rather than listed by a naming
    # pattern, so a provider's functions are known the moment its folder exists. The seed-data
    # generators under Tools are scripts the module does not load, and a function written inside
    # a script block belongs to that block, so neither counts.
    $script:ModuleFunctionName = [System.Collections.Generic.HashSet[string]]::new(
        [StringComparer]::OrdinalIgnoreCase)
    foreach ($source in $script:ModuleSource) {
        if ($source.FullName -match '[\\/]Tools[\\/]') {
            continue
        }
        foreach ($definition in $source.Ast.FindAll({
                    param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
                }, $false)) {
            $null = $script:ModuleFunctionName.Add($definition.Name)
        }
    }

    # A name of a command the module defines and does not export, matched as a whole name and
    # in any letter case, since command names are not case-sensitive. The tests that keep such
    # names out of what a user reads share it. Every function counts here, a nested one and a
    # generator's under Tools too: none of them can be run by a user.
    $exported = @((Get-Module -Name TestEnvironment).ExportedFunctions.Keys)
    $defined = @(
        foreach ($source in $script:ModuleSource) {
            (Find-TestAstNode -Ast $source.Ast -Type FunctionDefinitionAst).Name
        }
    )
    $unexported = @($defined | Where-Object { $exported -notcontains $_ } | Sort-Object -Unique)
    # Guards against a pattern that would match nothing: an empty list, or one the import or
    # the parse left short.
    $unexported.Count | Should-BeGreaterThan 200
    ($unexported -contains 'Connect-OktaEnvironment') | Should-BeTrue
    $alternation = ($unexported | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $script:NamesUnexported = [regex]::new(
        "(?<![\w-])($alternation)(?![\w-])",
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

    # Every call of a command that runs its blocks away from this session - a job or a worker -
    # in the module's source, with the blocks it is given, on the call or in a splatted table, and
    # the splats whose table could not be found. -Ast reads one parsed source instead, for the test
    # of the readers themselves.
    $script:FindIsolatedCall = {
        param(
            [string]$CommandName,
            [System.Management.Automation.Language.Ast]$Ast
        )

        $sources = $script:ModuleSource
        if ($Ast) {
            $sources = @([PSCustomObject]@{ File = 'source'; Ast = $Ast })
        }

        foreach ($source in $sources) {
            foreach ($call in Find-TestAstNode -Ast $source.Ast -Type CommandAst) {
                if ($call.GetCommandName() -ne $CommandName) {
                    continue
                }
                $given = Get-TestCommandScriptBlock -Command $call -Scope $source.Ast
                [PSCustomObject]@{
                    File = $source.Path
                    Line = $call.Extent.StartLineNumber
                    Blocks = @($given.Blocks)
                    Unread = @($given.Unread)
                }
            }
        }
    }

    # Every throw and Write-Error that could have been $PSCmdlet.ThrowTerminatingError(). A block that
    # runs in the function, such as one given to ForEach-Object, has the function's $PSCmdlet. Only the
    # body of a job or of a worker runs where there is none.
    $script:FindOwnError = {
        param([System.Management.Automation.Language.Ast]$Ast)

        $isolated = @(
            foreach ($commandName in 'Start-Job', 'Invoke-TestParallel') {
                foreach ($call in @(& $script:FindIsolatedCall -CommandName $commandName -Ast $Ast)) {
                    $call.Blocks
                }
            }
        )
        foreach ($node in Find-TestAstNode -Ast $Ast -Type ThrowStatementAst, CommandAst -Where {
                param($candidate)
                $candidate -is [System.Management.Automation.Language.ThrowStatementAst] -or
                ($candidate -is [System.Management.Automation.Language.CommandAst] -and
                    $candidate.GetCommandName() -eq 'Write-Error')
            }) {
            $parent = $node.Parent
            while ($null -ne $parent -and -not ($isolated -contains $parent)) { $parent = $parent.Parent }
            if ($null -eq $parent) { $node }
        }
    }

    # The properties that hold the text of an error. Each test below adds the ones that the module's own
    # objects have: $script:FindMessageProperty finds them by the value that they are given.
    $script:MessageProperty = @('Message', 'Summary', 'Error')

    # The assignments to a variable that stand before it in the same function, or in the file outside one.
    $script:GetAssignedValue = {
        param([System.Management.Automation.Language.VariableExpressionAst]$Variable)
        $scope = $Variable.Parent
        while ($null -ne $scope.Parent -and
            $scope -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
            $scope = $scope.Parent
        }
        Find-TestAstNode -Ast $scope -Type AssignmentStatementAst -Where {
            param($node)
            $node.Left.Extent.Text -eq $Variable.Extent.Text -and
            $node.Extent.EndOffset -le $Variable.Extent.StartOffset
        } | ForEach-Object { $_.Right }
    }

    # Whether a value is the text of an error that Get-TestErrorMessage does not quote: it reads one of the
    # properties above, or is a variable that was given such a value. One variable is followed, and not
    # the one behind it.
    $script:HoldsMessage = {
        param([System.Management.Automation.Language.Ast]$Text, [switch]$InVariable)
        # Not the number of errors, as in @($result.Errors).Count.
        $pattern = '\.({0})\b(?!\)*\.Count\b)' -f ($script:MessageProperty -join '|')
        if (($Text.Extent.Text -replace 'Get-TestErrorMessage\b[^()]*') -match $pattern) { return $true }
        if ($InVariable) { return $false }
        $variable = $Text
        if ($Text -is [System.Management.Automation.Language.SubExpressionAst] -and
            $Text.SubExpression.Statements.Count -eq 1) {
            $variable = $Text.SubExpression.Statements[0].Find({
                    param($node) $node -is [System.Management.Automation.Language.VariableExpressionAst]
                }, $false)
            if ($null -eq $variable -or "`$($($variable.Extent.Text))" -ne $Text.Extent.Text) { return $false }
        }
        if ($variable -isnot [System.Management.Automation.Language.VariableExpressionAst]) { return $false }
        foreach ($value in & $script:GetAssignedValue $variable) {
            if (& $script:EndsInMessage $value -InVariable) { return $true }
        }
        $false
    }
    # Whether the last value of a text is a message, whatever is called on it. Another value, or more of
    # the string, can follow a message, and the period then stands after that.
    $script:EndsInMessage = {
        param([System.Management.Automation.Language.Ast]$Text, [switch]$InVariable)
        while ($true) {
            if ($Text -is [System.Management.Automation.Language.ParenExpressionAst]) {
                $Text = $Text.Pipeline
            } elseif ($Text -is [System.Management.Automation.Language.PipelineAst] -and
                $Text.PipelineElements.Count -eq 1) {
                $Text = $Text.PipelineElements[0]
            } elseif ($Text -is [System.Management.Automation.Language.CommandExpressionAst]) {
                $Text = $Text.Expression
            } elseif ($Text -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                $Text.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) {
                $Text = $Text.Right
            } elseif ($Text -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                $Text.Operator -eq [System.Management.Automation.Language.TokenKind]::Format) {
                $last = [regex]::Match($Text.Left.Extent.Text, '\{(\d+)[^}]*\}[''")]*$')
                $values = @($Text.Right)
                if ($Text.Right -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                    $values = @($Text.Right.Elements)
                }
                if (-not $last.Success -or [int]$last.Groups[1].Value -ge $values.Count) { return $false }
                $Text = $values[[int]$last.Groups[1].Value]
            } elseif ($Text -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                $end = $Text.Extent.EndOffset - 1
                $last = @($Text.NestedExpressions | Where-Object { $_.Extent.EndOffset -eq $end })
                return ($last.Count -eq 1 -and
                    (& $script:HoldsMessage $last[0] -InVariable:$InVariable))
            } else {
                return (& $script:HoldsMessage $Text -InVariable:$InVariable)
            }
        }
    }

    # The names of the properties that are given the text of an error in a hashtable, such as CheckError in
    # the state of a sign-in. A sentence that reads one does not show where its text is from. A name that
    # another hashtable gives a text of the module's own, as Reason is, says nothing about the text and is
    # left out.
    $script:FindMessageProperty = {
        param([System.Management.Automation.Language.Ast[]]$Ast)
        $raw = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $own = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($table in $Ast | ForEach-Object { Find-TestAstNode -Ast $_ -Type HashtableAst }) {
            foreach ($pair in $table.KeyValuePairs) {
                $name = $pair.Item1.Extent.Text.Trim("'", '"')
                if (& $script:EndsInMessage $pair.Item2) {
                    $null = $raw.Add($name)
                } elseif ($pair.Item2.Extent.Text -match '^\(?["'']') {
                    $null = $own.Add($name)
                }
            }
        }
        $raw | Where-Object { -not $own.Contains($_) } | Sort-Object
    }

    # The places that put a period after a message that can have one of its own: a message in a string
    # and the period right after it, in the same string, in one joined with + or in a format string; a
    # variable that was given a message, and then text that starts with a period by +=; and every Trim()
    # or TrimEnd() that takes periods off, which stops at a line break or a space behind them. Two
    # functions trim the period at the end of a DNS name. A message that Get-TestErrorMessage quotes is
    # left out. Not seen is a message that reaches the sentence through two variables, a parameter or the
    # output of a function.
    $script:FindQuotedPeriod = {
        param([System.Management.Automation.Language.Ast]$Ast)

        $trimsDnsName = 'Get-FreeIPAHostAddressPlan', 'Get-FreeIPASeededObject'
        # The first string of a joined or formatted text, which can stand in parentheses.
        $startsWithPeriod = {
            param([System.Management.Automation.Language.Ast]$Text)
            while ($true) {
                if ($Text -is [System.Management.Automation.Language.ParenExpressionAst]) {
                    $Text = $Text.Pipeline
                } elseif ($Text -is [System.Management.Automation.Language.PipelineAst]) {
                    $Text = $Text.PipelineElements[0]
                } elseif ($Text -is [System.Management.Automation.Language.CommandExpressionAst]) {
                    $Text = $Text.Expression
                } elseif ($Text -is [System.Management.Automation.Language.BinaryExpressionAst]) {
                    $Text = $Text.Left
                } else {
                    break
                }
            }
            $Text.PSObject.Properties['Value'] -and ([string]$Text.Value).StartsWith('.')
        }
        $judgedTypes = ('ExpandableStringExpressionAst', 'BinaryExpressionAst', 'AssignmentStatementAst',
            'InvokeMemberExpressionAst')
        foreach ($node in Find-TestAstNode -Ast $Ast -Type $judgedTypes) {
            if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                $isAppend = $node.Operator -eq [System.Management.Automation.Language.TokenKind]::PlusEquals
                if (-not $isAppend -or -not (& $startsWithPeriod $node.Right)) { continue }
                $scope = $node.Parent
                while ($null -ne $scope.Parent -and
                    $scope -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
                    $scope = $scope.Parent
                }
                $given = @(Find-TestAstNode -Ast $scope -Type AssignmentStatementAst | Where-Object {
                        $_.Left.Extent.Text -eq $node.Left.Extent.Text -and (& $script:EndsInMessage $_.Right)
                    })
                if ($given.Count -gt 0) { $node }
                continue
            }

            if ($node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                $text = $node.Extent.Text
                foreach ($nested in $node.NestedExpressions) {
                    $after = $nested.Extent.EndOffset - $node.Extent.StartOffset
                    if ((& $script:HoldsMessage $nested) -and $after -lt $text.Length -and $text[$after] -eq '.') {
                        $nested
                    }
                }
                continue
            }

            if ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
                if ([string]$node.Member -notin 'Trim', 'TrimEnd') { continue }
                # A period among the characters that are given, not one in the source of the argument.
                $periods = @($node.Arguments | Where-Object { $null -ne $_ } | ForEach-Object {
                        $_.FindAll({
                                param($candidate)
                                $candidate -is [System.Management.Automation.Language.StringConstantExpressionAst]
                            }, $true)
                    } | Where-Object { $_.Value.Contains('.') })
                if ($periods.Count -eq 0) { continue }
                $parent = $node.Parent
                while ($null -ne $parent -and
                    $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
                    $parent = $parent.Parent
                }
                if ($null -eq $parent -or $parent.Name -notin $trimsDnsName) { $node }
                continue
            }

            if ($node.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) {
                if ((& $startsWithPeriod $node.Right) -and (& $script:EndsInMessage $node.Left)) { $node }
                continue
            }

            if ($node.Operator -eq [System.Management.Automation.Language.TokenKind]::Format) {
                $values = @($node.Right)
                if ($node.Right -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                    $values = @($node.Right.Elements)
                }
                $template = $node.Left.Extent.Text
                if ($node.Left -is [System.Management.Automation.Language.VariableExpressionAst]) {
                    $template = @(& $script:GetAssignedValue $node.Left | ForEach-Object { $_.Extent.Text }) -join ' '
                }
                foreach ($match in [regex]::Matches($template, '\{(\d+)[^}]*\}\.')) {
                    $index = [int]$match.Groups[1].Value
                    if ($index -lt $values.Count -and (& $script:HoldsMessage $values[$index])) { $node }
                }
            }
        }
    }

    # What one such call's blocks reach that is not there when they run: $script: state, and with
    # -ModuleFunctions the module's functions, which a job does not have and a worker does. A
    # splat this cannot read, and a call with no block at all, are findings too, because judging
    # what could be read and passing on the rest is not a pass.
    $script:JudgeIsolatedCall = {
        param(
            [object]$Call,
            [switch]$ModuleFunctions
        )

        foreach ($name in $Call.Unread) {
            'splats @{0}, whose table this test cannot read' -f $name
        }
        if ($Call.Blocks.Count -eq 0 -and $Call.Unread.Count -eq 0) {
            'passes no script block this test can read'
        }

        foreach ($block in $Call.Blocks) {
            $scoped = @($block.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.VariableExpressionAst] -and
                        $node.VariablePath.IsScript
                    }, $true) | ForEach-Object { '$' + $_.VariablePath.UserPath })

            # Judged by what the body names, not by what happens to be loaded here.
            $moduleCalls = @()
            if ($ModuleFunctions) {
                $moduleCalls = @($block.FindAll({
                            param($node) $node -is [System.Management.Automation.Language.CommandAst]
                        }, $true) | ForEach-Object { $_.GetCommandName() } |
                        Where-Object { $null -ne $_ -and $script:ModuleFunctionName.Contains($_) })
            }

            foreach ($name in (@($scoped) + @($moduleCalls) | Sort-Object -Unique)) {
                'uses ' + $name
            }
        }
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'ContractProbeConnection'
        )
    }
}


# Exception to TST-01: this suite tests the module as a whole - the manifest, the exports, provider
# discovery, the layout and the compiled help - not one file.
Describe 'Module state before the forced import' -Tag 'Unit', 'Contract' {
    It 'found the module the earlier files left as a fresh import leaves it' {
        # Judged in the file's BeforeAll, before the import that replaces the module; null when
        # the module was not loaded yet, which is when this file ran first.
        $script:StateBeforeImport | Should-BeNull
    }
}

Describe 'Module manifest' -Tag 'Unit', 'Contract' {

    It 'is a valid manifest' {
        # Pester 6 has no Should-Not-Throw. Running the command is the assertion: anything it
        # throws fails the test, with the real error rather than a wrapped one.
        $manifestData = Test-ModuleManifest -Path $script:Manifest -ErrorAction Stop
        $manifestData.Name | Should-Be 'TestEnvironment'
    }

    It 'declares both editions it claims to support' {
        $data = Import-PowerShellDataFile -Path $script:Manifest
        $data.CompatiblePSEditions | Should-BeCollection @('Desktop', 'Core')
    }

    It 'stays within the lengths the Gallery accepts' {
        # The Gallery checks these only on upload, so a manifest over either limit passes every
        # other gate and fails the release after the tag is pushed. 1.5.0 was refused that way,
        # with ReleaseNotes at 12699 characters because every release had added a paragraph.
        $data = Import-PowerShellDataFile -Path $script:Manifest
        ([string]$data.PrivateData.PSData.ReleaseNotes).Length | Should-BeLessThanOrEqual 10600
        ([string]$data.Description).Length | Should-BeLessThanOrEqual 4000
    }

    It 'declares no required modules' {
        # The zero-dependency stance is what lets one module serve providers that do not share
        # a platform. A RequiredModules entry appearing here means somebody declared the AD
        # provider's RSAT dependency - or reached for the Graph SDK - and the module now needs
        # an install on every host that imports it, whichever provider it was going to use.
        $data = Import-PowerShellDataFile -Path $script:Manifest
        @($data.RequiredModules).Count | Should-Be 0
    }

    It 'exports exactly what the root module exports' {
        # A name in one list and not the other is invisible until somebody calls it. The root
        # module's list is read from its AST rather than by regex, so a name in a comment or a
        # verbose message cannot be mistaken for an export.
        $fromManifest = @((Import-PowerShellDataFile -Path $script:Manifest).FunctionsToExport) | Sort-Object

        $rootModulePath = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1'
        $ast = (& $script:GetParsed $rootModulePath).Ast
        $exportCall = @($ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -and
                    $node.GetCommandName() -eq 'Export-ModuleMember'
                }, $true))

        $exportCall.Count | Should-Be 1

        # Skip the first command element: it is the literal 'Export-ModuleMember', which
        # matches the verb-noun shape as readily as anything it exports. The search is
        # recursive because @(...) parses to an array expression wrapping the literal, not to
        # the literal itself.
        $fromRootModule = @(@($exportCall[0].CommandElements) | Select-Object -Skip 1 | ForEach-Object {
                $_.FindAll({
                        param($node) $node -is [System.Management.Automation.Language.StringConstantExpressionAst]
                    }, $true)
            } | ForEach-Object { $_.Value } | Where-Object { $_ -match '^[A-Za-z]+-[A-Za-z]+$' }) |
            Sort-Object -Unique

        $missing = @($fromManifest | Where-Object { $fromRootModule -notcontains $_ })
        $extra = @($fromRootModule | Where-Object { $fromManifest -notcontains $_ })

        "$($missing -join ',')|$($extra -join ',')" | Should-Be '|'
    }

    It 'exports every function it says it does' {
        $declared = @((Import-PowerShellDataFile -Path $script:Manifest).FunctionsToExport) | Sort-Object
        $actual = @((Get-Command -Module TestEnvironment).Name) | Sort-Object
        $actual | Should-BeCollection $declared
    }

    It 'exports only approved verbs' {
        $unapproved = @(
            foreach ($command in (Get-Command -Module TestEnvironment)) {
                if ($command.Verb -notin (Get-Verb).Verb) { $command.Name }
            }
        )
        $unapproved | Should-BeCollection @()
    }
}

Describe 'Root module' -Tag 'Unit', 'Contract' {
    # These tests import the module apart from the run, because none may touch the copy that every
    # other test file is using: one needs an import that fails, in a runspace, and the others read and
    # remove the module in a new process of the edition that runs the suite.
    BeforeAll {
        $script:HostPath = (Get-Process -Id $PID).Path
        $script:HostArguments = @('-NoProfile', '-NonInteractive')
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            $script:HostArguments += @('-ExecutionPolicy', 'Bypass')
        }
    }

    It 'fails the import when a <Folder> file does not parse, and names the file' -ForEach @(
        @{ Folder = 'Core'; RelativePath = 'Core' }
        @{ Folder = 'provider'; RelativePath = 'Providers/Okta/Private' }
        @{ Folder = 'dispatcher'; RelativePath = 'Public' }
    ) {
        # MOD-05. PowerShell 7 reports a dot-sourced file that does not parse and carries on, so
        # without the loader's try the module imports with that file's function missing.
        # The loader is under test and not what it loads, so the copy has the root module and the one
        # function that it calls.
        $copy = Join-Path -Path $TestDrive -ChildPath "broken-$Folder"
        foreach ($name in 'Core', 'Providers/Okta/Private', 'Public') {
            $null = New-Item -Path (Join-Path -Path $copy -ChildPath $name) -ItemType Directory -Force
        }
        foreach ($name in 'TestEnvironment.psd1', 'TestEnvironment.psm1', 'Core/Get-TestRuntime.ps1') {
            $source = Join-Path -Path $script:ModuleRoot -ChildPath $name
            Copy-Item -LiteralPath $source -Destination (Join-Path -Path $copy -ChildPath $name)
        }
        $brokenFolder = Join-Path -Path $copy -ChildPath $RelativePath
        $brokenFile = Join-Path -Path $brokenFolder -ChildPath 'Get-TestBrokenFile.ps1'
        $manifest = Join-Path -Path $copy -ChildPath 'TestEnvironment.psd1'
        # The import runs as a caller's would, with no error preference and no try around it:
        # that is the case in which PowerShell 7 carried on, and a try in the caller would make
        # the old loader fail too. The script goes on after the failed import and says whether
        # the module is there. A runspace has a table of modules of its own, as a process has.
        $import = {
            $runner = [powershell]::Create()
            try {
                $null = $runner.AddScript({
                        param($Manifest)
                        Import-Module -Name $Manifest
                        'loaded=' + [bool](Get-Module -Name TestEnvironment)
                    }).AddArgument($manifest)
                @{
                    Output = @($runner.Invoke() | ForEach-Object { "$_" }) -join ','
                    Error = @($runner.Streams.Error | ForEach-Object { "$_" }) -join "`n"
                }
            } finally {
                $runner.Dispose()
            }
        }

        Set-Content -LiteralPath $brokenFile -Value 'function Get-TestBrokenFile { }' -Encoding ascii
        $sound = & $import
        $sound.Output | Should-Be 'loaded=True' -Because "the copy is sound without a broken file: $($sound.Error)"

        Set-Content -LiteralPath $brokenFile -Value 'function Get-TestBrokenFile { if ( }' -Encoding ascii
        $broken = & $import
        $broken.Output | Should-Be 'loaded=False' -Because $broken.Error
        $broken.Error | Should-BeLikeString '*TestEnvironment could not load*Get-TestBrokenFile.ps1*'
    }

    It 'leaves no loader variable, and none named like a parameter, in its scope once imported' {
        # A variable in module scope answers for a parameter of the same name wherever that
        # parameter is read without being bound: a Pester mock filter that read $VaultPassword
        # for a call that passed none found another test's value there instead of $null. The
        # root module removes its loader variables once it has run; this holds it to that. The
        # loader variables are read from the root module itself, every variable it assigns or
        # loops over outside a function or script block without $script:, so one added to the
        # loader and left off its removal list fails here whatever its name.
        $rootModule = (& $script:GetParsed (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1')).Ast
        $loaderNodes = $rootModule.FindAll({
                param($node)
                ($node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                    $node.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    -not $node.Left.VariablePath.IsScript) -or
                $node -is [System.Management.Automation.Language.ForEachStatementAst]
            }, $true)
        $loaderNames = @(
            foreach ($node in $loaderNodes) {
                $inBlock = $false
                $parent = $node.Parent
                while ($null -ne $parent) {
                    if ($parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -or
                        $parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                        $inBlock = $true
                    }
                    $parent = $parent.Parent
                }
                if ($inBlock) { continue }
                if ($node -is [System.Management.Automation.Language.ForEachStatementAst]) {
                    $node.Variable.VariablePath.UserPath
                } else {
                    $node.Left.VariablePath.UserPath
                }
            }
        ) | Where-Object { $_ -ne 'null' } | Sort-Object -Unique
        $loaderNames | Should-ContainCollection 'providerName'
        $loaderNames | Should-ContainCollection 'function'

        $command = @'
param($Manifest, $LoaderNames)
$ErrorActionPreference = 'Stop'
Import-Module -Name $Manifest
$module = Get-Module -Name TestEnvironment
$comparer = [System.StringComparer]::OrdinalIgnoreCase
$parameterNames = [System.Collections.Generic.HashSet[string]]::new($comparer)
$functions = & $module {
    Get-ChildItem -Path Function: | Where-Object { $_.ScriptBlock.Module.Name -eq 'TestEnvironment' }
}
foreach ($function in $functions) {
    foreach ($name in $function.Parameters.Keys) { $null = $parameterNames.Add($name) }
}
$names = & $module { (Get-Variable -Scope Script).Name }
'functions=' + @($functions).Count
'clash=' + ((@($names | Where-Object { $parameterNames.Contains($_) }) | Sort-Object) -join ',')
'loader-left=' + ((@($names | Where-Object { ($LoaderNames -split ',') -contains $_ }) | Sort-Object) -join ',')
'@
        $manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
        $scriptPath = Join-Path -Path $TestDrive -ChildPath 'Clash.ps1'
        Set-Content -LiteralPath $scriptPath -Value $command -Encoding ascii
        $ErrorActionPreference = 'Continue'
        $output = & $script:HostPath @script:HostArguments -File $scriptPath $manifest ($loaderNames -join ',') 2>&1
        $exitCode = $LASTEXITCODE
        $lines = @($output | ForEach-Object { "$_" })

        $exitCode | Should-Be 0 -Because ($lines -join "`n")
        # The private functions are counted too, so a scope that hid them would not pass.
        $counted = @($lines | Where-Object { $_ -like 'functions=*' })
        $counted | Should-BeCollection -Count 1
        [int]($counted[0] -replace '^functions=') | Should-BeGreaterThan 300
        ($lines -contains 'clash=') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'loader-left=') | Should-BeTrue -Because ($lines -join "`n")
    }

    It 'releases what every provider holds and clears every variable when the module is removed' {
        # MOD-22. The handler named six connections and not the FreeIPA one, whose HttpClient
        # holds sockets until it is disposed, nor the runtime or any provider's constants. The
        # names are not listed here: whatever the module has assigned by the time it is removed
        # has to be gone. Three things are not variables of the module's own and are checked
        # by what they are: the client, the two client secrets, and the AD server pin, which
        # sits in a table the scope had before the module assigned anything.
        $command = @'
param($Manifest)
$ErrorActionPreference = 'Stop'
Import-Module -Name $Manifest
$module = Get-Module -Name TestEnvironment
$state = & $module { $ExecutionContext.SessionState }
Add-Type -AssemblyName System.Net.Http
$client = [System.Net.Http.HttpClient]::new()
$pingOneSecret = [System.Security.SecureString]::new()
$oneLoginSecret = [System.Security.SecureString]::new()
foreach ($character in 'example'.ToCharArray()) {
    $pingOneSecret.AppendChar($character)
    $oneLoginSecret.AppendChar($character)
}
& $module {
    param($Client, $PingOneSecret, $OneLoginSecret)
    $script:FreeIPAConnection = @{ BaseUrl = 'https://ipa.example.test'; Client = $Client }
    $script:OktaConnection = @{ OrgUrl = 'https://example.okta.test' }
    $script:PingOneConnection = @{ EnvironmentId = 'example'; ClientSecret = $PingOneSecret; AccessToken = 'example' }
    $script:OneLoginConnection = @{ Subdomain = 'example'; ClientSecret = $OneLoginSecret; AccessToken = 'example' }
    $script:ActiveProvider = 'Okta'
    Set-ADTestServerPin -Server 'dc01.example.test'
} $client $pingOneSecret $oneLoginSecret
$planted = 'FreeIPAConnection', 'OktaConnection', 'PingOneConnection', 'OneLoginConnection', 'ActiveProvider',
    'TestEnvironmentRuntime', 'OktaRepairStep', 'TestEnvironmentProvider', 'TestEnvironmentDefaultPrefix'
$before = foreach ($name in $planted) {
    if ($null -eq $state.PSVariable.Get($name)) { $name }
}
$initial = @($state.PSVariable.GetValue('TestEnvironmentInitialVariable'))
# $foreach is the enumerator of whichever foreach statement is running, PowerShell's and not
# the module's.
$assigned = @(& $module { (Get-Variable -Scope Script).Name } |
        Where-Object { $initial -notcontains $_ -and $_ -ne 'foreach' })
$defaults = $state.PSVariable.GetValue('PSDefaultParameterValues')
$pinKeys = '*-AD*:Server', '*-DnsServer*:ComputerName'
$pinnedBefore = @($pinKeys | Where-Object { $defaults.ContainsKey($_) }).Count
Remove-Module -Name TestEnvironment
$left = foreach ($name in $assigned) {
    if ($null -ne $state.PSVariable.Get($name)) { $name }
}
$pinLeft = @($pinKeys | Where-Object { $defaults.ContainsKey($_) })
$disposed = $false
try {
    $null = $client.GetAsync('http://127.0.0.1:9/')
} catch {
    $disposed = $_.Exception.GetBaseException() -is [System.ObjectDisposedException]
}
$secretDisposed = foreach ($secret in $pingOneSecret, $oneLoginSecret) {
    try {
        # A property read on a disposed SecureString comes back empty in PowerShell; a method
        # call throws.
        $secret.AppendChar('x')
        $false
    } catch {
        $_.Exception.GetBaseException() -is [System.ObjectDisposedException]
    }
}
'missing-before=' + (@($before) -join ',')
'assigned-enough=' + ($assigned.Count -ge $planted.Count)
'pinned-before=' + $pinnedBefore
'left-after=' + (@($left) -join ',')
'pin-left=' + ($pinLeft -join ',')
'disposed=' + $disposed
'secrets-disposed=' + ($secretDisposed -join ',')
'@
        $manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
        $scriptPath = Join-Path -Path $TestDrive -ChildPath 'Remove.ps1'
        Set-Content -LiteralPath $scriptPath -Value $command -Encoding ascii
        # Windows PowerShell turns each line a native command writes to its error stream into
        # an error record, which under the test run's Stop preference ends the test at the call.
        $ErrorActionPreference = 'Continue'
        $output = & $script:HostPath @script:HostArguments -File $scriptPath $manifest 2>&1
        $exitCode = $LASTEXITCODE
        $lines = @($output | ForEach-Object { "$_" })

        $exitCode | Should-Be 0 -Because ($lines -join "`n")
        ($lines -contains 'missing-before=') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'left-after=') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'disposed=True') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'assigned-enough=True') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'pinned-before=2') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'pin-left=') | Should-BeTrue -Because ($lines -join "`n")
        ($lines -contains 'secrets-disposed=True,True') | Should-BeTrue -Because ($lines -join "`n")
    }
}

Describe 'Provider discovery' -Tag 'Unit', 'Contract' {

    It 'discovers every provider folder on disk' {
        # Providers are found by looking rather than by a list in code, so this proves the
        # looking works rather than that somebody kept a list current.
        $onDisk = @((Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -Directory).Name) | Sort-Object
        $discovered = @((Get-TestEnvironmentProvider).Name) | Sort-Object

        # Joined rather than compared as collections. Piping one item unrolls it to a scalar
        # that Should-BeCollection refuses, and comma-wrapping to avoid that then double-wraps
        # once a second provider exists. A joined string is correct at any count, and names the
        # providers on both sides when it fails.
        ($discovered -join ', ') | Should-Be ($onDisk -join ', ')
    }

    It 'gives every provider seed data' {
        # A provider whose Data folder is empty loads cleanly and then seeds nothing, reporting
        # success the whole way.
        $providers = @(Get-TestEnvironmentProvider)
        $providers.Count | Should-BeGreaterThan 0
        foreach ($provider in $providers) {
            $provider.SeedFiles | Should-BeGreaterThan 0
        }
    }

    It 'has no provider active before anything connects' {
        # The dispatchers refuse to run without an active provider, which only protects anybody
        # if a freshly imported module really has none.
        @(Get-TestEnvironmentProvider | Where-Object -Property Active).Count | Should-Be 0
    }

    It 'offers every discovered provider to Connect-TestEnvironment' {
        # -Provider is validated against a fixed set, because a typo should fail at binding
        # rather than after a token has been fetched. That set has to keep pace with the
        # folders on disk, and nothing but this notices when it stops doing so.
        $validate = @((Get-Command Connect-TestEnvironment).Parameters['Provider'].Attributes |
                Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] })

        $validate.Count | Should-Be 1
        (@($validate[0].ValidValues | Sort-Object) -join ', ') |
            Should-Be (@((Get-TestEnvironmentProvider).Name | Sort-Object) -join ', ')
    }
}

Describe 'Module layout' -Tag 'Unit', 'Contract' {

    BeforeAll {
        # Every cmdlet of every module installed, listed once. Get-Command with the name of a
        # command that is no cmdlet searches all those modules each time it is asked.
        $script:CmdletName = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@((Get-Command -CommandType Cmdlet).Name), [System.StringComparer]::OrdinalIgnoreCase)

        # The names a function's [OutputType()] declares, a string and a type alike: 'Named' for
        # 'Named', and for [psobject[]] the name as written, psobject[]. A test that judges the
        # declaration reads it here, never from the attribute's text, which has as many spellings
        # as the type has names.
        $script:ReadDeclaredOutputType = {
            param($Function)
            $paramBlock = $Function.Body.ParamBlock
            if ($null -eq $paramBlock) { return }
            $attributes = @($paramBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'OutputType' })
            foreach ($attribute in $attributes) {
                foreach ($argument in $attribute.PositionalArguments) {
                    if ($argument -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                        $argument.Value
                    } elseif ($argument -is [System.Management.Automation.Language.TypeExpressionAst]) {
                        $argument.TypeName.FullName
                    } else {
                        $argument.Extent.Text
                    }
                }
            }
        }
    }

    It 'finds the nodes that FindAll() finds, in its order: <Case>' -ForEach @(
        @{ Case = 'one type'; Type = @('CommandAst') }
        @{ Case = 'several'; Type = @('CommandAst', 'AssignmentStatementAst', 'StringConstantExpressionAst') }
        @{ Case = 'a base type'; Type = @('LoopStatementAst') }
    ) {
        # Tests/Helpers/AstNode.ps1. The tests below walk every file of the repository with it.
        $ast = (& $script:GetParsed (Join-Path -Path $PSScriptRoot -ChildPath 'Module.Contract.Tests.ps1')).Ast
        $wanted = $Type
        $expected = @($ast.FindAll({
                    param($node)
                    foreach ($name in $wanted) {
                        if ($node -is "System.Management.Automation.Language.$name") { return $true }
                    }
                    $false
                }, $true))

        $found = @(Find-TestAstNode -Ast $ast -Type $wanted)
        $found.Count | Should-BeGreaterThan 20
        $found.Count | Should-Be $expected.Count
        $wrong = for ($index = 0; $index -lt $found.Count; $index++) {
            if (-not [object]::ReferenceEquals($found[$index], $expected[$index])) { $index }
        }
        @($wrong) | Should-BeCollection @()

        $isLong = { param($node) $node.Extent.Text.Length -gt 200 }
        $long = @(Find-TestAstNode -Ast $ast -Type $wanted -Where $isLong)
        $long.Count | Should-Be @($expected | Where-Object { $_.Extent.Text.Length -gt 200 }).Count
        $long.Count | Should-BeLessThan $found.Count
    }

    It '<Name> defines exactly one function' -ForEach $script:FunctionFile {
        $ast = (& $script:GetParsed $FullName).Ast
        $functions = @(Find-TestAstNode -Ast $ast -Type FunctionDefinitionAst)

        $functions.Count | Should-Be 1
    }

    It '<Name> defines a function matching its file name' -ForEach $script:FunctionFile {
        $ast = (& $script:GetParsed $FullName).Ast
        $functions = @(Find-TestAstNode -Ast $ast -Type FunctionDefinitionAst)

        $functions[0].Name | Should-Be $BaseName
    }

    It '<Name> parses without error' -ForEach $script:FunctionFile {
        $errors = @((& $script:GetParsed $FullName).Errors)
        @($errors).Count | Should-Be 0
    }

    It '<Name> formats no method argument with an -f that the argument commas cut short' -ForEach $script:FunctionFile {
        # In .Add('{0}: {1}' -f $a, $b) the commas end the argument, so -f is given $a alone and
        # throws on {1}, the first time the line runs. That is usually an error path no test
        # reached, so the step fails at the moment it should be reporting a failure.
        $ast = (& $script:GetParsed $FullName).Ast
        $lines = @(foreach ($call in @(Get-TestCutShortFormat -Ast $ast)) { $call.Line })

        $lines | Should-BeCollection -Count 0 -Because "wrap the -f in parentheses of its own on line(s) $($lines -join ', ')"
    }

    It 'finds a cut-short -f in <Case>' -ForEach @(
        @{ Case = 'the first argument'; Source = '$list.Add(''{0}: {1}'' -f $a, $b)'; Expected = 1 }
        @{ Case = 'a later argument'; Source = '$list.Insert(0, ''{0}: {1}'' -f $a, $b)'; Expected = 1 }
        @{
            Case = 'a static call'
            Source = '[string]::Concat($x, ''{0}: {1}'' -f $a, $b)'
            Expected = 1
        }
        @{
            Case = 'an argument under another operator'
            Source = '$list.Add(''x: '' + ''{0}: {1}'' -f $a, $b)'
            Expected = 1
        }
        @{ Case = 'parentheses of its own'; Source = '$list.Add((''{0}: {1}'' -f $a, $b))'; Expected = 0 }
        @{ Case = 'the last argument'; Source = '$list.Insert(0, ''{0}'' -f $a)'; Expected = 0 }
        @{ Case = 'the only argument'; Source = '$list.Add(''{0}'' -f $a)'; Expected = 0 }
        @{
            Case = 'a nested call that is sound'
            Source = '$list.Insert($other.IndexOf((''{0}: {1}'' -f $a, $b)), $c)'
            Expected = 0
        }
        @{
            Case = 'a nested call that is not'
            Source = '$list.Insert($other.IndexOf(''{0}: {1}'' -f $a, $b), $c)'
            Expected = 1
        }
        @{ Case = 'a command argument'; Source = 'Write-Verbose (''{0}: {1}'' -f $a, $b)'; Expected = 0 }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        $found = @(Get-TestCutShortFormat -Ast $ast)

        $found | Should-BeCollection -Count $Expected
        if ($Expected -gt 0) {
            $found[0] | Should-HaveType 'TestEnvironment.Tests.CutShortFormat'
            $found[0].Line | Should-Be 1
        }
    }

    It '<Name> shadows no existing cmdlet' -ForEach $script:FunctionFile {
        # A private helper called Get-Content would be loaded ahead of the real one for every
        # other function in the module, and nothing would say so.
        $script:CmdletName.Count | Should-BeGreaterThan 100
        $script:CmdletName.Contains($BaseName) | Should-BeFalse
    }

    It 'defines each function name exactly once across every provider' {
        # Providers are dot-sourced in folder order into one session state, so two of them
        # defining the same function name means the second silently wins and the first
        # provider's callers get an implementation aimed at another directory. Nothing about
        # that is visible at import: it loads cleanly and then misbehaves against a live
        # tenant. This is the cost of one module rather than three, and this is the check
        # that pays it.
        $duplicate = @(
            $script:FunctionFile | Group-Object BaseName | Where-Object -Property Count -GT -Value 1 |
                ForEach-Object { $_.Name }
        )

        $duplicate | Should-BeCollection @()
    }

    It 'leaves no function files loose at the module root' {
        # The root module dot-sources Core, Providers and Public by name, so a .ps1 sitting
        # beside the manifest is never loaded. It still looks authoritative to anybody reading
        # the folder, and an edit made to it changes nothing at all - which is precisely what
        # happened when these dispatchers were first moved into Public and stale copies stayed
        # behind. The layout assertions above could not see them, because they only look where
        # the module actually loads from.
        # Piped rather than property-accessed: .Name on an empty result yields $null, and
        # @($null) is a one-item collection that would fail this for the wrong reason. Joined
        # rather than compared as a collection so the failure names the stray files, which is
        # the entire question being asked.
        $loose = @(Get-ChildItem -Path $script:ModuleRoot -Filter *.ps1 -File | ForEach-Object Name)
        ($loose -join ', ') | Should-Be ''
    }

    It 'assigns every script-scope variable that any function reads' {
        # The bug this exists for: each provider used to be its own module, and each root module
        # declared the module-scope constants its functions read. Consolidating copied Private,
        # Public and Data - and left one constant behind. Nothing failed at import. The function
        # that read it did "$row.Url -replace [regex]::Escape($null), $domain", and replacing an
        # empty pattern inserts the replacement between every character rather than erroring, so
        # an app was created with a mangled URL and the run reported success.
        #
        # Reads and assignments are both taken from the AST, so a name in a comment or a string
        # counts as neither.
        # Enumerated here rather than reused from BeforeDiscovery. Discovery and run are
        # separate scopes in Pester 5 and later, so $script:FunctionFolder is empty by the time
        # an It block executes - and Get-ChildItem over nothing finds no reads, which makes this
        # assertion pass while checking nothing at all. That is exactly how it behaved when
        # first written, and only re-running it against the real defect showed it up.
        $files = @(
            Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Core') -Filter *.ps1 -ErrorAction SilentlyContinue
            Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Public') -Filter *.ps1 -ErrorAction SilentlyContinue
            Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -Filter *.ps1 -Recurse -ErrorAction SilentlyContinue
            Get-Item -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1')
        )

        # A guard on the guard: if the enumeration ever comes back empty again, fail loudly
        # rather than silently reporting no orphans.
        $files.Count | Should-BeGreaterThan 50

        $read = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $assigned = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

        foreach ($file in $files) {
            $ast = (& $script:GetParsed $file.FullName).Ast

            foreach ($variable in Find-TestAstNode -Ast $ast -Type VariableExpressionAst -Where {
                    param($node)
                    $node.VariablePath.IsScript
                }) {
                $null = $read.Add($variable.VariablePath.UserPath)
            }

            # Assignment covers '=', the compound forms like '+=', and ++/-- - all of which
            # establish the variable as this module's to own.
            foreach ($assignment in Find-TestAstNode -Ast $ast -Type AssignmentStatementAst) {
                if ($assignment.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $assignment.Left.VariablePath.IsScript) {
                    $null = $assigned.Add($assignment.Left.VariablePath.UserPath)
                }
            }

            foreach ($unary in Find-TestAstNode -Ast $ast -Type UnaryExpressionAst) {
                if ($unary.Child -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $unary.Child.VariablePath.IsScript) {
                    $null = $assigned.Add($unary.Child.VariablePath.UserPath)
                }
            }
        }

        $orphaned = @($read | Where-Object { -not $assigned.Contains($_) } | Sort-Object)
        ($orphaned -join ', ') | Should-Be ''
    }

    It 'assigns every provider connection when it loads, so a check for one reads $null under strict mode' {
        # A function asks whether its provider is connected by reading $script:<Provider>Connection.
        # Under strict mode a read of a variable nothing has set is an error, so before any
        # Connect-* the read has to find the variable there, holding $null. Each provider's
        # Initialize.ps1 assigns it. Imported in a runspace of its own, so no other test's
        # connection is in the way and this session's module is left alone.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
        $names = @(Get-TestModuleConnectionName -ModuleRoot $script:ModuleRoot)
        $names.Count | Should-BeGreaterThan 6

        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript({
                    param($Manifest, $Names)
                    $module = Import-Module -Name $Manifest -PassThru -ErrorAction Stop
                    & $module {
                        param($Names)
                        foreach ($name in $Names) {
                            $variable = Get-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue
                            [PSCustomObject]@{
                                Name = $name
                                Assigned = ($null -ne $variable)
                                Empty = ($null -eq $variable -or $null -eq $variable.Value)
                            }
                        }
                    } $Names
                }).AddArgument($script:Manifest).AddArgument($names)
            $state = @($shell.Invoke())
            @($shell.Streams.Error) | Should-BeCollection -Count 0
        } finally {
            $shell.Dispose()
        }
        $state | Should-BeCollection -Count $names.Count

        $unassigned = @($state | Where-Object { -not $_.Assigned } | ForEach-Object { $_.Name })
        ($unassigned -join ', ') | Should-Be ''
        $held = @($state | Where-Object { -not $_.Empty } | ForEach-Object { $_.Name })
        ($held -join ', ') | Should-Be ''
    }

    It 'prints for a person through Write-TestInformation and never calls Write-Host' {
        # Write-Host cannot be silenced by the caller (ERR-31). Every line for a person goes through
        # Write-TestInformation, which shows it unless the command was given -InformationAction.
        # Read from the syntax tree, so a comment or a string that names the cmdlet is not a call.
        $files = @(
            Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Core') -Filter *.ps1 -File
            Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Public') -Filter *.ps1 -File
            Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -Filter *.ps1 -File -Recurse
            Get-Item -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1')
        )
        $files.Count | Should-BeGreaterThan 50

        $calls = @(
            foreach ($file in $files) {
                $ast = (& $script:GetParsed $file.FullName).Ast
                $found = Find-TestAstNode -Ast $ast -Type CommandAst -Where {
                    param($node)
                    $node.GetCommandName() -in 'Write-Host', 'Microsoft.PowerShell.Utility\Write-Host'
                }
                foreach ($call in $found) {
                    '{0}:{1}' -f $file.FullName.Substring($script:ModuleRoot.Length + 1), $call.Extent.StartLineNumber
                }
            }
        )
        ($calls -join ', ') | Should-Be ''
    }

    It 'never removes a provider connection, so a check for one after a disconnect reads $null' {
        # The load test above proves every connection starts assigned. A Remove-Variable anywhere
        # after that undoes it, and the next check under strict mode fails instead of answering
        # that there is no connection. Clear-Variable and an assignment of $null both leave the
        # variable there, so only a removal is refused. Every provider is read, present and future.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
        $names = @(Get-TestModuleConnectionName -ModuleRoot $script:ModuleRoot)
        $names.Count | Should-BeGreaterThan 6

        $shipped = @(
            foreach ($folder in 'Core', 'Public', 'Providers') {
                $folderPath = Join-Path -Path $script:ModuleRoot -ChildPath $folder
                Get-ChildItem -LiteralPath $folderPath -Filter *.ps1 -Recurse -File
            }
            Get-Item -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1')
        )
        $shipped.Count | Should-BeGreaterThan 100

        $removals = foreach ($file in $shipped) {
            $tree = (& $script:GetParsed $file.FullName).Ast
            $commands = Find-TestAstNode -Ast $tree -Type CommandAst
            foreach ($command in $commands) {
                foreach ($write in @(Get-TestScriptScopeWrite -Node $command)) {
                    if ($write.Kind -eq 'Remove' -and $names -contains $write.Name) {
                        '{0}:{1} removes {2}' -f $file.Name, $command.Extent.StartLineNumber, $write.Name
                    }
                }
            }
        }

        (@($removals) -join '; ') | Should-Be ''
    }

    It 'leaves no variable named like a parameter in module scope from a test file' {
        # A variable a test assigns inside InModuleScope with $script: stays in the module
        # after the test, and the suite shares one import across its files. A mock filter that
        # reads a parameter the call did not bind finds that variable instead of $null: the
        # PingOne connect suite's $script:VaultPassword made the AD vault test count a call
        # without a password as one with, whenever the shuffle ran the AD test second. A filter
        # written inside InModuleScope reads module scope for a mocked command of any module,
        # so the names are the parameters of the module's functions and of every command the
        # suite mocks, resolved through the stubs as the suites resolve them.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
        $testRoot = Join-Path -Path $script:ModuleRoot -ChildPath 'Tests'
        $testFiles = @(
            foreach ($file in Get-ChildItem -LiteralPath $testRoot -Filter '*.Tests.ps1' -Recurse -File) {
                [PSCustomObject]@{
                    Path = $file.FullName.Substring($script:ModuleRoot.Length + 1)
                    Ast = (& $script:GetParsed $file.FullName).Ast
                }
            }
        )

        # A mock whose command name is computed cannot be read here; the commands it names are
        # mocked by name elsewhere in the same suites.
        $mockedNames = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($testFile in $testFiles) {
            $mocks = Find-TestAstNode -Ast $testFile.Ast -Type CommandAst -Where {
                param($node)
                $node.GetCommandName() -eq 'Mock'
            }
            foreach ($mock in $mocks) {
                # A constant right behind Mock is the name of the command. The binder is asked about the
                # other calls alone, because it takes most of this test's time.
                $nameAst = $mock.CommandElements[1]
                if ($nameAst -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    $binder = [System.Management.Automation.Language.StaticParameterBinder]
                    $commandName = $binder::BindCommand($mock, $true).BoundParameters['CommandName']
                    $nameAst = if ($null -ne $commandName) { $commandName.Value }
                }
                if ($nameAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    $null = $mockedNames.Add($nameAst.Value)
                }
            }
        }

        $module = Get-Module -Name TestEnvironment
        $commands = @(
            & $module {
                Get-ChildItem -Path Function: | Where-Object { $_.ScriptBlock.Module.Name -eq 'TestEnvironment' }
            }
            foreach ($mockedName in $mockedNames) {
                & $module { param($Lookup) Get-Command -Name $Lookup -ErrorAction SilentlyContinue } $mockedName |
                    Select-Object -First 1
            }
        )
        $resolved = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@($commands | ForEach-Object { $_.Name }), [System.StringComparer]::OrdinalIgnoreCase)
        $parameterNames = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::OrdinalIgnoreCase)
        foreach ($command in $commands) {
            foreach ($name in $command.Parameters.Keys) {
                $null = $parameterNames.Add($name)
            }
        }

        # A suite may define the command it mocks, for one the host lacks: Install-PSResource
        # does not exist on Windows PowerShell 5.1. Its parameters are read from the definition.
        foreach ($testFile in $testFiles) {
            $definitions = Find-TestAstNode -Ast $testFile.Ast -Type FunctionDefinitionAst
            foreach ($definition in $definitions) {
                $definedName = $definition.Name -replace '^\w+:', ''
                if (-not $mockedNames.Contains($definedName)) { continue }
                $null = $resolved.Add($definedName)
                $parameters = $definition.FindAll({
                        param($node) $node -is [System.Management.Automation.Language.ParameterAst]
                    }, $true)
                foreach ($parameter in $parameters) {
                    $null = $parameterNames.Add($parameter.Name.VariablePath.UserPath)
                }
            }
        }

        $unresolved = @($mockedNames | Where-Object { -not $resolved.Contains($_) } | Sort-Object)
        ($unresolved -join ', ') | Should-Be '' -Because 'a mocked command that cannot be resolved adds no names'
        $mockedNames.Count | Should-BeGreaterThan 100

        # Tests/Helpers/ModuleScopeWrite.ps1 reads what a test file writes into the module's scope.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/ModuleScopeWrite.ps1')
        $findModuleScopeWrite = {
            param($Ast, $Names)
            foreach ($write in @(Get-TestModuleScopeWrite -Ast $Ast)) {
                if ($Names.Contains($write.Name)) { '{0}:{1}' -f $write.Name, $write.Line }
            }
        }

        # Order is a parameter of the mocked New-GPLink and of no function of the module.
        $snippet = [System.Management.Automation.Language.Parser]::ParseInput((
                "`$script:Name = 1`n" +
                "InModuleScope TestEnvironment {`n" +
                "    `$script:Name = 2`n" +
                "    [object][string]`$script:Name = 3`n" +
                "    Set-Variable -Name Name -Value 4 -Scope Script`n" +
                "    New-Variable -Name Name -Value 5 -Scope Script -Force`n" +
                "    `$script:Order = 6`n" +
                "    `$script:TestName = 7`n" +
                "    `$Name = 8`n" +
                "    Set-Variable -Name Name -Value 9`n" +
                "    Set-Variable -Name `$computed -Value 10 -Scope Script`n" +
                "}"), [ref]$null, [ref]$null)
        (@(& $findModuleScopeWrite $snippet $parameterNames) -join ',') |
            Should-Be 'Name:3,Name:4,Name:5,Name:6,Order:7'

        $found = foreach ($testFile in $testFiles) {
            foreach ($hit in @(& $findModuleScopeWrite $testFile.Ast $parameterNames)) {
                '{0} {1}' -f $testFile.Path, $hit
            }
        }

        (@($found) -join '; ') | Should-Be ''
    }

    It 'removes, once its tests have run, every variable a test file writes into the module' {
        # The run shares one import of the module across its files and shuffles them, so a
        # variable one file leaves in the module's scope is met by a random file after it: a test
        # that reads it before its own setup gets another suite's fake rather than an error, and
        # passes or fails by the seed. What a file may leave is the module's own state, which it
        # puts back rather than removes: what the module assigns when it loads, outside any
        # function, and the provider connections, which the next test holds to being put back.
        # A name some function happens to use as well is not enough: twelve suites once kept
        # their fakes in Created, which New-ADTestEdgeCase also assigns, and the last of them
        # stayed in the module after every run.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
        $owned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $loadedFrom = @($script:ModuleSource | Where-Object {
                $_.Path -match '^Core[\\/][^\\/]+\.ps1$' -or
                $_.Path -match '^Providers[\\/][^\\/]+[\\/]Initialize\.ps1$'
            }) + @($script:ScriptSource | Where-Object { $_.Path -eq 'TestEnvironment.psm1' })
        foreach ($source in $loadedFrom) {
            $nodes = $source.Ast.FindAll({
                    param($node)
                    $parent = $node.Parent
                    while ($null -ne $parent) {
                        if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                            return $false
                        }
                        $parent = $parent.Parent
                    }
                    $true
                }, $true)
            foreach ($node in $nodes) {
                foreach ($write in @(Get-TestScriptScopeWrite -Node $node)) { $null = $owned.Add($write.Name) }
            }
        }
        foreach ($name in @(Get-TestModuleConnectionName)) { $null = $owned.Add($name) }
        # Set-ADTestServerPin creates it on first use rather than at load; the AD suites that
        # pin a server save it and put it back.
        $null = $owned.Add('PSDefaultParameterValues')
        $owned.Contains('EntraConnection') | Should-BeTrue
        $owned.Contains('ActiveProvider') | Should-BeTrue
        $owned.Contains('Created') | Should-BeFalse

        # What the reading finds, and what it does not count: a write outside the module; a
        # removal in a Describe, which can run before a later test writes the name again; a
        # removal outside InModuleScope, which removes the file's own variable; and a mock
        # declared in the file, whose body Pester 6 runs in the file's scope, -ModuleName or
        # not. A mock declared inside InModuleScope runs in the module, and counts.
        $readFile = {
            param([string]$Text)
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null)
            $cleaned = @(Get-TestModuleScopeCleanup -Ast $ast)
            (@(Get-TestModuleScopeWrite -Ast $ast | ForEach-Object { $_.Name } |
                    Where-Object { $cleaned -notcontains $_ } | Sort-Object -Unique) -join ',')
        }
        & $readFile '$script:Outside = 1; InModuleScope TestEnvironment { $script:Inside = 2 }' |
            Should-Be 'Inside'
        & $readFile 'Mock Get-Thing -ModuleName TestEnvironment { $script:Calls++ }' | Should-Be ''
        & $readFile 'Mock Get-Thing -ModuleName TestEnvironment { $script:Calls = 1 }' | Should-Be ''
        & $readFile 'InModuleScope TestEnvironment { Mock Get-Thing { $script:Calls++ } }' | Should-Be 'Calls'
        & $readFile 'Mock Get-Thing { $script:Calls++ }' | Should-Be ''
        & $readFile ("InModuleScope TestEnvironment { `$script:A = 1; " +
            "Set-Variable -Name B -Value 2 -Scope Script }`n" +
            "AfterAll { InModuleScope TestEnvironment { Remove-Variable -Scope Script -Name @('A', 'B') } }") |
            Should-Be ''
        & $readFile ("InModuleScope TestEnvironment { `$script:A = 1 }`n" +
            "Describe 'x' { AfterAll { InModuleScope TestEnvironment { " +
            "Remove-Variable -Name A -Scope Script } } }") |
            Should-Be 'A'
        & $readFile ("InModuleScope TestEnvironment { `$script:A = 1 }`n" +
            "AfterAll { Remove-Variable -Name A -Scope Script }") |
            Should-Be 'A'

        $testRoot = Join-Path -Path $script:ModuleRoot -ChildPath 'Tests'
        $writing = 0
        $left = @(
            foreach ($file in Get-ChildItem -LiteralPath $testRoot -Filter '*.Tests.ps1' -Recurse -File) {
                $ast = (& $script:GetParsed $file.FullName).Ast
                $written = @(Get-TestModuleScopeWrite -Ast $ast | ForEach-Object { $_.Name } |
                        Where-Object { -not $owned.Contains($_) } | Sort-Object -Unique)
                if ($written.Count -eq 0) { continue }
                $writing++
                $cleaned = @(Get-TestModuleScopeCleanup -Ast $ast)
                $missing = @($written | Where-Object { $cleaned -notcontains $_ })
                if ($missing.Count -gt 0) {
                    '{0} ({1})' -f $file.FullName.Substring($script:ModuleRoot.Length + 1), ($missing -join ', ')
                }
            }
        )

        $writing | Should-BeGreaterThan 100
        ($left -join '; ') | Should-Be ''
    }

    It 'puts back every provider connection a test file changes in module scope' {
        # The run shares one import and is shuffled, so a connection a suite leaves in the
        # module is met by a random suite after it: a test of what a command does with nobody
        # connected would pass or fail by the seed. Tests/Helpers/ModuleConnection.ps1 saves
        # and restores them all, and a file that changes one has to call both halves. A file
        # changes one by writing the variable, or by calling a module command that does and
        # that the file does not mock: Set-ADTestServerPin.Tests.ps1 once called the real
        # Disconnect-ADEnvironment and left ADConnection empty for the suite after it.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
        $graph = Get-TestModuleConnectionGraph -ModuleRoot $script:ModuleRoot -SourceAst $script:ModuleSource.Ast
        $graph.ConnectionName.Count | Should-BeGreaterThan 6

        # The commands are read from the source, and these say the reading still finds each
        # kind: one that assigns, one that removes the variable, one that calls a function that
        # writes, and a dispatcher that builds the name of the command it calls.
        $writers = @(Get-TestModuleConnectionWriter -Graph $graph)
        foreach ($expected in 'Connect-EntraEnvironment', 'Clear-OneLoginConnection',
            'Disconnect-ADEnvironment', 'Disconnect-TestEnvironment', 'Connect-TestEnvironment') {
            $writers | Should-ContainCollection $expected
        }
        $providerRoot = Join-Path -Path $script:ModuleRoot -ChildPath 'Providers'
        foreach ($provider in Get-ChildItem -LiteralPath $providerRoot -Directory) {
            $writers | Should-ContainCollection ('Connect-{0}Environment' -f $provider.Name)
            $writers | Should-ContainCollection ('Disconnect-{0}Environment' -f $provider.Name)
        }

        # What the reading finds in a test file, and what a mock takes away: a mocked command
        # changes nothing, and neither does a command that reaches the connection only through it.
        $readChange = {
            param([string]$Text)
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null)
            @(Get-TestConnectionChange -Ast $ast -Graph $graph) -join '; '
        }
        & $readChange 'InModuleScope TestEnvironment { $script:OktaConnection = @{} }' |
            Should-Be 'sets OktaConnection'
        & $readChange 'InModuleScope TestEnvironment { [hashtable]$script:OktaConnection = @{} }' |
            Should-Be 'sets OktaConnection'
        & $readChange 'Set-Variable -Name ADConnection -Scope Script -Value $null' | Should-Be 'sets ADConnection'
        & $readChange 'Remove-Variable -Name PingOneConnection -Scope Script' | Should-Be 'sets PingOneConnection'
        & $readChange 'Remove-Variable -Name PingOneConnection' | Should-Be ''
        & $readChange '$script:TestConnection = @{}; $connection = $script:OktaConnection' | Should-Be ''
        & $readChange 'InModuleScope TestEnvironment { Disconnect-ADEnvironment }' |
            Should-Be 'calls Disconnect-ADEnvironment'
        & $readChange 'Mock Clear-ADTestConnection { }; Disconnect-ADEnvironment' | Should-Be ''
        & $readChange 'Mock -CommandName Disconnect-ADEnvironment -MockWith { }; Disconnect-ADEnvironment' |
            Should-Be ''
        & $readChange 'Mock Clear-FreeIPAConnection { }; Disconnect-ADEnvironment; Disconnect-TestEnvironment' |
            Should-Be 'calls Disconnect-ADEnvironment; calls Disconnect-TestEnvironment'
        & $readChange 'Mock Connect-OktaEnvironment { }; Connect-TestEnvironment -Provider Okta' |
            Should-Be 'calls Connect-TestEnvironment'
        & $readChange 'Should-Invoke Disconnect-ADEnvironment -Times 0; "Run Disconnect-TestEnvironment"' |
            Should-Be ''

        $changing = 0
        $calling = 0
        $offending = @(
            foreach ($source in $script:TestSource) {
                if ($source.File -notlike '*.Tests.ps1') { continue }
                $changes = @(Get-TestConnectionChange -Ast $source.Ast -Graph $graph)
                if ($changes.Count -eq 0) { continue }
                $changing++
                if (@($changes -like 'calls *').Count -gt 0) { $calling++ }

                $called = @(Find-TestAstNode -Ast $source.Ast -Type CommandAst -Where {
                        param($node)
                        $node.GetCommandName() -in 'Save-TestModuleConnection', 'Restore-TestModuleConnection'
                    } | ForEach-Object { $_.GetCommandName() } | Sort-Object -Unique)
                if ($called.Count -lt 2) {
                    '{0} ({1})' -f $source.Path, ($changes -join ', ')
                }
            }
        )

        $changing | Should-BeGreaterThan 20
        $calling | Should-BeGreaterThan 5
        ($offending -join '; ') | Should-Be ''
    }

    It 'restores the connections the module declares and leaves every other variable alone' {
        # The helper manages the names the module's source declares and no others: a variable a
        # suite left in module scope whose name ends in Connection is not a provider connection,
        # and saving and restoring it would make the helper the keeper of another suite's litter.
        . (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests/Helpers/ModuleConnection.ps1')
        $names = @(Get-TestModuleConnectionName)
        (@(Get-TestModuleConnectionName -ModuleRoot $script:ModuleRoot) -join ',') | Should-Be ($names -join ',')

        # Save and restore name the loaded module's root, so that form has to be served from the
        # cache as well: about sixty calls a run read the whole source again when it was not. A
        # planted answer proves the source is not read, and another root is never cached.
        $loadedRoot = (Get-Module -Name TestEnvironment).ModuleBase
        $cacheKey = Get-TestModuleConnectionCacheKey -ModuleRoot $loadedRoot
        $cacheKey | Should-NotBeEmptyString
        $kept = [System.AppDomain]::CurrentDomain.GetData($cacheKey)
        try {
            [System.AppDomain]::CurrentDomain.SetData($cacheKey, [string[]]@('PlantedConnection'))
            @(Get-TestModuleConnectionName) | Should-BeCollection @('PlantedConnection')
            @(Get-TestModuleConnectionName -ModuleRoot $loadedRoot) | Should-BeCollection @('PlantedConnection')
        } finally {
            [System.AppDomain]::CurrentDomain.SetData($cacheKey, $kept)
        }
        $otherRoot = Join-Path -Path $TestDrive -ChildPath 'OtherModule'
        foreach ($folder in 'Core', 'Providers', 'Public') {
            $null = New-Item -Path (Join-Path -Path $otherRoot -ChildPath $folder) -ItemType Directory -Force
        }
        $otherFile = Join-Path -Path (Join-Path -Path $otherRoot -ChildPath 'Core') -ChildPath 'Other.ps1'
        Set-Content -LiteralPath $otherFile -Value '$script:OtherConnection = $null' -Encoding ascii
        Get-TestModuleConnectionCacheKey -ModuleRoot $otherRoot | Should-BeNull
        @(Get-TestModuleConnectionName -ModuleRoot $otherRoot) | Should-BeCollection @('OtherConnection')
        @(Get-TestModuleConnectionName) | Should-BeCollection $names
        $names | Should-ContainCollection 'OktaConnection'
        $names | Should-ContainCollection 'OneLoginConnection'
        $providerRoot = Join-Path -Path $script:ModuleRoot -ChildPath 'Providers'
        foreach ($provider in Get-ChildItem -LiteralPath $providerRoot -Directory) {
            $names | Should-ContainCollection ('{0}Connection' -f $provider.Name)
        }

        $outer = Save-TestModuleConnection
        try {
            $before = @{ OrgUrl = 'https://before.example.test' }
            InModuleScope TestEnvironment -Parameters @{ Before = $before } {
                $script:OktaConnection = $Before
                Remove-Variable -Name OneLoginConnection -Scope Script -ErrorAction Ignore
                $script:ContractProbeConnection = 'left by another suite'
            }

            $saved = Save-TestModuleConnection
            $saved.ContainsKey('ContractProbeConnection') | Should-BeFalse
            $saved.ContainsKey('OneLoginConnection') | Should-BeFalse
            [object]::ReferenceEquals($saved['OktaConnection'], $before) | Should-BeTrue
            foreach ($key in $saved.Keys) { $names | Should-ContainCollection $key }

            InModuleScope TestEnvironment {
                $script:OktaConnection = @{ OrgUrl = 'https://changed.example.test' }
                $script:OneLoginConnection = @{ Subdomain = 'created-by-the-test' }
                $script:ContractProbeConnection = 'changed by the test'
            }
            Restore-TestModuleConnection -Saved $saved

            $after = InModuleScope TestEnvironment {
                @{
                    Okta = $script:OktaConnection
                    OneLoginExists = [bool](Get-Variable -Name OneLoginConnection -Scope Script -ErrorAction Ignore)
                    Probe = $script:ContractProbeConnection
                }
            }
            [object]::ReferenceEquals($after.Okta, $before) | Should-BeTrue
            $after.OneLoginExists | Should-BeFalse
            $after.Probe | Should-Be 'changed by the test'
        } finally {
            InModuleScope TestEnvironment {
                Remove-Variable -Name ContractProbeConnection -Scope Script -ErrorAction Ignore
            }
            Restore-TestModuleConnection -Saved $outer
        }
    }

    It 'never reaches into module scope from inside a background job' {
        # A Start-Job script block runs in a fresh runspace. Module scope does not travel there,
        # so $script:Anything is empty and any module function is undefined - and neither fails
        # loudly. An empty string interpolated into a distinguished name produces
        # 'OU=Users,OU=,DC=contoso,DC=com', which AD rejects per object while the run carries on.
        #
        # That is not hypothetical. Prefixing the AD provider's objects put $script:ADTestRootName
        # inside two job bodies; the live run created 688 computers with no prefix and silently
        # failed to create all 296 users. The unit tests mock above the job boundary and saw
        # nothing wrong. Values a job needs must be passed through -ArgumentList.
        $calls = @(& $script:FindIsolatedCall -CommandName 'Start-Job')

        # The number of jobs the module starts today. A count that fell to zero would mean the
        # search stopped finding them and the test judged nothing; change it with the calls.
        $calls | Should-BeCollection -Count 3

        $offending = @(
            foreach ($call in $calls) {
                foreach ($finding in @(& $script:JudgeIsolatedCall -Call $call -ModuleFunctions)) {
                    '{0} (job at line {1}) {2}' -f $call.File, $call.Line, $finding
                }
            }
        )

        ($offending -join '; ') | Should-Be ''
    }

    It 'returns after a throw inside a while loop, and has none in a catch there' {
        # With no try up the stack, -ErrorAction SilentlyContinue makes PowerShell go on after a
        # throw: with the next statement, or after the whole try when the throw is in a catch. In a
        # loop that repeats a request the next pass then sends it again, and the one after that.
        $throws = @(
            foreach ($file in $script:ModuleSource) {
                foreach ($statement in Find-TestAstNode -Ast $file.Ast -Type ThrowStatementAst) {
                    $parent = $statement.Parent
                    $inCatch = $false
                    while ($null -ne $parent -and
                        $parent -isnot [System.Management.Automation.Language.WhileStatementAst] -and
                        $parent -isnot [System.Management.Automation.Language.DoWhileStatementAst] -and
                        $parent -isnot [System.Management.Automation.Language.DoUntilStatementAst]) {
                        if ($parent -is [System.Management.Automation.Language.CatchClauseAst]) { $inCatch = $true }
                        $parent = $parent.Parent
                    }
                    if ($null -eq $parent) { continue }

                    $siblings = @($statement.Parent.Statements)
                    $following = $siblings[[array]::IndexOf($siblings, $statement) + 1]
                    [PSCustomObject]@{
                        Place = '{0}:{1}' -f (Split-Path -Path $statement.Extent.File -Leaf),
                            $statement.Extent.StartLineNumber
                        Returns = -not $inCatch -and $following -is [System.Management.Automation.Language.ReturnStatementAst]
                    }
                }
            }
        )

        $throws.Count | Should-BeGreaterThan 10
        (@($throws | Where-Object { -not $_.Returns }).Place -join '; ') | Should-Be ''
    }

    It 'finds an error raised without $PSCmdlet: <Case>' -ForEach @(
        @{ Case = 'a throw in a function'; Lines = 1; Source = "function A { throw 'x' }" }
        @{ Case = 'a Write-Error in a function'; Lines = 1
            Source = "function A { Write-Error 'x' -ErrorAction Stop }"
        }
        @{ Case = 'both in a pipeline block'; Lines = 2
            Source = "function A { 1 | ForEach-Object { throw 'x' }`n1 | Where-Object { Write-Error 'x' } }"
        }
        @{ Case = 'a throw in a block that is called'; Lines = 1; Source = "function A { & { throw 'x' } }" }
        @{ Case = 'none in a job, a worker or a splatted job'; Lines = 0
            Source = @(
                "function A { Start-Job -ScriptBlock { throw 'x' }"
                "Invoke-TestParallel -ScriptBlock { 1 | ForEach-Object { throw 'x' } }"
                "`$jobArgs = @{ ScriptBlock = { Write-Error 'x' } }"
                'Start-Job @jobArgs }'
            ) -join "`n"
        }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        @(& $script:FindOwnError -Ast $ast) | Should-BeCollection -Count $Lines
    }

    It 'ends a function in <Folder> only through $PSCmdlet.ThrowTerminatingError()' -ForEach @(
        # The folders that are converted. Each one that #80 converts is added here.
        @{ Folder = 'Public' }
    ) {
        # A throw is stepped over when a caller up the stack passed -ErrorAction SilentlyContinue, and the
        # function then goes on as if it had worked. Write-Error -ErrorAction Stop ends the caller's
        # script whatever the caller asked for, and has no id.
        $sources = @($script:ModuleSource | Where-Object {
                (Split-Path -Path $_.Path -Parent) -eq $Folder
            })
        $sources.Count | Should-BeGreaterThan 5

        $offending = @(
            foreach ($source in $sources) {
                foreach ($node in @(& $script:FindOwnError -Ast $source.Ast)) {
                    '{0}:{1}' -f $source.Path, $node.Extent.StartLineNumber
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'never reads module scope inside a parallel worker' {
        # Invoke-TestParallel runs its block on a runspace that imported the module afresh: the
        # module's functions are there, the session's state is not. $script:AuthentikConnection
        # is $null in a worker, so a request made without -Connection fails there, one item at
        # a time, while the unit tests - which run the block inline - see nothing wrong. The
        # same rule as Start-Job: everything a worker needs travels in through -Parameter.
        $calls = @(& $script:FindIsolatedCall -CommandName 'Invoke-TestParallel')

        # The number of worker calls the module makes today, for the same reason as the jobs'.
        $calls | Should-BeCollection -Count 2

        $offending = @(
            foreach ($call in $calls) {
                foreach ($finding in @(& $script:JudgeIsolatedCall -Call $call)) {
                    '{0} (worker at line {1}) {2}' -f $call.File, $call.Line, $finding
                }
            }
        )

        ($offending -join '; ') | Should-Be ''
    }

    It 'judges every block a job is given and fails a splat it cannot read: <Case>' -ForEach @(
        @{
            Case = 'the body in a splatted table'
            Source = @(
                '$jobArgs = @{ Name = ''x''; ScriptBlock = { $script:ADTestRootName; Get-ADTestSeedMarker } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:ADTestRootName', 'uses Get-ADTestSeedMarker')
        }
        @{
            Case = 'an initialization script in the table'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 }; InitializationScript = { $script:ADTestRootName } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:ADTestRootName')
        }
        @{
            Case = 'a splat that was never assigned'
            Source = @('Start-Job @neverAssigned')
            Expected = @('splats @neverAssigned, whose table this test cannot read')
        }
        @{
            Case = 'an unread splat beside a block on the call'
            Source = @('Start-Job -InitializationScript { 1 } @neverAssigned')
            Expected = @('splats @neverAssigned, whose table this test cannot read')
        }
        @{
            Case = 'the last of two tables before the call'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Earlier } }'
                '$jobArgs = @{ ScriptBlock = { $script:Later } }'
                'Start-Job @jobArgs'
                '$jobArgs = @{ ScriptBlock = { $script:AfterTheCall } }'
            )
            Expected = @('uses $script:Later')
        }
        @{
            Case = 'a table assigned in a sibling function'
            Source = @(
                'function A { $jobArgs = @{ ScriptBlock = { $script:Elsewhere } } }'
                'function B { param($jobArgs) Start-Job @jobArgs }'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table assigned inside another job body'
            Source = @(
                'Start-Job -ScriptBlock { $jobArgs = @{ ScriptBlock = { 1 } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a call with no block at all'
            Source = @('Start-Job -Name x')
            Expected = @('passes no script block this test can read')
        }
        @{
            Case = 'a key set by member after the literal'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '$jobArgs.InitializationScript = { $script:Hidden }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a key set by index after the literal'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '$jobArgs[''InitializationScript''] = { $script:Hidden }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a key added by Add inside a nested block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '1 | ForEach-Object { $jobArgs.Add(''InitializationScript'', { $script:Hidden }) }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table built from another'
            Source = @(
                '$base = @{ InitializationScript = { $script:Hidden } }'
                '$jobArgs = $base + @{ ScriptBlock = { 1 } }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table copied from another'
            Source = @(
                '$base = @{ ScriptBlock = { $script:Hidden } }'
                '$jobArgs = $base.Clone()'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a literal added to the table'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '$jobArgs += @{ InitializationScript = { $script:Hidden } }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a key removed by Remove'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 }; Name = ''x'' }'
                '$jobArgs.Remove(''Name'')'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table emptied by Clear'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '$jobArgs.Clear()'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a key inserted into an ordered table'
            Source = @(
                '$jobArgs = [ordered]@{ ScriptBlock = { 1 } }'
                '$jobArgs.Insert(0, ''InitializationScript'', { $script:Hidden })'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a key removed from an ordered table by position'
            Source = @(
                '$jobArgs = [ordered]@{ Name = ''x''; ScriptBlock = { 1 } }'
                '$jobArgs.RemoveAt(0)'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table changed at file scope and splatted in a function'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '$jobArgs.InitializationScript = { $script:Hidden }'
                'function Start-Step { Start-Job @jobArgs }'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table changed at file scope after the function that splats it'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                'function Start-Step { Start-Job @jobArgs }'
                '$jobArgs.InitializationScript = { $script:Hidden }'
                'Start-Step'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a change after the call in a loop that runs the call again'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                'foreach ($round in 1..2) {'
                '    Start-Job @jobArgs'
                '    $jobArgs.InitializationScript = { $script:Hidden }'
                '}'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a change after the call in a ForEach-Object block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '1..2 | ForEach-Object {'
                '    Start-Job @jobArgs'
                '    $jobArgs.Add(''InitializationScript'', { $script:Hidden })'
                '}'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a loop that assigns the table again before each call'
            Source = @(
                'foreach ($round in 1..2) {'
                '    $jobArgs = @{ ScriptBlock = { $script:Shown } }'
                '    Start-Job @jobArgs'
                '    $jobArgs.Name = ''after'''
                '}'
            )
            Expected = @('uses $script:Shown')
        }
        @{
            Case = 'a table of the same name changed in a sibling function'
            Source = @(
                'function A { $jobArgs = @{}; $jobArgs.InitializationScript = { $script:Elsewhere } }'
                'function B { $jobArgs = @{ ScriptBlock = { $script:Shown } }; Start-Job @jobArgs }'
            )
            Expected = @('uses $script:Shown')
        }
        @{
            Case = 'a table replaced inside a ForEach-Object block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Shown } }'
                '1 | ForEach-Object { $jobArgs = @{ InitializationScript = { $script:Hidden }; ScriptBlock = { 1 } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Hidden', 'uses $script:Shown')
        }
        @{
            Case = 'a table replaced and changed inside a ForEach-Object block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '1 | ForEach-Object {'
                '    $jobArgs = @{ ScriptBlock = { 1 } }'
                '    $jobArgs.InitializationScript = { $script:Hidden }'
                '}'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'a table replaced inside a Where-Object block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Shown } }'
                '$null = 1 | Where-Object { $jobArgs = @{ ScriptBlock = { $script:Hidden } }; $true }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Hidden', 'uses $script:Shown')
        }
        @{
            Case = 'a table replaced inside a ForEach() method block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Shown } }'
                '$null = (1).ForEach({ $jobArgs = @{ ScriptBlock = { $script:Hidden } } })'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Hidden', 'uses $script:Shown')
        }
        @{
            Case = 'a table assigned in a loop that does not hold the call'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Shown } }'
                'foreach ($n in $names) { $jobArgs = @{ ScriptBlock = { $script:Hidden } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Hidden', 'uses $script:Shown')
        }
        @{
            Case = 'a table replaced in a dot-sourced block'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { 1 } }'
                '. { $jobArgs = @{ ScriptBlock = { $script:Shown } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Shown')
        }
        @{
            Case = 'a table of the same name assigned in a block run with &'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Shown } }'
                '& { $jobArgs = @{ InitializationScript = { $script:Elsewhere } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Shown')
        }
        @{
            Case = 'a table assigned and splatted in the same ForEach-Object block'
            Source = @(
                '1..2 | ForEach-Object {'
                '    $jobArgs = @{ ScriptBlock = { $script:Shown } }'
                '    Start-Job @jobArgs'
                '}'
            )
            Expected = @('uses $script:Shown')
        }
        @{
            Case = 'a table in each branch of an if and its else'
            Source = @(
                'if ($a) {'
                '    $jobArgs = @{ ScriptBlock = { $script:First } }'
                '} else {'
                '    $jobArgs = @{ ScriptBlock = { $script:Second } }'
                '}'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Second', 'uses $script:First')
        }
        @{
            Case = 'a table in each clause and the default of a switch'
            Source = @(
                'switch ($kind) {'
                '    ''a'' { $jobArgs = @{ ScriptBlock = { $script:First } } }'
                '    ''b'' { $jobArgs = @{ ScriptBlock = { 1 } } }'
                '    default { $jobArgs = @{ ScriptBlock = { $script:Third } } }'
                '}'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Third', 'uses $script:First')
        }
        @{
            Case = 'an if with no else, which lets the table before it through'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'if ($a) { $jobArgs = @{ ScriptBlock = { $script:Inside } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Inside', 'uses $script:Before')
        }
        @{
            Case = 'an if with no else and no table before it'
            Source = @(
                'if ($a) { $jobArgs = @{ ScriptBlock = { $script:Inside } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Inside')
        }
        @{
            Case = 'a branch whose table is built from another'
            Source = @(
                'if ($a) {'
                '    $jobArgs = @{ ScriptBlock = { $script:First } }'
                '} else {'
                '    $jobArgs = $base + @{ ScriptBlock = { 1 } }'
                '}'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:First')
        }
        @{
            Case = 'a change in one branch, which spoils that branch''s table only'
            Source = @(
                'if ($a) {'
                '    $jobArgs = @{ ScriptBlock = { $script:Kept } }'
                '} else {'
                '    $jobArgs = @{ ScriptBlock = { 1 } }'
                '    $jobArgs.Name = ''x'''
                '}'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Kept')
        }
        @{
            Case = 'a table in the other branch from the call'
            Source = @(
                'if ($a) {'
                '    $jobArgs = @{ ScriptBlock = { $script:Elsewhere } }'
                '} else {'
                '    Start-Job @jobArgs'
                '}'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'an if with no else nested in a branch'
            Source = @(
                'if ($a) {'
                '    $jobArgs = @{ ScriptBlock = { $script:Outer } }'
                '    if ($b) { $jobArgs = @{ ScriptBlock = { $script:Inner } } }'
                '} else {'
                '    $jobArgs = @{ ScriptBlock = { $script:Else } }'
                '}'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Else', 'uses $script:Inner', 'uses $script:Outer')
        }
        @{
            Case = 'a table in a try and in its catch'
            Source = @(
                'try { Get-Thing; $jobArgs = @{ ScriptBlock = { $script:Tried } } } catch { $jobArgs = @{ ScriptBlock = { $script:Caught } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Caught', 'uses $script:Tried')
        }
        @{
            Case = 'a catch that assigns nothing, after a body that may have stopped anywhere'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'try { $jobArgs = @{ ScriptBlock = { $script:Early } }; Get-Thing; $jobArgs = @{ ScriptBlock = { $script:Late } } } catch { Write-Warning ''x'' }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Late', 'uses $script:Early', 'uses $script:Before')
        }
        @{
            Case = 'a catch that throws, which never goes on to the call'
            Source = @(
                'try { $jobArgs = @{ ScriptBlock = { $script:Tried } } } catch { throw }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Tried')
        }
        @{
            Case = 'an else that returns and a catch that moves on to the next item'
            Source = @(
                'foreach ($item in $items) {'
                '    try { $jobArgs = @{ ScriptBlock = { $script:Tried } } } catch { continue }'
                '    Start-Job @jobArgs'
                '}'
                'function Start-Thing {'
                '    if ($a) { $jobArgs = @{ ScriptBlock = { $script:Given } } } else { return }'
                '    Start-Job @jobArgs'
                '}'
            )
            Expected = @('uses $script:Tried', 'uses $script:Given')
        }
        @{
            Case = 'a call in the finally, which runs after a catch that throws as well'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'try { $jobArgs = @{ ScriptBlock = { $script:Tried } } } catch { $jobArgs = @{ ScriptBlock = { $script:Caught } }; throw } finally { Start-Job @jobArgs }'
            )
            Expected = @('uses $script:Caught', 'uses $script:Tried', 'uses $script:Before')
        }
        @{
            Case = 'a call in the finally, after a branch of the catch that returns'
            Source = @(
                'try { Get-Thing } catch {'
                '    if ($a) { $jobArgs = @{ ScriptBlock = { $script:Given } } }'
                '    else { $jobArgs = @{ ScriptBlock = { $script:Left } }; return }'
                '} finally { Start-Job @jobArgs }'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Left', 'uses $script:Given')
        }
        @{
            Case = 'a call in one catch, which the other catch never reaches'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'try { $jobArgs = @{ ScriptBlock = { $script:Tried } }; Get-Thing } catch [System.IO.IOException] { $jobArgs = @{ ScriptBlock = { $script:Other } } } catch { Start-Job @jobArgs }'
            )
            Expected = @('uses $script:Tried', 'uses $script:Before')
        }
        @{
            Case = 'a change in a catch, after a body that assigned'
            Source = @(
                'try { $jobArgs = @{ ScriptBlock = { $script:Tried } }; Get-Thing } catch { $jobArgs.Name = ''x'' }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Tried')
        }
        @{
            Case = 'a change in a later clause of a switch, before the call for its next item'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'switch ($list) {'
                '    ''a'' { Start-Job @jobArgs }'
                '    ''b'' { $jobArgs.Name = ''x'' }'
                '}'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Before')
        }
        @{
            Case = 'a table and a change in the branch of an if the call is not in'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'if ($a) { $jobArgs = @{ ScriptBlock = { $script:Inside } }; $jobArgs.Name = ''x'' } else { Start-Job @jobArgs }'
            )
            Expected = @('uses $script:Before')
        }
        @{
            Case = 'the same inside a loop, where the change can run before the next call'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'foreach ($item in $items) {'
                '    if ($item) { $jobArgs.Name = ''x'' } else { Start-Job @jobArgs }'
                '}'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Before')
        }
        @{
            Case = 'a catch that assigns on one of its paths only'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'try { $jobArgs = @{ ScriptBlock = { $script:Early } }; Get-Thing; $jobArgs = @{ ScriptBlock = { $script:Late } } } catch { if ($a) { $jobArgs = @{ ScriptBlock = { $script:Caught } } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Caught', 'uses $script:Late', 'uses $script:Early', 'uses $script:Before')
        }
        @{
            Case = 'the same with no table before the try'
            Source = @(
                'try { Get-Thing; $jobArgs = @{ ScriptBlock = { $script:Tried } } } catch { if ($a) { $jobArgs = @{ ScriptBlock = { $script:Caught } } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Caught', 'uses $script:Tried')
        }
        @{
            Case = 'a branch of the body that assigns and then throws into the catch'
            Source = @(
                'try {'
                '    if ($a) { $jobArgs = @{ ScriptBlock = { $script:Thrown } }; throw ''x'' } else { $jobArgs = @{ ScriptBlock = { $script:Kept } } }'
                '} catch { if ($b) { $jobArgs = @{ ScriptBlock = { $script:Caught } } } }'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Caught', 'uses $script:Kept', 'uses $script:Thrown')
        }
        @{
            Case = 'a call in the finally, after a catch that may stop between its assignments'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'try { Get-Thing } catch { $jobArgs = @{ ScriptBlock = { $script:First } }; Get-Other; $jobArgs = @{ ScriptBlock = { $script:Second } } } finally { Start-Job @jobArgs }'
            )
            Expected = @('uses $script:Second', 'uses $script:First', 'uses $script:Before')
        }
        @{
            Case = 'a catch that assigns and throws, whose table the call never gets'
            Source = @(
                'try { $jobArgs = @{ ScriptBlock = { $script:Tried } }; Get-Thing } catch { $jobArgs = Get-Fallback; throw }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Tried')
        }
        @{
            Case = 'a change in a branch that returns'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'if ($a) { $jobArgs.Name = ''x''; Start-Process @jobArgs; return }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Before')
        }
        @{
            Case = 'a table in a branch that returns'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'if ($a) { $jobArgs = @{ ScriptBlock = { $script:Guard } }; return }'
                'Start-Job @jobArgs'
            )
            Expected = @('uses $script:Before')
        }
        @{
            Case = 'a branch that moves on to the next item, where its change is still there'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'foreach ($item in $items) {'
                '    if ($item -eq 1) { $jobArgs = Get-Fallback; continue }'
                '    elseif ($item -eq 2) { $jobArgs = @{ ScriptBlock = { $script:Second } } }'
                '    Start-Job @jobArgs'
                '}'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Second', 'uses $script:Before')
        }
        @{
            Case = 'a return in a begin block, after which the end block still runs'
            Source = @(
                'function Start-Step {'
                '    begin { $jobArgs = @{ ScriptBlock = { $script:Begun } }; if ($a) { return }; $jobArgs = @{ ScriptBlock = { $script:Later } } }'
                '    end { Start-Job @jobArgs }'
                '}'
            )
            Expected = @('uses $script:Later', 'uses $script:Begun')
        }
        @{
            Case = 'a table replaced after the function that splats it'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Before } }'
                'function Start-Step { Start-Job @jobArgs }'
                '$jobArgs = @{ ScriptBlock = { $script:After } }'
                'Start-Step'
            )
            Expected = @('uses $script:After', 'uses $script:Before')
        }
        @{
            Case = 'a function that assigns the name on one path and changes the outer table on another'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Outside } }'
                'function Set-Step { if ($a) { $jobArgs = @{ Name = 1 } }; $jobArgs.ScriptBlock = $block }'
                'Set-Step'
                'Start-Job @jobArgs'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read', 'uses $script:Outside')
        }
        @{
            Case = 'a parameter of the name, which hides the table around the function'
            Source = @(
                '$jobArgs = @{ ScriptBlock = { $script:Outside } }'
                'function Start-Step { param($jobArgs) Start-Job @jobArgs }'
            )
            Expected = @('splats @jobArgs, whose table this test cannot read')
        }
        @{
            Case = 'an ordered literal, a read of a key, and a change after the call'
            Source = @(
                '$jobArgs = [ordered]@{ ScriptBlock = { $script:Shown } }'
                'if ($jobArgs.ContainsKey(''Name'')) { $null = $jobArgs.Name }'
                'Start-Job @jobArgs'
                '$jobArgs.Name = ''after'''
            )
            Expected = @('uses $script:Shown')
        }
    ) {
        # The two tests above judge the blocks the module's calls are given. These pin the rules
        # that find them: a block in a splatted table is read whatever its key, the tables are
        # every one the variable can hold at the call on some path through the source, and a splat
        # or a call that cannot be read is a finding rather than something to pass over.
        $ast = [System.Management.Automation.Language.Parser]::ParseInput(
            ($Source -join "`n"), [ref]$null, [ref]$null)
        $calls = @(& $script:FindIsolatedCall -CommandName 'Start-Job' -Ast $ast)
        $found = @(foreach ($call in $calls) { & $script:JudgeIsolatedCall -Call $call -ModuleFunctions })

        $found | Should-BeCollection -Count $Expected.Count
        ($found -join '; ') | Should-Be ($Expected -join '; ')
    }

    It 'reads the edition and the platform in Get-TestRuntime and nowhere else' {
        # Get-TestRuntime decides once what the running PowerShell is, and everything that
        # differs by edition or operating system reads its answer. Six files had drifted back
        # to testing $PSVersionTable and $IsWindows for themselves, one of them by the major
        # version alone, which is how the same question comes to have several answers.
        # $PSEdition holds what $PSVersionTable.PSEdition holds, and $env:OS is the other way
        # two of those files asked whether this is Windows.
        $automatic = 'PSVersionTable', 'PSEdition', 'IsWindows', 'IsLinux', 'IsMacOS', 'IsCoreCLR', 'env:OS'
        $files = @(
            Get-Item -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psm1')
            foreach ($folder in 'Core', 'Providers', 'Public') {
                Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath $folder) -Filter *.ps1 -Recurse
            }
        )
        $files.Count | Should-BeGreaterThan 300

        $offending = @(
            foreach ($file in $files) {
                if ($file.Name -eq 'Get-TestRuntime.ps1') { continue }
                $ast = (& $script:GetParsed $file.FullName).Ast
                foreach ($read in Find-TestAstNode -Ast $ast -Type VariableExpressionAst -Where {
                        param($node)
                        $automatic -contains $node.VariablePath.UserPath
                    }) {
                    $relative = $file.FullName.Substring($script:ModuleRoot.Length + 1)
                    '{0}:{1} reads ${2}' -f $relative, $read.Extent.StartLineNumber, $read.VariablePath.UserPath
                }
            }
        )

        ($offending -join '; ') | Should-Be ''
    }

    It 'grows no array with += inside a loop' {
        # STY-40. Each += copies the whole array, which Windows PowerShell 5.1 does on every
        # pass. A collection is the output of the loop, or a List that is added to. A variable
        # counts as an array when any assignment gives it an array expression or an array literal,
        # and an entry of a hashtable counts when one is given that, so $index[$key] = @() and
        # then $index[$key] += $value is found too.
        #
        # A property is judged by its name across the whole module, and in a loop or out of
        # one. A name counts when any file gives a property of that name an array or a new
        # List, in a hashtable literal or by assignment: a result's lists are List[string] or
        # List[object] and are added to with Add(), and += on one does not fail. It leaves an
        # array in the list's place, copied on every pass from then on. The whole module is
        # read because a teardown takes its Removed and Errors from New-TestRemovalResult, in
        # another file.
        $script:ModuleSource.Count | Should-BeGreaterThan 300
        $language = 'System.Management.Automation.Language'
        $nameOf = {
            param($target)
            if ($target -is [System.Management.Automation.Language.VariableExpressionAst]) {
                $target.VariablePath.UserPath
            } elseif ($target -is [System.Management.Automation.Language.IndexExpressionAst] -and
                $target.Target -is [System.Management.Automation.Language.VariableExpressionAst]) {
                '{0}[]' -f $target.Target.VariablePath.UserPath
            } elseif ($target -is [System.Management.Automation.Language.MemberExpressionAst]) {
                '.{0}' -f $target.Member.Extent.Text
            }
        }
        $isArrayValue = {
            param($value)
            $value -is "$language.CommandExpressionAst" -and (
                $value.Expression -is "$language.ArrayExpressionAst" -or
                $value.Expression -is "$language.ArrayLiteralAst")
        }
        $isCollectionValue = {
            param($value)
            if (& $isArrayValue $value) { return $true }
            if ($value -isnot "$language.CommandExpressionAst") { return $false }
            $created = $value.Expression
            $created -is "$language.InvokeMemberExpressionAst" -and $created.Static -and
            $created.Member.Extent.Text -eq 'new' -and
            $created.Expression -is "$language.TypeExpressionAst" -and
            $created.Expression.TypeName.FullName -like 'System.Collections.Generic.List*'
        }
        $allAssignments = {
            param($ast)
            Find-TestAstNode -Ast $ast -Type AssignmentStatementAst
        }

        # The names of the properties that hold a collection anywhere in the module.
        $collectionProperties = @(
            foreach ($source in $script:ModuleSource) {
                foreach ($assignment in & $allAssignments $source.Ast) {
                    if ($assignment.Left -is "$language.MemberExpressionAst" -and
                        (& $isCollectionValue $assignment.Right)) {
                        & $nameOf $assignment.Left
                    }
                }
                foreach ($table in Find-TestAstNode -Ast $source.Ast -Type HashtableAst) {
                    foreach ($pair in $table.KeyValuePairs) {
                        $value = $pair.Item2
                        if ($value -is "$language.PipelineAst" -and $value.PipelineElements.Count -eq 1 -and
                            (& $isCollectionValue $value.PipelineElements[0])) {
                            '.{0}' -f $pair.Item1.Extent.Text.Trim("'", '"')
                        }
                    }
                }
            }
        ) | Sort-Object -Unique
        ($collectionProperties -contains '.Errors') | Should-BeTrue
        ($collectionProperties -contains '.Removed') | Should-BeTrue

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                $assignments = & $allAssignments $source.Ast
                $arrays = @(
                    foreach ($assignment in $assignments) {
                        if ($assignment.Left -isnot "$language.MemberExpressionAst" -and
                            (& $isArrayValue $assignment.Right)) {
                            & $nameOf $assignment.Left
                        }
                    }
                )
                foreach ($growth in $assignments) {
                    if ($growth.Operator -ne [System.Management.Automation.Language.TokenKind]::PlusEquals) {
                        continue
                    }
                    $name = & $nameOf $growth.Left
                    if (-not $name) { continue }
                    if ($growth.Left -is "$language.MemberExpressionAst") {
                        if ($collectionProperties -contains $name) {
                            '{0}:{1} {2}' -f $source.File, $growth.Extent.StartLineNumber, $growth.Extent.Text
                        }
                        continue
                    }
                    if ($arrays -notcontains $name) { continue }
                    $parent = $growth.Parent
                    while ($parent) {
                        $isLoop = $parent -is [System.Management.Automation.Language.LoopStatementAst] -or
                            ($parent -is [System.Management.Automation.Language.CommandAst] -and
                            $parent.GetCommandName() -eq 'ForEach-Object')
                        if ($isLoop) {
                            '{0}:{1} {2}' -f $source.Path, $growth.Extent.StartLineNumber, $growth.Extent.Text
                            break
                        }
                        $parent = $parent.Parent
                    }
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'leaves the empty-string check of a mandatory string to its binding' {
        # FUN-23. Mandatory binding already refuses $null and an empty string for a [string], so
        # [ValidateNotNullOrEmpty()] there adds nothing. It still means something on a parameter
        # that is optional in any of its sets, and there it stays.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                $parameters = Find-TestAstNode -Ast $source.Ast -Type ParameterAst
                foreach ($parameter in $parameters) {
                    $types = @($parameter.Attributes |
                            Where-Object { $_ -is [System.Management.Automation.Language.TypeConstraintAst] })
                    if ($types.Count -ne 1 -or $types[0].TypeName.GetReflectionType() -ne [string]) {
                        continue
                    }
                    $attributes = @($parameter.Attributes |
                            Where-Object { $_ -isnot [System.Management.Automation.Language.TypeConstraintAst] })
                    $validation = @($attributes | Where-Object { $_.TypeName.Name -eq 'ValidateNotNullOrEmpty' })
                    $sets = @($attributes | Where-Object { $_.TypeName.Name -eq 'Parameter' })
                    $mandatory = @($sets | Where-Object {
                            $argument = @($_.NamedArguments | Where-Object { $_.ArgumentName -eq 'Mandatory' })
                            $argument.Count -eq 1 -and
                            ($argument[0].ExpressionOmitted -or $argument[0].Argument.Extent.Text -eq '$true')
                        })
                    if ($validation.Count -gt 0 -and $sets.Count -gt 0 -and $mandatory.Count -eq $sets.Count) {
                        '{0}:{1} ${2}' -f $source.Path, $parameter.Extent.StartLineNumber,
                        $parameter.Name.VariablePath.UserPath
                    }
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'takes no secret as a string parameter' {
        # SEC-03. A parameter named for a password, a secret, a token or an API key is a
        # SecureString, or a PSCredential, so the plain value exists only in the function that
        # sends or protects it. The names listed here end the same way and hold no secret.
        $notSecrets = @{
            # The name or id of an SSWS token to revoke, not the token.
            RevokeApiToken = 'New-OktaEnvironment.ps1', 'New-OktaServiceApp.ps1'
        }
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                foreach ($found in @(Get-TestSecretParameter -Ast $source.Ast)) {
                    $files = @()
                    if ($notSecrets.ContainsKey($found.Name)) { $files = $notSecrets[$found.Name] }
                    if ($files -contains $source.File) { continue }
                    '{0}:{1} [{2}]${3}' -f $source.Path, $found.Line, $found.Type, $found.Name
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'never assigns to a parameter of the function it is in' {
        # STY-16. Variable names ignore case, so a local that shares a parameter's name replaces
        # what the caller passed: New-OktaUserType's loop once overwrote its -TypeName filter.
        # A default that depends on the session is filled into a local of another name. A write
        # is an assignment, each name on the left of a multiple assignment, a foreach variable,
        # or ++ and --. A block or a nested function that declares the same name as a parameter
        # of its own is its own scope and is left out; one that does not is still the function's.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findParameterWrite = {
            param($Ast, [string]$Path)

            $declared = {
                param($Node)
                $parameters = $null
                if ($Node -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                    $parameters = $Node.Parameters
                    if ($Node.Body.ParamBlock) { $parameters = $Node.Body.ParamBlock.Parameters }
                } elseif ($Node -is [System.Management.Automation.Language.ScriptBlockAst] -and $Node.ParamBlock) {
                    $parameters = $Node.ParamBlock.Parameters
                }
                @($parameters | Where-Object { $_ } | ForEach-Object { $_.Name.VariablePath.UserPath })
            }
            $incrementKinds = 'PlusPlus', 'MinusMinus', 'PostfixPlusPlus', 'PostfixMinusMinus'

            $functions = Find-TestAstNode -Ast $Ast -Type FunctionDefinitionAst
            foreach ($function in $functions) {
                $names = @(& $declared $function)
                if ($names.Count -eq 0) { continue }

                $targets = foreach ($node in $function.Body.FindAll({ $true }, $true)) {
                    $written = @()
                    if ($node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                        $written = if ($node.Left -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                            $node.Left.Elements
                        } else {
                            $node.Left
                        }
                    } elseif ($node -is [System.Management.Automation.Language.ForEachStatementAst]) {
                        $written = $node.Variable
                    } elseif ($node -is [System.Management.Automation.Language.UnaryExpressionAst] -and
                        $incrementKinds -contains [string]$node.TokenKind) {
                        $written = $node.Child
                    }
                    foreach ($target in $written) {
                        if ($target -is [System.Management.Automation.Language.ConvertExpressionAst]) {
                            $target = $target.Child
                        }
                        if ($target -is [System.Management.Automation.Language.VariableExpressionAst] -and
                            $target.VariablePath.IsUnqualified -and
                            $names -contains $target.VariablePath.UserPath) {
                            $target
                        }
                    }
                }

                foreach ($target in $targets) {
                    $name = $target.VariablePath.UserPath
                    $ownScope = $true
                    $parent = $target.Parent
                    while ($null -ne $parent -and $parent -ne $function.Body) {
                        if (@(& $declared $parent) -contains $name) {
                            $ownScope = $false
                            break
                        }
                        $parent = $parent.Parent
                    }
                    if ($ownScope) {
                        '{0}:{1} {2} ${3}' -f $Path, $target.Extent.StartLineNumber, $function.Name, $name
                    }
                }
            }
        }

        # The rule itself, on one snippet holding every form it must refuse and the one it allows.
        $snippet = @(
            'function Test-Write {'
            '    param($Name, $Other, $Count, $Connection, $Uri)'
            '    $Name = 1'
            '    foreach ($Other in 1, 2) { }'
            '    $first, $Count = 1, 2'
            '    $Count++'
            '    $send = { param($Body) $Connection = $null }'
            '    $own = { param($Uri) $Uri = 2 }'
            '    $reader = $null; $line = $reader.ReadLine()'
            '}'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findParameterWrite $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ')[-1] })
        ($found -join ',') | Should-Be '$Name,$Other,$Count,$Count,$Connection'

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                & $findParameterWrite $source.Ast $source.Path
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'never falls back to a prompt for a value or a confirmation' {
        # SEC-05 and FUN-32. Read-Host, Get-Credential and the host's own prompt methods wait for
        # an answer a scheduled task or a CI runner cannot give, and Read-Host there reads end of
        # input and carries on. A missing value is an error that names it, and a teardown asks
        # through Confirm-TestTeardown, the one place ShouldContinue is called, which takes a
        # session that cannot answer as a refusal. A module-qualified call is caught by its last
        # segment. ReadLine and Prompt are ordinary methods too, as on a StreamReader, so they are
        # refused only on the host or the console. Help examples are comments and are not counted.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findPrompt = {
            param($Ast, [string]$Path)

            $prompts = 'Read-Host', 'Get-Credential'
            $hostPrompts = 'ReadLine', 'ReadLineAsSecureString', 'ReadKey', 'PromptForCredential',
            'PromptForChoice', 'Prompt'
            $hostReceivers = '$Host', '$Host.UI', '$Host.UI.RawUI'
            $consoleTypes = 'Console', 'System.Console'
            $isHelper = (Split-Path -Path $Path -Leaf) -eq 'Confirm-TestTeardown.ps1'

            $calls = Find-TestAstNode -Ast $Ast -Type CommandAst -Where {
                param($node)
                $null -ne $node.GetCommandName()
            }
            foreach ($call in $calls) {
                if ($prompts -contains $call.GetCommandName().Split([char]'\')[-1]) {
                    '{0}:{1} {2}' -f $Path, $call.Extent.StartLineNumber, $call.GetCommandName()
                }
            }

            $members = Find-TestAstNode -Ast $Ast -Type InvokeMemberExpressionAst -Where {
                param($node)
                $node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]
            }
            foreach ($member in $members) {
                $name = $member.Member.Value
                $onHost = $hostReceivers -contains $member.Expression.Extent.Text
                $onConsole = $member.Static -and
                $member.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and
                $consoleTypes -contains $member.Expression.TypeName.FullName
                $refused = ($hostPrompts -contains $name -and ($onHost -or $onConsole)) -or
                ($name -eq 'ShouldContinue' -and -not $isHelper)
                if ($refused) {
                    '{0}:{1} .{2}()' -f $Path, $member.Extent.StartLineNumber, $name
                }
            }
        }

        # The rule itself, on one snippet holding every form it must refuse and two it allows.
        $snippet = @(
            'Microsoft.PowerShell.Utility\Read-Host -Prompt x'
            '$Host.UI.PromptForChoice(1, 2, 3, 4)'
            '$host.ui.ReadLine()'
            '$Host.UI.RawUI.ReadKey()'
            '[Console]::ReadLine()'
            '$PSCmdlet.ShouldContinue(1, 2)'
            '$reader = $null; $line = $reader.ReadLine()'
            '$text = [System.IO.StreamReader]::new($stream).ReadLine()'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findPrompt $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ', 2)[-1] })
        $expected = 'Microsoft.PowerShell.Utility\Read-Host', '.PromptForChoice()', '.ReadLine()', '.ReadKey()',
            '.ReadLine()', '.ShouldContinue()'
        ($found -join ',') | Should-Be ($expected -join ',')

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                & $findPrompt $source.Ast $source.Path
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'declares the named type of the module function it returns, not PSCustomObject' {
        # FUN-10, for a function that builds nothing itself and returns what another function in
        # the module built: the seven provider verifiers return New-TestEnvironmentVerification.
        # Where every value it returns comes from one such call, and the called function names
        # its type, the caller names the same type: not PSCustomObject, and not a name that
        # drifted from the called function's.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findForwardedOutputType = {
            param([object[]]$Sources)

            $isFunction = {
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
            }
            $declared = @{}
            foreach ($source in $Sources) {
                foreach ($function in $source.Ast.FindAll($isFunction, $true)) {
                    $paramBlock = $function.Body.ParamBlock
                    if ($null -eq $paramBlock) { continue }
                    $outputType = @($paramBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'OutputType' })
                    if ($outputType.Count -eq 1) { $declared[$function.Name] = $outputType[0].Extent.Text }
                }
            }

            foreach ($source in $Sources) {
                foreach ($function in $source.Ast.FindAll($isFunction, $true)) {
                    if (-not $declared.ContainsKey($function.Name)) { continue }
                    $unnamed = $declared[$function.Name] -match '^\[OutputType\(\[PSCustomObject\]\)\]$'
                    $ownNames = @([regex]::Matches($declared[$function.Name], "'([^']+)'") |
                            ForEach-Object { $_.Groups[1].Value })
                    if (-not $unnamed -and $ownNames.Count -eq 0) { continue }

                    $returns = @(Find-TestAstNode -Ast $function.Body -Type ReturnStatementAst -Where {
                            param($node)
                            $null -ne $node.Pipeline
                        })
                    $types = @(foreach ($return in $returns) {
                            $elements = @($return.Pipeline.PipelineElements)
                            $name = $null
                            if ($elements.Count -eq 1 -and
                                $elements[0] -is [System.Management.Automation.Language.CommandAst]) {
                                $name = $elements[0].GetCommandName()
                            }
                            if ($null -ne $name -and $declared.ContainsKey($name) -and
                                $declared[$name] -match "^\[OutputType\('([^']+)'\)\]$") {
                                $Matches[1]
                            } else {
                                ''
                            }
                        })
                    $distinct = @($types | Sort-Object -Unique)
                    if ($distinct.Count -eq 1 -and $distinct[0] -ne '' -and
                        ($unnamed -or $ownNames -notcontains $distinct[0])) {
                        '{0}:{1} {2} {3}' -f $source.Path, $function.Extent.StartLineNumber, $function.Name,
                        $distinct[0]
                    }
                }
            }
        }

        # The rule itself, on one snippet holding the form it refuses and those it leaves alone.
        $snippet = @(
            'function New-Named { [OutputType(''Named'')] param() [PSCustomObject]@{ PSTypeName = ''Named'' } }'
            'function Get-Forward { [OutputType([PSCustomObject])] param() return New-Named }'
            'function Get-Declared { [OutputType(''Named'')] param() return New-Named }'
            'function Get-Other {'
            '    [OutputType([PSCustomObject])] param()'
            '    if ($true) { return New-Named }'
            '    return [PSCustomObject]@{ Name = 1 }'
            '}'
            'function Get-Piped {'
            '    [OutputType([PSCustomObject])] param() return New-Named | Select-Object -First 1'
            '}'
            'function Get-Drifted { [OutputType(''Old'')] param() return New-Named }'
        ) -join [Environment]::NewLine
        $snippetSource = [PSCustomObject]@{
            Path = 'snippet'
            Ast = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        }
        $found = @(& $findForwardedOutputType @($snippetSource) | ForEach-Object { ($_ -split ' ', 2)[-1] })
        ($found -join ',') | Should-Be 'Get-Forward Named,Get-Drifted Named'

        $offending = @(& $findForwardedOutputType $script:ModuleSource)

        $offending | Should-BeCollection @()
    }

    It 'takes a flag as a switch, never as a bool, and lets a PSCredential take a user name' {
        # FUN-20: a [bool] parameter has to be passed as -Name:$false, and one that defaults to
        # $true cannot be turned off any other way; a switch says the same thing and reads as a
        # flag. SEC-03: [Credential()] on a PSCredential parameter lets a caller pass a user name
        # and be asked for the password, as the built-in cmdlets do. A $null passed on to such a
        # parameter stays $null on both editions, so it never asks on its own.
        $script:ModuleSource.Count | Should-BeGreaterThan 300
        $credentialType = [System.Management.Automation.PSCredential]
        $credentialAttribute = [System.Management.Automation.CredentialAttribute]

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                # A function's parameters only. A local script block called as & $block $true
                # is not a command, and nobody types its flags.
                $parameters = Find-TestAstNode -Ast $source.Ast -Type ParameterAst -Where {
                    param($node)
                    (
                        $node.Parent -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
                        $node.Parent.Parent.Parent -is [System.Management.Automation.Language.FunctionDefinitionAst])
                }
                foreach ($parameter in $parameters) {
                    $types = @($parameter.Attributes |
                            Where-Object { $_ -is [System.Management.Automation.Language.TypeConstraintAst] } |
                            ForEach-Object { $_.TypeName.GetReflectionType() })
                    $others = @($parameter.Attributes |
                            Where-Object { $_ -isnot [System.Management.Automation.Language.TypeConstraintAst] } |
                            ForEach-Object { $_.TypeName.GetReflectionAttributeType() })
                    $name = $parameter.Name.VariablePath.UserPath
                    if ($types -contains [bool]) {
                        '{0}:{1} [bool]${2}' -f $source.Path, $parameter.Extent.StartLineNumber, $name
                    }
                    if ($types -contains $credentialType -and $others -notcontains $credentialAttribute) {
                        '{0}:{1} [PSCredential]${2} without [Credential()]' -f
                        $source.Path, $parameter.Extent.StartLineNumber, $name
                    }
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'declares the named type a function emits, not PSCustomObject' {
        # FUN-10: [OutputType([PSCustomObject])] says nothing a caller can use, and where every
        # object a function builds carries one PSTypeName, the attribute can name it. Functions
        # that also build an unnamed object, or none, are left to the rest of that work. A
        # declared name is a second copy of the PSTypeName, so where every object carries one
        # name the declaration must list it, or a renamed PSTypeName leaves a stale declaration.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findUnnamedOutputType = {
            param($Ast, [string]$Path)

            $functions = Find-TestAstNode -Ast $Ast -Type FunctionDefinitionAst
            foreach ($function in $functions) {
                $paramBlock = $function.Body.ParamBlock
                if ($null -eq $paramBlock) { continue }
                $outputType = @($paramBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'OutputType' })
                if ($outputType.Count -eq 0) { continue }
                $unnamed = $outputType[0].Extent.Text -match '\[PSCustomObject\]'
                $ownNames = @(foreach ($argument in $outputType[0].PositionalArguments) {
                        if ($argument -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                            $argument.Value
                        }
                    })
                if (-not $unnamed -and $ownNames.Count -eq 0) { continue }

                $literals = @(Find-TestAstNode -Ast $function.Body -Type ConvertExpressionAst -Where {
                        param($node)
                        $node.Type.TypeName.Name -eq 'PSCustomObject' -and
                        $node.Child -is [System.Management.Automation.Language.HashtableAst]
                    })
                if ($literals.Count -eq 0) { continue }
                $typeNames = @(foreach ($literal in $literals) {
                        $pair = @($literal.Child.KeyValuePairs |
                                Where-Object { $_.Item1.Extent.Text -eq 'PSTypeName' })
                        if ($pair.Count -eq 0) { '' } else { $pair[0].Item2.Extent.Text }
                    })
                $distinct = @($typeNames | Sort-Object -Unique)
                if ($distinct.Count -eq 1 -and $distinct[0] -ne '' -and
                    ($unnamed -or $ownNames -notcontains $distinct[0].Trim('''', '"'))) {
                    '{0}:{1} {2} {3}' -f $Path, $function.Extent.StartLineNumber, $function.Name, $distinct[0]
                }
            }
        }

        # The rule itself, on one snippet holding the form it refuses and those it leaves alone.
        $snippet = @(
            'function Get-Named {'
            '    [OutputType([PSCustomObject])] param() [PSCustomObject]@{ PSTypeName = ''Named'' }'
            '}'
            'function Get-Declared { [OutputType(''Named'')] param() [PSCustomObject]@{ PSTypeName = ''Named'' } }'
            'function Get-Unnamed { [OutputType([PSCustomObject])] param() [PSCustomObject]@{ Name = 1 } }'
            'function Get-Mixed {'
            '    [OutputType([PSCustomObject])] param()'
            '    [PSCustomObject]@{ PSTypeName = ''Named''; Inner = [PSCustomObject]@{ Name = 1 } }'
            '}'
            'function Get-Two {'
            '    [OutputType([PSCustomObject], [string])] param()'
            '    [PSCustomObject]@{ PSTypeName = ''One'' }'
            '    [PSCustomObject]@{ PSTypeName = ''One'' }'
            '}'
            'function Get-Drifted { [OutputType(''Old'')] param() [PSCustomObject]@{ PSTypeName = ''New'' } }'
            'function Get-Also {'
            '    [OutputType(''One'', [string])] param() [PSCustomObject]@{ PSTypeName = ''One'' }'
            '}'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findUnnamedOutputType $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ', 2)[-1] })
        ($found -join ',') | Should-Be "Get-Named 'Named',Get-Two 'One',Get-Drifted 'New'"

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                & $findUnnamedOutputType $source.Ast $source.Path
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'declares an output type for every module function, and never a bare PSCustomObject' {
        # FUN-10, the whole of it: [OutputType([PSCustomObject])] says nothing a caller can use, and
        # a function with no declaration says less. An object the module builds carries a
        # PSTypeName and is declared by it; what a service, a file or a cmdlet returned as it came
        # is declared [object]. The seed generators under Data and Tools are scripts, not module
        # functions. The type is judged, not its spelling: [psobject] is the same type as
        # [PSCustomObject], and either can be written with its namespace, as an array or as a
        # string.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findUndeclaredOutputType = {
            param($Ast, [string]$Path)

            $bare = 'PSCustomObject', 'PSObject', 'System.Management.Automation.PSCustomObject',
                'System.Management.Automation.PSObject'
            $functions = Find-TestAstNode -Ast $Ast -Type FunctionDefinitionAst
            foreach ($function in $functions) {
                $paramBlock = $function.Body.ParamBlock
                $outputType = @()
                if ($null -ne $paramBlock) {
                    $outputType = @($paramBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'OutputType' })
                }
                $where = '{0}:{1} {2}' -f $Path, $function.Extent.StartLineNumber, $function.Name
                if ($outputType.Count -eq 0) {
                    "$where declares no output type"
                    continue
                }
                $declared = @(& $script:ReadDeclaredOutputType $function)
                if ($declared.Count -eq 0) {
                    "$where declares an output type that names nothing"
                }
                foreach ($name in $declared) {
                    # -contains compares without case, as a type name is resolved.
                    if ($bare -contains ($name -replace '[\[\]\s,]+$').Trim()) {
                        "$where declares $name"
                    }
                }
            }
        }

        # The rule itself, on one snippet holding every spelling it refuses and what it allows.
        $snippet = @(
            'function Get-None { param() }'
            'function Get-NoParam { 1 }'
            'function Get-Empty { [OutputType()] param() }'
            'function Get-Custom { [OutputType([PSCustomObject])] param() }'
            'function Get-Lower { [OutputType([pscustomobject])] param() }'
            'function Get-Object { [OutputType([psobject])] param() }'
            'function Get-FullCustom { [OutputType([System.Management.Automation.PSCustomObject])] param() }'
            'function Get-FullObject { [OutputType([System.Management.Automation.PSObject])] param() }'
            'function Get-Array { [OutputType([PSCustomObject[]])] param() }'
            'function Get-ObjectArray { [OutputType([psobject[]])] param() }'
            'function Get-FullArray { [OutputType([System.Management.Automation.PSObject[]])] param() }'
            'function Get-Text { [OutputType(''PSCustomObject'')] param() }'
            'function Get-TextObject { [OutputType("PSObject")] param() }'
            'function Get-TextArray { [OutputType(''System.Management.Automation.PSCustomObject[]'')] param() }'
            'function Get-Second { [OutputType(''Named'', [psobject])] param() }'
            'function Get-Split { [OutputType(''Named'')] [OutputType([PSCustomObject])] param() }'
            'function Get-Named { [OutputType(''Named'')] param() }'
            'function Get-Raw { [OutputType([object])] param() }'
            'function Get-Typed { [OutputType([string], [void])] param() }'
            'function Get-NamedLike { [OutputType(''PSObjectReport'', [Example.PSObject])] param() }'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findUndeclaredOutputType $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ', 2)[-1] })
        $found | Should-BeCollection -Count 16
        $found[0] | Should-Be 'Get-None declares no output type'
        $found[1] | Should-Be 'Get-NoParam declares no output type'
        $found[2] | Should-Be 'Get-Empty declares an output type that names nothing'
        $found[3] | Should-Be 'Get-Custom declares PSCustomObject'
        $found[4] | Should-Be 'Get-Lower declares pscustomobject'
        $found[5] | Should-Be 'Get-Object declares psobject'
        $found[6] | Should-Be 'Get-FullCustom declares System.Management.Automation.PSCustomObject'
        $found[7] | Should-Be 'Get-FullObject declares System.Management.Automation.PSObject'
        $found[8] | Should-Be 'Get-Array declares PSCustomObject[]'
        $found[9] | Should-Be 'Get-ObjectArray declares psobject[]'
        $found[10] | Should-Be 'Get-FullArray declares System.Management.Automation.PSObject[]'
        $found[11] | Should-Be 'Get-Text declares PSCustomObject'
        $found[12] | Should-Be 'Get-TextObject declares PSObject'
        $found[13] | Should-Be 'Get-TextArray declares System.Management.Automation.PSCustomObject[]'
        $found[14] | Should-Be 'Get-Second declares psobject'
        $found[15] | Should-Be 'Get-Split declares PSCustomObject'

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                if ($source.Path -match '[\\/](Data|Tools)[\\/]') { continue }
                & $findUndeclaredOutputType $source.Ast $source.Path
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'declares on each dispatcher the output types its provider commands declare' {
        # A dispatcher returns whatever the active provider's command returns, so its declaration
        # is the union of theirs, less [void]. Written out by hand it drifts the first time a
        # provider renames a type or a new provider arrives; read from the source it cannot.
        #
        # What makes a function a dispatcher is read from its dynamicparam block, which asks
        # Get-TestProviderParameter for the parameters of '<pattern>' -f $script:ActiveProvider,
        # and not from the call that is then judged: a dispatcher that stops asking
        # Resolve-TestProviderCommand for that pattern is a failure by name, not one fewer to look at. The
        # dispatchers are also listed by name below, so one that stops asking the helper that way
        # fails the list; adding or removing a dispatcher means changing it.
        $findDispatcher = {
            param($Function)
            $dynamicParam = $Function.Body.DynamicParamBlock
            if ($null -eq $dynamicParam) { return }
            $calls = @($dynamicParam.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -eq 'Get-TestProviderParameter'
                    }, $true))
            foreach ($call in $calls) {
                $formats = @($call.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                            $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Format -and
                            $node.Left -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                            $node.Right.Extent.Text -eq '$script:ActiveProvider'
                        }, $true))
                if ($formats.Count -gt 0) {
                    $formats[0].Left.Value
                    return
                }
            }
        }
        $callOperator = [System.Management.Automation.Language.TokenKind]::Ampersand
        $findResolvedFormat = {
            param($Function)
            $beginBlock = $Function.Body.BeginBlock
            $processBlock = $Function.Body.ProcessBlock
            if ($null -eq $beginBlock -or $null -eq $processBlock) { return }
            $assignments = $beginBlock.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                    $node.Right.Extent.Text -cmatch '^Resolve-TestProviderCommand -NameFormat ''([^'']+)''$'
                }, $true)
            foreach ($assignment in $assignments) {
                # The name that was found is the one that runs.
                $variable = $assignment.Left.Extent.Text
                $runs = @($processBlock.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.CommandAst] -and
                            $node.InvocationOperator -eq $callOperator -and
                            $node.CommandElements[0].Extent.Text -eq $variable
                        }, $true))
                if ($runs.Count -gt 0) {
                    [regex]::Match($assignment.Right.Extent.Text, "'([^']+)'").Groups[1].Value
                }
            }
        }

        $byName = @{}
        foreach ($source in $script:ModuleSource) {
            foreach ($function in Find-TestAstNode -Ast $source.Ast -Type FunctionDefinitionAst) {
                $byName[$function.Name] = $function
            }
        }
        $providers = @(Get-ChildItem -LiteralPath (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -Directory |
                ForEach-Object { $_.Name })

        $judged = [System.Collections.Generic.List[string]]::new()
        $offending = @(
            foreach ($source in @($script:ModuleSource | Where-Object { $_.Path -like 'Public*' })) {
                $functions = @(Find-TestAstNode -Ast $source.Ast -Type FunctionDefinitionAst)
                foreach ($dispatcher in $functions) {
                    $pattern = & $findDispatcher $dispatcher
                    if ($null -eq $pattern) { continue }
                    $judged.Add($dispatcher.Name)
                    if (@(& $findResolvedFormat $dispatcher) -cnotcontains $pattern) {
                        "{0}: does not run what Resolve-TestProviderCommand finds for '{1}'" -f
                            $dispatcher.Name, $pattern
                    }
                    $expected = @(
                        foreach ($provider in $providers) {
                            $name = $pattern -f $provider
                            if ($byName.ContainsKey($name)) { & $script:ReadDeclaredOutputType $byName[$name] }
                        }
                    ) | Where-Object { $_ -ne 'void' } | Sort-Object -Unique
                    if (@($expected).Count -eq 0) {
                        "{0}: no provider command matches '{1}' and declares a type" -f $dispatcher.Name, $pattern
                    }
                    $actual = @(& $script:ReadDeclaredOutputType $dispatcher) | Sort-Object -Unique
                    if ((@($expected) -join ',') -cne (@($actual) -join ',')) {
                        '{0}: declares {1}; its providers declare {2}' -f
                            $dispatcher.Name, (@($actual) -join ', '), (@($expected) -join ', ')
                    }
                }
            }
        )

        $expectedDispatchers = @(
            'Disconnect-TestEnvironment'
            'Get-TestAccessToken'
            'Get-TestEnvironmentReport'
            'Get-TestServiceApp'
            'New-TestEnvironment'
            'New-TestServiceApp'
            'Remove-TestEnvironment'
            'Test-TestEnvironment'
            'Update-TestContainment'
        )
        (@($judged | Sort-Object) -join ', ') | Should-Be ($expectedDispatchers -join ', ')
        $offending | Should-BeCollection @()
    }

    It 'lists [string] among the declared types where -AsPlainText returns text' {
        # FUN-10 and DOC-06: -AsPlainText turns a token or a password into a string, so a function
        # that offers it declares [string] beside the object it returns otherwise, as its help
        # says, whichever provider it belongs to.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findPlainTextWithoutString = {
            param($Ast, [string]$Path)

            $functions = Find-TestAstNode -Ast $Ast -Type FunctionDefinitionAst
            foreach ($function in $functions) {
                $paramBlock = $function.Body.ParamBlock
                if ($null -eq $paramBlock) { continue }
                $parameterNames = @($paramBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
                if ($parameterNames -notcontains 'AsPlainText') { continue }

                $declaredTypes = @($paramBlock.Attributes |
                        Where-Object { $_.TypeName.Name -eq 'OutputType' } |
                        ForEach-Object { $_.PositionalArguments } |
                        Where-Object { $_ -is [System.Management.Automation.Language.TypeExpressionAst] } |
                        ForEach-Object { $_.TypeName.GetReflectionType() })
                if ($declaredTypes -notcontains [string]) {
                    '{0}:{1} {2}' -f $Path, $function.Extent.StartLineNumber, $function.Name
                }
            }
        }

        $snippet = @(
            'function Get-Both { [OutputType(''Token'', [string])] param([switch]$AsPlainText) }'
            'function Get-Missing { [OutputType(''Token'')] param([switch]$AsPlainText) }'
            'function Get-Plain { [OutputType(''Token'')] param([switch]$Raw) }'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findPlainTextWithoutString $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ')[-1] })
        ($found -join ',') | Should-Be 'Get-Missing'

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                & $findPlainTextWithoutString $source.Ast $source.Path
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'tidies up its own jobs without a question and in a preview too' {
        # Remove-Job and Stop-Job support ShouldProcess, so they inherit -WhatIf and -Confirm from the
        # command that started the job. A preview then kept each job and printed its whole script block
        # as the target, and -Confirm asked about a job that the person never heard of.
        $calls = @(foreach ($source in $script:ModuleSource) {
                $found = Find-TestAstNode -Ast $source.Ast -Type CommandAst -Where {
                    param($node)
                    $node.GetCommandName() -in 'Remove-Job', 'Stop-Job'
                }
                foreach ($call in $found) {
                    $switchedOff = @($call.CommandElements | Where-Object {
                            $_ -is [System.Management.Automation.Language.CommandParameterAst] -and
                            $_.ParameterName -in 'WhatIf', 'Confirm' -and "$($_.Argument)" -eq '$false'
                        })
                    [PSCustomObject]@{
                        Place = '{0}:{1}' -f $source.Path, $call.Extent.StartLineNumber
                        Pinned = $switchedOff.Count -eq 2
                    }
                }
            })

        $calls.Count | Should-BeGreaterThan 0
        @($calls | Where-Object { -not $_.Pinned } | ForEach-Object { $_.Place }) | Should-BeCollection @()
    }

    It 'lets no other condition decide in place of ShouldProcess' {
        # -WhatIf beats -Force on every command. "if ($Force -or $PSCmdlet.ShouldProcess(...))"
        # never calls ShouldProcess under -Force, so -Force -WhatIf makes the change, and the
        # form was once written in two teardown functions. The other order calls it and then
        # ignores its answer. "if (-not $Force -and -not $PSCmdlet.ShouldProcess(...)) { return }"
        # is the same guard turned round. So an answer that is not negated may only be combined
        # with -and, and a negated one only with -or. A variable that is assigned the answer,
        # alone or combined, is followed to every read of it in its scope.
        # The answer has to end as the condition of an if or a loop, as a Where-Object filter, or
        # in an assignment. A form that is none of these is reported, because it was not judged.
        # Two things are not seen, because no expression holds them: a change written in both
        # branches of "if ($Force) { } elseif ($PSCmdlet.ShouldProcess(...)) { }", and a variable
        # that is given another value besides the answer.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        # New-OktaLinkedObject lists a definition that was there or was made, and goes on to the
        # links when there is one or when a preview declined it. The variable guards no change
        # in either place: the creation itself is under "if ($createDefinition)".
        $exceptions = @('New-OktaLinkedObject $createDefinition')

        $findOverruledShouldProcess = {
            param($Ast, [string]$Path)

            $language = 'System.Management.Automation.Language'
            $wrappers = @("$language.ParenExpressionAst", "$language.PipelineAst",
                "$language.CommandExpressionAst")
            $conditionHolders = @("$language.IfStatementAst", "$language.WhileStatementAst",
                "$language.DoWhileStatementAst", "$language.DoUntilStatementAst")
            # The variable an assignment writes, without the type it may be written with.
            $getTarget = {
                param($Left)
                while ($Left -is "$language.AttributedExpressionAst") { $Left = $Left.Child }
                if ($Left -is "$language.VariableExpressionAst") { $Left }
            }
            $calls = Find-TestAstNode -Ast $Ast -Type InvokeMemberExpressionAst -Where {
                param($node)
                $node.Member.Extent.Text.Trim("'", '"') -eq 'ShouldProcess'
            }

            # Every place an answer is read, with whether it has been negated on the way there:
            # the calls, then the reads of each variable an answer is assigned to.
            $answers = [System.Collections.Generic.Queue[object]]::new()
            foreach ($call in $calls) {
                $answers.Enqueue(@{ Node = $call; IsNegated = $false; Variable = '' })
            }
            $followed = [System.Collections.Generic.HashSet[string]]::new()
            while ($answers.Count -gt 0) {
                $answer = $answers.Dequeue()
                $isNegated = $answer.IsNegated
                $child = $answer.Node
                $problem = $null
                while ($null -eq $problem) {
                    $node = $child.Parent
                    if ($wrappers -contains $node.GetType().FullName) {
                        if ($node -is "$language.PipelineAst" -and $node.PipelineElements.Count -gt 1) {
                            $problem = 'is piped'
                        }
                    } elseif ($node -is "$language.ConvertExpressionAst") {
                        # A string made from $false is true, so only a cast to a Boolean keeps it.
                        if ($node.Type.TypeName.FullName -notin 'bool', 'switch') { $problem = 'is converted' }
                    } elseif ($node -is "$language.UnaryExpressionAst" -and
                        $node.TokenKind -in 'Not', 'Exclaim') {
                        $isNegated = -not $isNegated
                    } elseif ($node -is "$language.BinaryExpressionAst") {
                        $allowedOperator = if ($isNegated) { 'Or' } else { 'And' }
                        if ($node.Operator -ne $allowedOperator) { $problem = 'is overruled' }
                    } elseif ($node -is "$language.AssignmentStatementAst") {
                        # A variable with a qualifier, such as $script:go, can be read in any
                        # function, and $null throws the answer away.
                        $target = & $getTarget $node.Left
                        if ($null -eq $target -or $node.Operator -ne 'Equals' -or
                            -not $target.VariablePath.IsUnqualified -or
                            $target.VariablePath.UserPath -eq 'null') {
                            $problem = 'is kept where it cannot be followed'
                            continue
                        }
                        if ($followed.Add(('{0} {1}' -f $node.Extent.StartOffset, $isNegated))) {
                            $name = $target.VariablePath.UserPath
                            $scope = Get-TestVariableScope -Ast $node
                            foreach ($read in Find-TestAstNode -Ast $scope -Type VariableExpressionAst) {
                                # $local:go reads $go.
                                $readName = $read.VariablePath.UserPath -replace '^(local|private):'
                                if ($readName -ne $name) { continue }
                                $holder = $read
                                while ($holder.Parent -is "$language.AttributedExpressionAst") {
                                    $holder = $holder.Parent
                                }
                                if ($holder.Parent -is "$language.AssignmentStatementAst" -and
                                    $holder.Parent.Left -eq $holder) { continue }
                                $answers.Enqueue(@{ Node = $read; IsNegated = $isNegated; Variable = "`$$name" })
                            }
                        }
                    } elseif ($conditionHolders -contains $node.GetType().FullName) {
                        break
                    } elseif ($node -is "$language.NamedBlockAst" -or $node -is "$language.StatementBlockAst") {
                        # An assignment that is a statement of its own ends here, and so does the
                        # output of a Where-Object filter. Any other output goes somewhere unread.
                        $block = $node.Parent.Parent
                        $isFilter = $node -is "$language.NamedBlockAst" -and
                        $block -is "$language.ScriptBlockExpressionAst" -and
                        $block.Parent -is "$language.CommandAst" -and
                        $block.Parent.GetCommandName() -in 'Where-Object', 'where', '?'
                        if ($child -isnot "$language.AssignmentStatementAst" -and -not $isFilter) {
                            $problem = 'is output'
                        }
                        break
                    } else {
                        $problem = 'is used in a form this test cannot judge'
                    }
                    $child = $node
                }
                if ($null -eq $problem) { continue }

                $function = $answer.Node.Parent
                while ($null -ne $function -and $function -isnot "$language.FunctionDefinitionAst") {
                    $function = $function.Parent
                }
                [PSCustomObject]@{
                    Reader = '{0} {1}' -f $(if ($null -ne $function) { $function.Name }), $answer.Variable
                    Text = '{0}:{1} the answer {2}: {3}' -f $Path, $answer.Node.Extent.StartLineNumber,
                    $problem, $node.Extent.Text
                }
            }
        }

        # The rule itself: each of the first list is refused once, and none of the second.
        $refused = @(
            'if ($Force -or $PSCmdlet.ShouldProcess($a, $b)) { }'
            'if ($PSCmdlet.ShouldProcess($a, $b) -or $Force) { }'
            'if ($Force -or $Quiet -or $PSCmdlet.ShouldProcess($a, $b)) { }'
            'if (($PSCmdlet.ShouldProcess($a, $b) -and $c) -or $Force) { }'
            'if (-not $Force -and -not $PSCmdlet.ShouldProcess($a, $b)) { return }'
            'if (!$Force -and !($PSCmdlet.ShouldProcess($a, $b))) { return }'
            'if (-not ($Force -or $PSCmdlet.ShouldProcess($a, $b))) { return }'
            'if ($Force -xor $PSCmdlet.ShouldProcess($a, $b)) { }'
            'if ($Force -or [bool]$PSCmdlet.ShouldProcess($a, $b)) { }'
            '$go = $Force -or $PSCmdlet.ShouldProcess($a, $b)'
            '$go = $PSCmdlet.ShouldProcess($a, $b); if ($Force -or $go) { }'
            '[bool]$go = $PSCmdlet.ShouldProcess($a, $b); if ($Force -or $go) { }'
            '$go = $c -and $PSCmdlet.ShouldProcess($a, $b); if ($Force -or $go) { }'
            '$skip = -not $PSCmdlet.ShouldProcess($a, $b); if ($skip -and -not $Force) { return }'
            '$x = $go = $PSCmdlet.ShouldProcess($a, $b); if ($Force -or $x) { }'
            '$go = $PSCmdlet.ShouldProcess($a, $b); $x = $go; if ($Force -or $x) { }'
            'if ($Force -or ($go = $PSCmdlet.ShouldProcess($a, $b))) { }'
            '1 | ForEach-Object { $go = $PSCmdlet.ShouldProcess($a, $b) }; if ($Force -or $go) { }'
            # Forms that cannot be judged.
            'if ($Force -or ($PSCmdlet.ShouldProcess($a, $b) -eq $true)) { }'
            'if ($PSCmdlet.ShouldProcess($a, $b) -eq $false -and -not $Force) { return }'
            'if ($Force -or $($PSCmdlet.ShouldProcess($a, $b))) { }'
            'if ($Force -or (& { $PSCmdlet.ShouldProcess($a, $b) })) { }'
            'if ($Force -bor $PSCmdlet.ShouldProcess($a, $b)) { }'
            'if ([string]$PSCmdlet.ShouldProcess($a, $b)) { }'
            'if ($PSCmdlet.ShouldProcess($a, $b) | Out-String) { }'
            '$state.Go = $PSCmdlet.ShouldProcess($a, $b)'
            'function Test-It { return $PSCmdlet.ShouldProcess($a, $b) }'
            'function A { $script:go = $PSCmdlet.ShouldProcess($a, $b) }; function B { if ($Force -or $script:go) { } }'
            '$script:go = $PSCmdlet.ShouldProcess($a, $b); if ($Force -or $go) { }'
            '$go = $PSCmdlet.ShouldProcess($a, $b); if ($Force -or $local:go) { }'
            '$env:GO = $PSCmdlet.ShouldProcess($a, $b)'
            '$null = $PSCmdlet.ShouldProcess($a, $b); Remove-It'
        )
        $allowed = @(
            'if ($PSCmdlet.ShouldProcess($a, $b)) { }'
            'if ($c) { } elseif ($PSCmdlet.ShouldProcess($a, $b)) { }'
            'while ($PSCmdlet.ShouldProcess($a, $b)) { }'
            'if ([bool]$PSCmdlet.ShouldProcess($a, $b)) { }'
            '[bool]$go = $PSCmdlet.ShouldProcess($a, $b); if ($go) { }'
            'if ($c -and $PSCmdlet.ShouldProcess($a, $b)) { }'
            'if (($c -or $d) -and $PSCmdlet.ShouldProcess($a, $b)) { }'
            'if (-not $PSCmdlet.ShouldProcess($a, $b)) { return }'
            'if (-not $c -or -not $PSCmdlet.ShouldProcess($a, $b)) { return }'
            'if ($Force -or $PSCmdlet.ShouldContinue($a, $b)) { }'
            'if ($PSCmdlet.ShouldProcess(($a -or $b), $c)) { }'
            '$go = $c -and $PSCmdlet.ShouldProcess($a, $b); if ($d -and $go) { }'
            '$skip = -not $PSCmdlet.ShouldProcess($a, $b); if (-not $c -or $skip) { return }'
            '$c | Where-Object { $_ -and $PSCmdlet.ShouldProcess($_, $b) }'
        )
        foreach ($case in @($refused | ForEach-Object { @{ Source = $_; Count = 1 } }) +
            @($allowed | ForEach-Object { @{ Source = $_; Count = 0 } })) {
            $parseErrors = $null
            $caseAst = [System.Management.Automation.Language.Parser]::ParseInput(
                $case.Source, [ref]$null, [ref]$parseErrors)
            @($parseErrors).Count | Should-Be 0 -Because $case.Source
            $found = @(& $findOverruledShouldProcess $caseAst 'snippet')
            $found.Count | Should-Be $case.Count -Because $case.Source
        }

        $found = @(
            foreach ($source in @($script:ModuleSource) + @($script:ScriptSource)) {
                & $findOverruledShouldProcess $source.Ast $source.Path
            }
        )

        $offending = @($found | Where-Object { $exceptions -notcontains $_.Reader } | ForEach-Object { $_.Text })
        $offending | Should-BeCollection @()
        # An exception that no longer excuses anything comes off the list.
        $excused = @($found | Where-Object { $exceptions -contains $_.Reader } | ForEach-Object { $_.Reader })
        @($excused | Sort-Object -Unique) | Should-BeCollection $exceptions
    }

    It 'lets a read-only command offer -WhatIf only where an exception says why' {
        # FUN-31: a command whose verb says it only reads has nothing to confirm, and one that
        # declares SupportsShouldProcess either returns nothing under -WhatIf or never asks at
        # all. Where one does guard a real step, the departure is recorded as DOC-22 asks: an
        # "# Exception to FUN-31:" comment with its reason, directly above the function's
        # attributes, with no blank line between them.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        $findReadOnlyShouldProcess = {
            param($Ast, [string]$Path)

            $readOnlyVerbs = 'Get', 'Test', 'Find', 'Search', 'Read', 'Measure', 'Resolve', 'Compare',
            'Select'
            $bindingType = [System.Management.Automation.CmdletBindingAttribute]
            $lines = $Ast.Extent.Text -split '\r?\n'
            $functions = Find-TestAstNode -Ast $Ast -Type FunctionDefinitionAst
            foreach ($function in $functions) {
                if ($readOnlyVerbs -notcontains $function.Name.Split('-')[0]) { continue }
                $paramBlock = $function.Body.ParamBlock
                if ($null -eq $paramBlock) { continue }

                $declares = $false
                foreach ($attribute in $paramBlock.Attributes) {
                    if ($attribute.TypeName.GetReflectionAttributeType() -ne $bindingType) {
                        continue
                    }
                    foreach ($argument in $attribute.NamedArguments) {
                        if ($argument.ArgumentName -ne 'SupportsShouldProcess') { continue }
                        $declares = $argument.ExpressionOmitted -or $argument.Argument.Extent.Text -eq '$true'
                    }
                }
                if (-not $declares) { continue }

                # The comment block that ends on the line above the first attribute. Line
                # numbers count from 1 and the array from 0, so that line is at index first - 2.
                # A help block's closing #> ends the block as a blank line does: a help example
                # line starts with # as well, and DOC-22 asks for a comment outside the help.
                $first = [int]::MaxValue
                foreach ($attribute in $paramBlock.Attributes) {
                    $first = [math]::Min($first, $attribute.Extent.StartLineNumber)
                }
                $excused = $false
                for ($index = $first - 2; $index -ge 0 -and $lines[$index] -match '^\s*#(?!>)'; $index--) {
                    if ($lines[$index] -match '^\s*# Exception to FUN-31:\s*\S') {
                        $excused = $true
                        break
                    }
                }
                if (-not $excused) {
                    '{0}:{1} {2}' -f $Path, $function.Extent.StartLineNumber, $function.Name
                }
            }
        }

        # The rule itself, on one snippet holding every form it must refuse and those it allows.
        $snippet = @(
            'function Get-Bare { [CmdletBinding(SupportsShouldProcess)] param() }'
            'function Test-True { [CmdletBinding(SupportsShouldProcess = $true)] param() }'
            'function Get-Off { [CmdletBinding(SupportsShouldProcess = $false)] param() }'
            'function Set-Write { [CmdletBinding(SupportsShouldProcess)] param() }'
            'function Find-Excused {'
            '    # Exception to FUN-31: it guards a step that hands back a secret.'
            '    [OutputType([string])]'
            '    [CmdletBinding(SupportsShouldProcess)]'
            '    param()'
            '}'
            'function Get-Apart {'
            '    # Exception to FUN-31: a blank line separates this from the attributes.'
            ''
            '    [CmdletBinding(SupportsShouldProcess)]'
            '    param()'
            '}'
            'function Get-NoReason {'
            '    # Exception to FUN-31:'
            '    [CmdletBinding(SupportsShouldProcess)]'
            '    param()'
            '}'
            'function Get-InHelp {'
            '    <#'
            '    .EXAMPLE'
            '    Get-InHelp'
            '    # Exception to FUN-31: this is only a help example line.'
            '    #>'
            '    [CmdletBinding(SupportsShouldProcess)]'
            '    param()'
            '}'
            'function Get-AfterHelp {'
            '    <#'
            '    .SYNOPSIS'
            '    Gets a thing.'
            '    #>'
            '    # Exception to FUN-31: the comment sits between the help and the attributes.'
            '    [CmdletBinding(SupportsShouldProcess)]'
            '    param()'
            '}'
            'function Get-OtherRule {'
            '    # Exception to FUN-30: names another rule.'
            '    [CmdletBinding(SupportsShouldProcess)]'
            '    param()'
            '}'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findReadOnlyShouldProcess $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ')[-1] })
        ($found -join ',') | Should-Be 'Get-Bare,Test-True,Get-Apart,Get-NoReason,Get-InHelp,Get-OtherRule'

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                & $findReadOnlyShouldProcess $source.Ast $source.Path
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'writes what -PassThru asks for as each object is made, not as a list at the end' {
        # FUN-11: a command that holds every object it made until the end returns nothing to a
        # caller that stops it halfway, and makes the caller wait for the whole set. The form
        # refused is 'if ($PassThru) { return $list.ToArray() }', with or without the 'return'. A
        # command that reduces its work to one summary object is a different shape, and is not matched.
        $script:ModuleSource.Count | Should-BeGreaterThan 300

        # A command may stream only when nothing follows its loop: a caller that stops the
        # pipeline at the first object ends the command there, so work after the loop would not
        # run. Each of these still has such work, and #81 tracks taking them off this list:
        # - New-EntraApplication places what it made in its administrative unit.
        # - New-EntraGuestUser adds the guests to their groups and places them in their unit.
        # - Update-EntraContainment checks how many objects it could not place.
        # - New-EntraDirectoryExtension confirms with Graph which extensions exist, and returns
        #   only those.
        $pending = @(
            'New-EntraApplication', 'New-EntraDirectoryExtension', 'New-EntraGuestUser', 'Update-EntraContainment'
        )

        $findCollectedPassThru = {
            param($Ast, [string]$Path)

            $writes = Find-TestAstNode -Ast $Ast -Type PipelineAst -Where {
                param($node)
                if ($node.Extent.Text -notmatch '^\$\w+\.ToArray\(\)$') { return $false }
                # A statement of its own or the value of a return, not a part of an expression.
                $node.Parent -is [System.Management.Automation.Language.ReturnStatementAst] -or
                ($node.Parent -is [System.Management.Automation.Language.StatementBlockAst] -and
                $node.Parent.Parent -isnot [System.Management.Automation.Language.ArrayExpressionAst] -and
                $node.Parent.Parent -isnot [System.Management.Automation.Language.SubExpressionAst])
            }
            foreach ($write in $writes) {
                $underPassThru = $false
                $function = $null
                $parent = $write.Parent
                while ($null -ne $parent) {
                    if ($parent -is [System.Management.Automation.Language.IfStatementAst] -and
                        @($parent.Clauses | Where-Object { $_.Item1.Extent.Text -eq '$PassThru' }).Count -gt 0) {
                        $underPassThru = $true
                    }
                    if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                        $function = $parent
                        break
                    }
                    $parent = $parent.Parent
                }
                if ($underPassThru -and $null -ne $function) {
                    '{0}:{1} {2}' -f $Path, $write.Extent.StartLineNumber, $function.Name
                }
            }
        }

        # The rule itself, on one snippet holding the forms it refuses and those it leaves alone.
        $snippet = @(
            'function New-Held {'
            '    param([switch]$PassThru)'
            '    $made = [System.Collections.Generic.List[object]]::new()'
            '    if ($PassThru) { return $made.ToArray() }'
            '}'
            'function New-HeldBare {'
            '    param([switch]$PassThru)'
            '    $made = [System.Collections.Generic.List[object]]::new()'
            '    if ($PassThru) { $made.ToArray() }'
            '}'
            'function New-Reduced {'
            '    param([switch]$PassThru)'
            '    $made = [System.Collections.Generic.List[object]]::new()'
            '    if ($PassThru) { [PSCustomObject]@{ Made = @($made.ToArray()); First = "$($made.ToArray())" } }'
            '}'
            'function New-Streamed { param([switch]$PassThru) if ($PassThru) { [PSCustomObject]@{ Id = 1 } } }'
            'function New-Summary {'
            '    param()'
            '    $made = [System.Collections.Generic.List[object]]::new()'
            '    return $made.ToArray()'
            '}'
        ) -join [Environment]::NewLine
        $snippetAst = [System.Management.Automation.Language.Parser]::ParseInput($snippet, [ref]$null, [ref]$null)
        $found = @(& $findCollectedPassThru $snippetAst 'snippet' | ForEach-Object { ($_ -split ' ', 2)[-1] })
        ($found -join ',') | Should-Be 'New-Held,New-HeldBare'

        $offending = @(
            foreach ($source in $script:ModuleSource) {
                & $findCollectedPassThru $source.Ast $source.Path
            }
        )
        $names = @($offending | ForEach-Object { ($_ -split ' ', 2)[-1] } | Sort-Object -Unique)

        # A command that no longer collects comes off the list, so the list cannot hide a new one.
        ($names -join ',') | Should-Be ($pending -join ',')
    }

    It 'finds a string parameter named for a secret, and no other' {
        $source = @'
function Set-Example {
    param(
        [string]$Password,
        [Parameter(Mandatory)]
        [string]$ClientSecret,
        [string[]]$AccessToken,
        [string]$OldPassword,
        [string]$GalleryApiKey,
        [securestring]$NewPassword,
        [pscredential]$Credential,
        [switch]$UseDefaultPassword,
        [array]$PasswordData,
        [string]$SecretName,
        [string]$TokenId,
        [string]$Name,
        [string[]]$Tokens,
        [string[]]$ClientSecrets,
        [string]$ApiKeyValue,
        $VaultPassword,
        [object]$SessionToken,
        [object]$Tokenizer
    )
    Start-Job -ScriptBlock { param($AccountPassword, [string]$JobPassword) }
}
function Set-Other($OtherSecret, $Other) { }
'@
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)

        $found = @(Get-TestSecretParameter -Ast $ast)

        $found | Should-BeCollection -Count 12
        $found[0].Name | Should-Be 'Password'
        $found[1].Name | Should-Be 'ClientSecret'
        $found[2].Name | Should-Be 'AccessToken'
        $found[2].Type | Should-Be 'String[]'
        $found[3].Name | Should-Be 'OldPassword'
        $found[4].Name | Should-Be 'GalleryApiKey'
        $found[4].Line | Should-Be 8
        # A plural, which is the name a [string[]] parameter would have, and ApiKey anywhere
        # in the name.
        $found[5].Name | Should-Be 'Tokens'
        $found[6].Name | Should-Be 'ClientSecrets'
        $found[7].Name | Should-Be 'ApiKeyValue'
        # No declared type, or [object], lets a string in. In a function that is found; in the
        # block given to Start-Job only a declared type is, because the untyped one receives
        # its value through -ArgumentList.
        $found[8].Name | Should-Be 'VaultPassword'
        $found[8].Type | Should-Be '<none>'
        $found[9].Name | Should-Be 'SessionToken'
        $found[9].Type | Should-Be 'Object'
        $found[10].Name | Should-Be 'JobPassword'
        $found[11].Name | Should-Be 'OtherSecret'
        $found[11].Type | Should-Be '<none>'
    }

    It 'finds an untyped parameter named for a secret in a script, which has no function around it' {
        $source = 'param($ApiKey, [securestring]$Password)'
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)

        $found = @(Get-TestSecretParameter -Ast $ast)

        $found | Should-BeCollection -Count 1
        $found[0].Name | Should-Be 'ApiKey'
        $found[0].Type | Should-Be '<none>'
    }

    It 'passes a path that names one item to -LiteralPath' {
        # STY-32. -Path reads [, ], * and ? as wildcard characters, so a path holding brackets
        # finds nothing or the wrong item, with no error. The scope is the module source, the root
        # module and the Build and Verify scripts. A pattern built on a variable folder counts,
        # since that folder's brackets are wildcards as well.
        $script:ScriptSource.Count | Should-BeGreaterThan 2
        $script:ModuleSource.Count | Should-BeGreaterThan 300
        $sources = @($script:ModuleSource) + @($script:ScriptSource)

        $offending = @(
            foreach ($source in $sources) {
                foreach ($found in @(Get-TestPathArgument -Ast $source.Ast)) {
                    $where = '{0}:{1} {2}' -f $source.Path, $found.Line, $found.Command
                    '{0} -{1} {2}' -f $where, $found.Parameter, $found.Argument
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'knows which parameter of an in-box cmdlet reads wildcards' {
        # The test above passes when this map is empty, so its content is held here.
        $map = Get-TestWildcardPathParameter

        # Two keys for each cmdlet.
        $map.Count | Should-BeGreaterThan 80
        $map['get-content'] | Should-Be 'Path'
        $map['microsoft.powershell.management\get-content'] | Should-Be 'Path'
        # PowerShell has the cmdlet on Windows only.
        . (Join-Path -Path $PSScriptRoot -ChildPath '../Helpers/StandInEncryption.ps1')
        $onWindows = Test-TestWindowsHost
        $map.ContainsKey('Get-Acl') | Should-Be $onWindows
        if ($onWindows) { $map['Get-Acl'] | Should-Be 'Path' }
        $map['Out-File'] | Should-Be 'FilePath'
        $map['Tee-Object'] | Should-Be 'FilePath'
        $map.ContainsKey('Split-Path') | Should-BeFalse
        $map.ContainsKey('Get-Date') | Should-BeFalse
    }

    It 'names the parameters of every Join-Path, Split-Path and Where-Object call' {
        # STY-14. Each of the three takes more than one value or a switch beside its value, and
        # the module wrote each both ways: Join-Path with two positional paths, Split-Path with
        # the path after -Parent, and Where-Object with a positional property and value. The
        # scope is the module source, the root module and every script under Build, Verify and
        # Tests: a new test file copies the header of an existing one, so the positional form
        # spread from there. Where-Object may still take one script block by position.
        $script:ScriptSource.Count | Should-BeGreaterThan 2
        $script:TestSource.Count | Should-BeGreaterThan 150
        $script:ModuleSource.Count | Should-BeGreaterThan 300
        $sources = @($script:ModuleSource) + @($script:ScriptSource) + @($script:TestSource)

        $offending = @(
            foreach ($source in $sources) {
                foreach ($found in @(Get-TestPositionalArgument -Ast $source.Ast)) {
                    '{0}:{1} {2}' -f $source.Path, $found.Line, $found.Text
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'finds a call with a positional argument: <Case>' -ForEach @(
        @{ Case = 'two positional paths'; Source = 'Join-Path $root ''Data'''; Expected = 1 }
        @{
            Case = 'a positional path before -ChildPath'
            Source = 'Join-Path $root -ChildPath ''Data'''
            Expected = 1
        }
        @{ Case = 'a positional child after -Path'; Source = 'Join-Path -Path $root ''Data'''; Expected = 1 }
        @{ Case = 'a positional path given as a call'; Source = 'Join-Path (Get-Root) ''Data'''; Expected = 1 }
        @{
            Case = 'a nested call, each with positional paths'
            Source = 'Join-Path (Join-Path $root ''a'') ''b'''
            Expected = 2
        }
        @{ Case = 'three positional paths'; Source = 'Join-Path $root ''a'' ''b'''; Expected = 1 }
        @{
            Case = 'two positional paths behind the module name'
            Source = 'Microsoft.PowerShell.Management\Join-Path $root ''Data'''
            Expected = 1
        }
        @{ Case = 'both named'; Source = 'Join-Path -Path $root -ChildPath ''Data'''; Expected = 0 }
        @{
            Case = 'both named, in the other order'
            Source = 'Join-Path -ChildPath ''Data'' -Path $root'
            Expected = 0
        }
        @{ Case = 'named and abbreviated'; Source = 'Join-Path -Pa $root -Ch ''Data'''; Expected = 0 }
        @{ Case = 'named with a colon'; Source = 'Join-Path -Path:$root -ChildPath:''Data'''; Expected = 0 }
        @{
            Case = 'named, with -Resolve between'
            Source = 'Join-Path -Path $root -Resolve -ChildPath ''Data'''
            Expected = 0
        }
        @{
            Case = 'named, with a common parameter and its value'
            Source = 'Join-Path -Path $root -ChildPath ''Data'' -ErrorAction Stop'
            Expected = 0
        }
        @{
            Case = 'named, with a common parameter by its alias'
            Source = 'Join-Path -Path $root -ChildPath ''Data'' -ea Stop'
            Expected = 0
        }
        @{ Case = 'named by an alias'; Source = 'Join-Path -PSPath $root -ChildPath ''Data'''; Expected = 0 }
        @{
            Case = 'both named behind the module name'
            Source = 'Microsoft.PowerShell.Management\Join-Path -Path $root -ChildPath ''Data'''
            Expected = 0
        }
        @{ Case = 'a call through a variable'; Source = '& $joiner $root ''Data'''; Expected = 0 }
        @{
            Case = 'three named'
            Source = 'Join-Path -Path $root -ChildPath ''a'' -AdditionalChildPath ''b'''
            Expected = 0
        }
        @{ Case = 'a splatted table'; Source = 'Join-Path @joinParameters'; Expected = 0 }
        @{ Case = 'a positional path before -Parent'; Source = 'Split-Path $root -Parent'; Expected = 1 }
        @{ Case = 'a positional path after -Parent'; Source = 'Split-Path -Parent $root'; Expected = 1 }
        @{ Case = 'a named path and -Parent'; Source = 'Split-Path -Path $root -Parent'; Expected = 0 }
        @{ Case = 'a named literal path'; Source = 'Split-Path -LiteralPath $root'; Expected = 0 }
        @{ Case = 'a positional property'; Source = '$x | Where-Object Name'; Expected = 1 }
        @{ Case = 'a property and a value'; Source = '$x | Where-Object Name -EQ ''a'''; Expected = 1 }
        @{
            Case = 'a positional value after a named property'
            Source = '$x | Where-Object -Property Name -EQ ''a'''
            Expected = 1
        }
        @{
            Case = 'a positional value after -In, which begins -InputObject'
            Source = '$x | Where-Object -Property Name -In $names'
            Expected = 1
        }
        @{
            Case = 'a named property and value'
            Source = '$x | Where-Object -Property Name -EQ -Value ''a'''
            Expected = 0
        }
        @{ Case = 'one filter block'; Source = '$x | Where-Object { $_.Name }'; Expected = 0 }
        @{ Case = 'a named filter'; Source = '$x | Where-Object -FilterScript $filter'; Expected = 0 }
        @{ Case = 'another command'; Source = 'Get-Item $root'; Expected = 0 }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        $found = @(Get-TestPositionalArgument -Ast $ast)

        $found | Should-BeCollection -Count $Expected
        if ($Expected -gt 0) {
            $found[0] | Should-HaveType 'TestEnvironment.Tests.PositionalArgument'
            $found[0].Line | Should-Be 1
        }
    }

    It 'adds the stub path in every test file that mocks a stubbed command' {
        # TST-02, TST-31. Pester cannot mock a command that does not exist, and no CI runner has all
        # of the modules under Tests/Stubs. A file that mocks one of their commands and does not add
        # the stub path passes only when a file that does has run before it in the same session, so it
        # fails when the shuffle runs it first.
        $language = 'System.Management.Automation.Language'
        $stubRoot = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Tests') -ChildPath 'Stubs'
        $stubbed = @(
            foreach ($file in Get-ChildItem -LiteralPath $stubRoot -Filter *.psm1 -Recurse) {
                $ast = (& $script:GetParsed $file.FullName).Ast
                foreach ($function in $ast.FindAll({ param($node) $node -is "$language.FunctionDefinitionAst" }, $false)) {
                    $function.Name
                }
            }
        )
        $stubbed.Count | Should-BeGreaterThan 50

        $testRoot = Join-Path -Path $script:ModuleRoot -ChildPath 'Tests'
        $testFiles = @(Get-ChildItem -LiteralPath $testRoot -Filter *.Tests.ps1 -Recurse)
        $testFiles.Count | Should-BeGreaterThan 150
        $offending = @(
            foreach ($file in $testFiles) {
                $ast = (& $script:GetParsed $file.FullName).Ast
                $mocked = @(Get-TestStubbedMock -Ast $ast -StubbedName $stubbed)
                if ($mocked.Count -eq 0) { continue }

                if (-not (Test-TestStubPathLoaded -Ast $ast)) {
                    $relative = $file.FullName.Substring($script:ModuleRoot.Length + 1)
                    '{0} mocks {1}' -f $relative, ($mocked -join ', ')
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'finds a stubbed command that is mocked <Case>' -ForEach @(
        @{ Case = 'by position'; Source = 'Mock Get-ADUser { }'; Expected = @('Get-ADUser') }
        @{ Case = 'by name'; Source = 'Mock -CommandName Set-Secret -MockWith { }'; Expected = @('Set-Secret') }
        @{
            Case = 'after another parameter'
            Source = 'Mock -ModuleName TestEnvironment Get-ADUser { }'
            Expected = @('Get-ADUser')
        }
        @{
            Case = 'through a variable, from the list the loop runs over'
            Source = 'foreach ($cmdlet in ''New-ADUser'', ''Start-Job'', ''Get-ADGroup'') { Mock $cmdlet { } }'
            Expected = @('Get-ADGroup', 'New-ADUser')
        }
        @{ Case = 'nowhere, when only module functions are mocked'; Source = 'Mock Get-Thing { }'; Expected = @() }
        @{
            Case = 'nowhere, when a stubbed name is only a string beside literal mocks'
            Source = 'Mock Get-Thing { ''Get-ADUser'' }'
            Expected = @()
        }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)
        $stubbedNames = 'Get-ADUser', 'Get-ADGroup', 'New-ADUser', 'Set-Secret'

        $found = @(Get-TestStubbedMock -Ast $ast -StubbedName $stubbedNames)

        $found | Should-BeCollection -Count $Expected.Count
        for ($index = 0; $index -lt $Expected.Count; $index++) {
            $found[$index] | Should-Be $Expected[$index]
        }
    }

    It 'counts the stub path as added only when it is dot-sourced in a top-level BeforeAll: <Case>' -ForEach @(
        @{
            Case = 'a literal path'
            Source = 'BeforeAll { . (Join-Path $moduleRoot ''Tests\Stubs\Add-ADTestStubPath.ps1'') }'
            Expected = $true
        }
        @{
            Case = 'an expandable path'
            Source = 'BeforeAll { . "$moduleRoot\Tests\Stubs\Add-ADTestStubPath.ps1" }'
            Expected = $true
        }
        @{
            Case = 'a string that only names the script'
            Source = 'BeforeAll { $unused = ''Tests\Stubs\Add-ADTestStubPath.ps1'' }'
            Expected = $false
        }
        @{
            Case = 'a call that does not dot-source'
            Source = 'BeforeAll { & (Join-Path $moduleRoot ''Tests\Stubs\Add-ADTestStubPath.ps1'') }'
            Expected = $false
        }
        @{
            Case = 'a dot-source outside any BeforeAll'
            Source = '. (Join-Path $moduleRoot ''Tests\Stubs\Add-ADTestStubPath.ps1'')'
            Expected = $false
        }
        @{
            Case = 'a dot-source in the BeforeAll of a Describe'
            Source = 'Describe ''x'' { BeforeAll { . (Join-Path $moduleRoot ''Tests\Stubs\Add-ADTestStubPath.ps1'') } }'
            Expected = $false
        }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        Test-TestStubPathLoaded -Ast $ast | Should-Be $Expected
    }

    It 'finds a path given to -Path or -FilePath by name, by position, through a splat and in a pattern' {
        $source = @'
Get-Item -Path $one
Test-Path $two
$table = @{ Path = $three; ErrorAction = 'Stop' }
Get-Content @table
Remove-Item @unknown
Get-ChildItem -Path "$root\*.ps1"
Get-ChildItem -Path '*.md'
Get-Item -LiteralPath $four
Split-Path -Path $five -Parent
Join-Path -Path $six -ChildPath 'x'
Get-Acl -Path "AD:\$distinguishedName"
'text' | Out-File -FilePath $seven
'text' | Tee-Object $eight
'text' | Out-File -LiteralPath $nine
Microsoft.PowerShell.Management\Get-Content -Path $ten
Contoso.Files\Get-Content -Path $eleven
'@
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)

        $found = @(Get-TestPathArgument -Ast $ast)

        $found | Should-BeCollection -Count 8
        # A call can name the module. Only the in-box ones are read: another module's cmdlet of
        # the same name need not have -LiteralPath.
        $found[7].Argument | Should-Be '$ten'
        $found[7].Command | Should-Be 'Microsoft.PowerShell.Management\Get-Content'
        $found[5].Argument | Should-Be '$seven'
        $found[5].Command | Should-Be 'Out-File'
        $found[5].Parameter | Should-Be 'FilePath'
        $found[6].Argument | Should-Be '$eight'
        $found[6].Parameter | Should-Be 'FilePath'
        $found[0].Argument | Should-Be '$one'
        $found[0].Command | Should-Be 'Get-Item'
        $found[0].Parameter | Should-Be 'Path'
        $found[1].Argument | Should-Be '$two'
        $found[2].Argument | Should-Be '$three'
        $found[2].Line | Should-Be 4
        $found[3].Argument | Should-Be '@unknown (table cannot be read)'
        $found[4].Argument | Should-Be '"$root\*.ps1"'
    }

    It 'has a suite tagged Safety for every function that proves ownership' {
        # Tests/README.md says the Safety filter runs the ownership proofs. Starting from the
        # functions, and not from the suites, is what finds a proof that nobody tests.
        $isProof = '^(Get|Test|Select|Split)-.*(Seeded(Object|User|Group|App|LinkedObject)|OwnedObject)$'
        $proofs = @(& $script:GetModuleFunction $isProof)

        # A provider whose proof has a name outside the pattern would otherwise pass unseen.
        $providerRoot = Join-Path -Path $script:ModuleRoot -ChildPath 'Providers'
        $providers = @((Get-ChildItem -LiteralPath $providerRoot -Directory).Name)
        $providers.Count | Should-BeGreaterThan 5
        @($providers | Where-Object { $proofs.Provider -notcontains $_ }) | Should-BeCollection @()

        $tagged = @(& $script:GetTestSuite | Where-Object { $_.Tags -contains 'Safety' } | ForEach-Object { $_.Name })
        @($proofs | ForEach-Object { $_.Name } | Where-Object { $tagged -notcontains $_ }) | Should-BeCollection @()
    }

    It 'tags every suite about a teardown or a credential as Safety' {
        # A teardown decides some of what it leaves alone by itself, so the filter has to run its
        # whole suite. The names are the ones this module gives to a function that removes an
        # environment, opens or closes a session, or makes, keeps, reads or sends a secret. A test
        # of one of these in another suite has the tag on its It, which a name cannot require.
        $isSafety = '^(Remove-.+Environment|(Connect|Disconnect)-.+Environment( .+)?)$|' +
        'Credential|Secret|AccessToken|ApiToken|SecureString|ClientAssertion|RsaKeyPair|-\w*Password(FromVault|Documentation)?$'
        $isDispatcher = '^\w+-TestEnvironment$'
        $suites = @(& $script:GetTestSuite | Where-Object { $_.Name -match $isSafety -and $_.Name -notmatch $isDispatcher })

        # From the functions, so a provider whose teardown nobody tests is found as well.
        $teardowns = @((& $script:GetModuleFunction '^Remove-.+Environment$').Name -notmatch $isDispatcher)
        $teardowns | Should-NotBeNull
        @($teardowns | Where-Object { $suites.Name -notcontains $_ }) | Should-BeCollection @()
        $suites.Count | Should-BeGreaterThan 40
        @($suites | Where-Object { $_.Tags -notcontains 'Safety' } | ForEach-Object { $_.Name }) | Should-BeCollection @()
    }

    It 'groups the tests of a function under the contexts TST-06 names' {
        # TST-06, decision 9 in #72. A suite named after a function keeps its tests in Parameter
        # Validation, Core Functionality, Error Handling and Performance Requirements; a context
        # of another name sits inside one of them. A suite about something else, such as the seed
        # data or this contract, is named for its subject and keeps the structure the subject needs.
        # A suite is about a function when its title starts with the function's name, so a title
        # such as 'New-PingOneEnvironment as a preview' is held to the contexts as well. Each block
        # is bound like a call, so its title is read whether it is given by position or by -Name,
        # and a top-level statement that is not a command is reported rather than ending the test.
        $standard = 'Parameter Validation', 'Core Functionality', 'Error Handling', 'Performance Requirements'
        $setup = 'BeforeAll', 'BeforeEach', 'AfterAll', 'AfterEach', 'BeforeDiscovery'
        $isDescribe = {
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Describe'
        }
        $boundValue = {
            param($Bound, [string]$Name, [switch]$Ast)
            if (-not $Bound.Parameters.ContainsKey($Name)) {
                return $null
            }
            if ($Ast) {
                return $Bound.Parameters[$Name].Value
            }
            $Bound.Parameters[$Name].ConstantValue
        }
        $offPattern = foreach ($source in $script:TestSource | Where-Object { $_.File -like '*.Tests.ps1' }) {
            foreach ($describe in $source.Ast.FindAll($isDescribe, $true)) {
                $where = '{0}:{1}' -f $source.Path, $describe.Extent.StartLineNumber
                $bound = & $script:BindCall $describe
                $name = & $boundValue $bound 'Name'
                if ($name -notmatch '^[A-Z][a-z]+-[A-Za-z0-9]+(\s|$)') {
                    continue
                }
                $body = & $boundValue $bound 'Fixture' -Ast
                if ($body -isnot [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
                    '{0} Describe with no script block that can be read' -f $where
                    continue
                }
                foreach ($statement in $body.ScriptBlock.EndBlock.Statements) {
                    $line = '{0}:{1}' -f $source.Path, $statement.Extent.StartLineNumber
                    $call = $null
                    if ($statement -is [System.Management.Automation.Language.PipelineAst]) {
                        $call = @($statement.PipelineElements)[0]
                    }
                    if ($call -isnot [System.Management.Automation.Language.CommandAst]) {
                        '{0} {1}' -f $line, $statement.GetType().Name
                        continue
                    }
                    $command = $call.GetCommandName()
                    if ($setup -contains $command) {
                        continue
                    }
                    $title = if ($command -eq 'Context') { & $boundValue (& $script:BindCall $call) 'Name' }
                    if ($command -ne 'Context' -or $standard -notcontains $title) {
                        '{0} {1} {2}' -f $line, $command, $title
                    }
                }
            }
        }
        @($offPattern) | Should-BeCollection @()
    }

    It 'requires Pester 6.3.0 in every test file' {
        # TST-01. An older Pester binds the Pester 6 assertions differently or not at all, and a
        # file without the line runs under whichever Pester the session loaded first.
        $testFiles = @($script:TestSource | Where-Object { $_.File -like '*.Tests.ps1' })
        $testFiles.Count | Should-BeGreaterThan 100
        $unpinned = foreach ($source in $testFiles) {
            $required = @(if ($source.Ast.ScriptRequirements) { $source.Ast.ScriptRequirements.RequiredModules })
            $pester = @($required | Where-Object { $_.Name -eq 'Pester' -and "$($_.Version)" -eq '6.3.0' })
            if ($pester.Count -eq 0) {
                $source.Path
            }
        }
        @($unpinned) | Should-BeCollection @()
    }

    It 'names the failure every Should-Throw expects' {
        # TST-15. A bare Should-Throw passes for any error at all, the mistyped parameter and the
        # mock that was never set up among them, so it says nothing about the failure it is there
        # to prove. One of the type, the error ID or the message is named. The call is bound
        # against the loaded Pester rather than read element by element, so a value given by
        # position (the message comes first), an abbreviation such as -FullyQ and -Name:value
        # all count, and -Because or -AllowNonTerminatingError alone does not. A splatted
        # argument cannot be read here, so it is accepted; the one splat today names both.
        $named = 'ExceptionType', 'FullyQualifiedErrorId', 'ExceptionMessage'
        $isThrow = {
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -eq 'Should-Throw'
        }
        $calls = @(foreach ($source in $script:TestSource | Where-Object { $_.File -like '*.Tests.ps1' }) {
                foreach ($call in $source.Ast.FindAll($isThrow, $true)) {
                    $bound = & $script:BindCall $call
                    [PSCustomObject]@{
                        Where = '{0}:{1}' -f $source.Path, $call.Extent.StartLineNumber
                        IsNamed = $bound.IsSplatted -or
                        @($named | Where-Object { $bound.Parameters.ContainsKey($_) }).Count -gt 0
                    }
                }
            })
        $calls.Count | Should-BeGreaterThan 200
        @($calls | Where-Object { -not $_.IsNamed } | ForEach-Object { $_.Where }) | Should-BeCollection @()
    }

    It 'counts every Should-Invoke exactly' {
        # TST-22. Without -Exactly, -Times is a minimum: a call made twice where once was meant,
        # such as a removal sent again, passes a test that asks for one. -Exactly:$false is a
        # minimum as well, and a splatted call is accepted because its table cannot be read here.
        $isInvoke = {
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -eq 'Should-Invoke'
        }
        $calls = @(foreach ($source in $script:TestSource | Where-Object { $_.File -like '*.Tests.ps1' }) {
                foreach ($call in $source.Ast.FindAll($isInvoke, $true)) {
                    $bound = & $script:BindCall $call
                    $isExact = $false
                    if ($bound.Parameters.ContainsKey('Exactly')) {
                        $value = $bound.Parameters['Exactly'].ConstantValue
                        $isExact = -not ($value -is [bool] -and -not $value)
                    }
                    [PSCustomObject]@{
                        Where = '{0}:{1}' -f $source.Path, $call.Extent.StartLineNumber
                        IsExact = $bound.IsSplatted -or $isExact
                    }
                }
            })
        $calls.Count | Should-BeGreaterThan 500
        @($calls | Where-Object { -not $_.IsExact } | ForEach-Object { $_.Where }) | Should-BeCollection @()
    }

    It 'constructs .NET objects with ::new(), never New-Object' {
        # STY-50. New-Object binds a parenthesised argument list as one array and can call
        # another constructor than the one written: an exception built from a concatenated
        # message and an inner exception came out with the inner exception's text in its
        # message and no InnerException. It is also the slower of the two on every edition.
        # No type is excused. The scope is every script in the repository: the module source,
        # the root module, the Build and Verify scripts, and the tests and their helpers.
        @($script:TestSource | Where-Object { $_.File -like '*.Tests.ps1' }).Count | Should-BeGreaterThan 100
        $script:ScriptSource.Count | Should-BeGreaterThan 2
        $script:ModuleSource.Count | Should-BeGreaterThan 300
        $sources = @($script:ModuleSource) + @($script:ScriptSource) + @($script:TestSource)

        $offending = @(
            foreach ($source in $sources) {
                $calls = Find-TestAstNode -Ast $source.Ast -Type CommandAst -Where {
                    param($node)
                    $node.GetCommandName() -eq 'New-Object'
                }
                foreach ($call in $calls) {
                    # Bound as PowerShell binds it, so a named -ArgumentList ahead of the type
                    # is not mistaken for the type, and a call with no type is still reported.
                    $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand(
                        $call, $true)
                    $typeName = '(no -TypeName)'
                    if ($binding.BoundParameters.ContainsKey('TypeName')) {
                        $typeName = [string]$binding.BoundParameters['TypeName'].ConstantValue
                    }
                    '{0}:{1} New-Object {2}' -f $source.Path, $call.Extent.StartLineNumber, $typeName
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'quotes an error''s message through Get-TestErrorMessage where a period follows it' {
        # Most .NET and SecretManagement messages end with a period, so a message written as
        # "...: $($_.Exception.Message). The next sentence" showed "vault.. If the vault is
        # locked". Get-TestErrorMessage removes the trailing periods.
        $script:ModuleSource.Count | Should-BeGreaterThan 300
        $sources = @($script:ModuleSource) + @($script:ScriptSource)
        $known = $script:MessageProperty
        $found = @(& $script:FindMessageProperty @($sources.Ast))
        $found | Should-ContainCollection 'FirstError'

        $script:MessageProperty = @($known) + $found
        $offending = @(
            foreach ($source in $sources) {
                foreach ($node in & $script:FindQuotedPeriod $source.Ast) {
                    '{0}:{1} {2}' -f $source.Path, $node.Extent.StartLineNumber, $node.Extent.Text
                }
            }
        )
        $script:MessageProperty = $known

        $offending | Should-BeCollection @()
    }

    It 'finds the properties that are given the text of an error' {
        $source = @'
try { Get-Item x } catch { $checkError = $_.Exception.Message; $quoted = Get-TestErrorMessage -ErrorRecord $_ }
@{ Raw = $_.Exception.Message; CheckError = $checkError; 'Said' = "Failed: $checkError"; Quoted = $quoted
    Name = $name; Exception = $_.Exception; Later = "$checkError in $name"; Reason = $checkError }
@{ Raw = $null; Reason = 'The step was skipped' }
'@
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)

        @(& $script:FindMessageProperty $ast) | Should-BeCollection @('CheckError', 'Raw', 'Said')
    }

    It 'finds a period after a quoted message: <Case>' -ForEach @(
        @{ Case = 'through a variable, in the same string'; Count = 1
            Source = '$m = $_.Exception.Message; "Failed: $m. Next."'
        }
        @{ Case = 'through a variable, in an expression of its own'; Count = 1
            Source = '$m = $_.Exception.Message; "Failed: $($m). Next."'
        }
        @{ Case = 'through a variable that is joined to it'; Count = 1
            Source = '$m = "Failed: $($_.Exception.Message)"; $m + ''. Next.'''
        }
        @{ Case = 'through a variable, in a format string'; Count = 1
            Source = '$m = $_.Exception.Message; ''{0}. Next.'' -f $m'
        }
        @{ Case = 'in a format string that a variable holds'; Count = 1
            Source = '$t = ''{0}: {1}. '' + ''Next.''; $t -f $uri, $detail.Summary'
        }
        @{ Case = 'through the summary of a reply'; Count = 1; Source = '"Failed: $($detail.Summary). Next."' }
        @{ Case = 'none, where a variable holds the number of messages'; Count = 0
            Source = '$n = @($r.Message).Count; "Failures: $n. Next."'
        }
        @{ Case = 'none, where a variable holds the quoted message'; Count = 0
            Source = '$m = Get-TestErrorMessage -ErrorRecord $_; "Failed: $m. Next."'
        }
        @{ Case = 'none, where the variable gets its message later'; Count = 0
            Source = '$m = ''none''; "Is: $m. Next."; $m = $_.Exception.Message'
        }
        @{ Case = 'none, where the variable of another function holds one'; Count = 0
            Source = 'function A { $m = $_.Exception.Message }; function B { "Is: $m. Next." }'
        }
        @{ Case = 'in the same string'; Count = 1; Source = '"Failed: $($_.Exception.Message). Next."' }
        @{ Case = 'joined to it'; Count = 1; Source = '"Failed: " + $_.Exception.Message + ". Next."' }
        @{ Case = 'joined to a string that ends with it'; Count = 1
            Source = '("Failed: $($_.Exception.Message)" + ''. Next.'')'
        }
        @{ Case = 'in a format string'; Count = 1; Source = '''{0}: {1}. Next.'' -f $name, $_.Exception.Message' }
        @{ Case = 'in a format string with one value'; Count = 1; Source = '''{0}.'' -f $_.Exception.Message' }
        @{ Case = 'after the periods were trimmed by hand'; Count = 1
            Source = '$message = $message.TrimEnd(''.'') + ". Next."'
        }
        @{ Case = 'trimmed by hand with other characters'; Count = 1; Source = '$text.TrimEnd(''. '')' }
        @{ Case = 'behind a method call, in the same string'; Count = 1
            Source = '"Failed: $($_.Exception.Message.Trim()). Next."'
        }
        @{ Case = 'behind a replacement, in the same string'; Count = 1
            Source = '"Failed: $($_.Exception.Message -replace ''\.x'', ''''). Next."'
        }
        @{ Case = 'joined behind a method call'; Count = 1; Source = '$_.Exception.Message.Trim() + ''. Next.''' }
        @{ Case = 'behind a method call, in a format string'; Count = 1
            Source = '''{0}. Next.'' -f $_.Exception.Message.Trim()'
        }
        @{ Case = 'added to a variable that holds it behind a method call'; Count = 1
            Source = '$m = "Failed: $($_.Exception.Message.Trim())"; $m += ''. Next.'''
        }
        @{ Case = 'joined to a format string that ends in it'; Count = 1
            Source = '(''{1}: {0}'' -f $_.Exception.Message.Trim(), $name) + ''. Next.'''
        }
        @{ Case = 'none, where a format string ends in another value'; Count = 0
            Source = '(''{1}: {0}'' -f $name, $_.Exception.Message) + ''. Next.'''
        }
        @{ Case = 'none, where more of the string follows the message'; Count = 0
            Source = '"Failed: $($_.Exception.Message) ($name)" + ''. Next.'''
        }
        @{ Case = 'trimmed by hand on both sides'; Count = 1; Source = '$message.Trim(''.'') + ''. Next.''' }
        @{ Case = 'joined to it in parentheses'; Count = 1
            Source = '"Failed: $($_.Exception.Message)" + (". Its provider ''$p'' was created " + ''and not used.'')'
        }
        @{ Case = 'joined to it as a format string'; Count = 1
            Source = '"Failed: $($_.Exception.Message)" + (''. Its provider {0}'' -f $p)'
        }
        @{ Case = 'added to a variable that holds it'; Count = 1
            Source = '$m = "Failed: $($_.Exception.Message)"; if ($p) { $m += ''. Next.'' }'
        }
        @{ Case = 'none, where the helper quotes it'; Count = 0
            Source = '"Failed: $(Get-TestErrorMessage -ErrorRecord $_). Next."'
        }
        @{ Case = 'none, where the helper quotes a text'; Count = 0
            Source = '"$(Get-TestErrorMessage -Text $result.Message). The units in it were not tried."'
        }
        @{ Case = 'none, where the helper quotes a text that is joined'; Count = 0
            Source = '"$(Get-TestErrorMessage -Text $result.Message)" + ''. Next.'''
        }
        @{ Case = 'none, where the helper quotes a text in a format string'; Count = 0
            Source = '''{0}. Next.'' -f (Get-TestErrorMessage -Text $result.Message)'
        }
        @{ Case = 'none, where the variable holds a quoted one'; Count = 0
            Source = '$m = "Failed: $(Get-TestErrorMessage -ErrorRecord $_)"; $m += ''. Next.'''
        }
        @{ Case = 'none, where a path separator is trimmed'; Count = 0
            Source = '$path.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + $text.TrimEnd($given.Character)'
        }
        @{ Case = 'none, where the message ends the text'; Count = 0
            Source = '"Failed: " + $_.Exception.Message; ''{0}: {1}'' -f $name, $_.Exception.Message'
        }
        @{ Case = 'none, where another value is followed by one'; Count = 0
            Source = '''{0}. {1}'' -f $name, $_.Exception.Message; $path.TrimEnd(''/'')'
        }
        @{ Case = 'none, in a function that trims DNS names'; Count = 0
            Source = 'function Get-FreeIPAHostAddressPlan { $record.TrimEnd(''.'') }'
        }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        @(& $script:FindQuotedPeriod $ast).Count | Should-Be $Count
    }

    It 'keeps provider-specific calls out of Core' {
        # Core exists to hold what every provider shares. The moment a Core function calls into
        # one, the next provider inherits a dependency on a directory it has never heard of and
        # the split has quietly stopped meaning anything.
        $offending = @(
            foreach ($file in (Get-ChildItem -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Core') -Filter *.ps1)) {
                $ast = (& $script:GetParsed $file.FullName).Ast

                # Invocations only. A provider named in help or a comment is documentation, not
                # a dependency - Get-TestProviderParameter's own example legitimately shows
                # 'New-EntraEnvironment' as the sort of name a caller hands it.
                $calls = @(Find-TestAstNode -Ast $ast -Type CommandAst |
                        ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })

                if ($calls | Where-Object { $_ -match '^[A-Za-z]+-(Entra|Okta|AD|Authentik)[A-Z]' }) { $file.Name }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'writes the result of every AD seed command outside the try that holds its work' {
        # Written inside, the result reaches the caller's next command while the catch is still in
        # force, so an error from that command arrives there and is reported as the step's own.
        # A command whose result block is not recognised is reported too, so that a condition
        # written another way fails here rather than passing unread.
        $steps = @($script:ModuleSource | Where-Object {
                $_.Path -like (Join-Path -Path 'Providers' -ChildPath 'AD\Public\New-AD*.ps1').Replace('\', '?') })
        $steps.Count | Should-BeGreaterThan 9
        $language = 'System.Management.Automation.Language'

        $offending = @(
            foreach ($source in $steps) {
                $results = @(Find-TestAstNode -Ast $source.Ast -Type IfStatementAst -Where {
                        param($node)
                        $node.Clauses[0].Item1.Extent.Text -match '^\$PassThru(\s+-and\s|$)'
                    })
                if ($results.Count -eq 0) { '{0}: no result block found' -f $source.Path }
                foreach ($result in $results) {
                    $child = $result
                    while ($null -ne $child.Parent) {
                        if ($child.Parent -is "$language.TryStatementAst" -and
                            [object]::ReferenceEquals($child.Parent.Body, $child)) {
                            '{0}:{1}' -f $source.Path, $result.Extent.StartLineNumber
                            break
                        }
                        $child = $child.Parent
                    }
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'writes the errors of a step of <Provider> in the last statement of the function' -ForEach @(
        @{ Provider = 'Entra'; Step = 14; Verb = 'New|Set|Update' }
        @{ Provider = 'Authentik'; Step = 13; Verb = 'New' }
        @{ Provider = 'FreeIPA'; Step = 20; Verb = 'New' }
        @{ Provider = 'Okta'; Step = 11; Verb = 'New' }
    ) {
        # Under -ErrorAction Stop an error ends the function where it is written, so one written in the loop
        # cost every object after the failed one. Write-Error is accepted only as a terminating error. One of
        # those in a loop costs the later objects as well, and the errors that were kept with them.
        # What the function catches itself does not end it. The service app and the environment command are no
        # steps. A list that Add-TestStepError fills, or one of the two FreeIPA functions that call it for a
        # step, has to be the one that the last statement writes.
        $keeps = 'Add-TestStepError', 'Add-FreeIPAMember', 'Set-FreeIPARuleState'
        $language = 'System.Management.Automation.Language'
        $steps = @($script:ModuleSource | Where-Object {
                $_.Path -match "^Providers.$Provider.Public.($Verb)-$Provider" -and
                $_.Path -notmatch "New-$Provider(ServiceApp|Environment)"
            })
        $steps.Count | Should-Be $Step

        $offending = @(
            foreach ($source in $steps) {
                $function = $source.Ast.Find({ param($node) $node -is "$language.FunctionDefinitionAst" }, $true)
                $last = $function.Body.EndBlock.Statements[-1].Extent
                $writes = @(Find-TestAstNode -Ast $source.Ast -Type InvokeMemberExpressionAst -Where {
                        param($node)
                        $node.Member.Extent.Text -eq 'WriteError'
                    })
                if ($writes.Count -eq 0) { '{0}: writes no error' -f $source.Path }
                foreach ($write in $writes) {
                    if ($write.Extent.StartOffset -lt $last.StartOffset) {
                        '{0}:{1}' -f $source.Path, $write.Extent.StartLineNumber
                    }
                }
                Find-TestAstNode -Ast $source.Ast -Type CommandAst |
                    Where-Object {
                        $_.GetCommandName() -eq 'Write-Error' -and $_.Extent.Text -notmatch '-ErrorAction Stop$'
                    } | ForEach-Object { '{0}:{1}' -f $source.Path, $_.Extent.StartLineNumber }
                $written = $function.Body.EndBlock.Statements[-1]
                $list = if ($written -is "$language.ForEachStatementAst") { $written.Condition.Extent.Text }
                Find-TestAstNode -Ast $source.Ast -Type CommandAst |
                    Where-Object {
                        $_.GetCommandName() -in $keeps -and
                        (-not $list -or -not $_.Extent.Text.Contains("-RecordList $list "))
                    } | ForEach-Object { '{0}:{1} is not written' -f $source.Path, $_.Extent.StartLineNumber }
                $loops = @(Find-TestAstNode -Ast $function -Type LoopStatementAst)
                $ends = @($loops | ForEach-Object {
                        $_.FindAll({
                                param($node)
                                $node -is "$language.ThrowStatementAst" -or
                                ($node -is "$language.CommandAst" -and
                                $node.GetCommandName() -eq 'Write-Error') -or
                                ($node -is "$language.InvokeMemberExpressionAst" -and
                                $node.Member.Extent.Text -eq 'ThrowTerminatingError')
                            }, $true)
                    } | Where-Object { -not (Test-TestCaughtNode -Node $_ -Root $source.Ast) })
                $ends | ForEach-Object { '{0}:{1} in a loop' -f $source.Path, $_.Extent.StartLineNumber }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'looks a vault up only through Get-TestSecretVault, or lists them all under Stop' {
        # Get-SecretVault -Name answers a vault that is not registered with an error, so a lookup
        # that silenced it read every failure - a store that could not be read included - as no
        # vault, and went on to register one over it or told the reader to seed again. A listing
        # that failed read as no default vault, and took the default from another module.
        # Get-TestSecretVault is the one place that tells a missing vault from a failure, so
        # anywhere else a call is accepted only as Get-SecretVault -ErrorAction Stop.
        $offending = @(
            foreach ($source in $script:ModuleSource) {
                if ($source.Path -eq (Join-Path -Path 'Core' -ChildPath 'Get-TestSecretVault.ps1')) { continue }
                foreach ($line in Get-TestUnsafeVaultLookup -Ast $source.Ast) {
                    '{0}:{1}' -f $source.Path, $line
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'accepts a vault listing under Stop and refuses every other Get-SecretVault call: <Source>' -ForEach @(
        @{ Source = 'Get-SecretVault -ErrorAction Stop'; Refused = $false }
        @{ Source = 'Get-SecretVault -ErrorAction:Stop | Where-Object { $_.IsDefault }'; Refused = $false }
        @{ Source = 'SecretManagement\Get-SecretVault -ErrorAction "Stop"'; Refused = $false }
        @{ Source = 'Get-Command -Name Get-SecretVault'; Refused = $false }
        @{ Source = 'Get-SecretVault'; Refused = $true }
        @{ Source = 'Get-SecretVault | Where-Object { $_.IsDefault }'; Refused = $true }
        @{ Source = 'Get-SecretVault $v'; Refused = $true }
        @{ Source = 'Get-SecretVault $v -EA Ignore'; Refused = $true }
        @{ Source = 'Get-SecretVault -EA 0'; Refused = $true }
        @{ Source = 'Get-SecretVault -ErrorAction $preference'; Refused = $true }
        @{ Source = 'Get-SecretVault -ErrorAction SilentlyContinue'; Refused = $true }
        @{ Source = 'Get-SecretVault -Name $v -ErrorAction Stop'; Refused = $true }
        @{ Source = 'Get-SecretVault $v -ErrorAction Stop'; Refused = $true }
        @{ Source = '$v | Get-SecretVault -ErrorAction Stop'; Refused = $true }
        @{ Source = 'Get-SecretVault @lookup'; Refused = $true }
        @{ Source = 'SecretManagement\Get-SecretVault -Name $v -ErrorAction SilentlyContinue'; Refused = $true }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        $found = @(Get-TestUnsafeVaultLookup -Ast $ast)

        $found | Should-BeCollection -Count ([int]$Refused)
    }

    It 'guards the listing of what exists in each seed step and the teardown of <Provider>' -ForEach @(
        @{ Provider = 'Authentik'; Listing = @('Get-AuthentikSeededObject'); Step = 13 }
        @{ Provider = 'Entra'; Listing = @('Get-EntraSeededObject'); Step = 13 }
        @{ Provider = 'FreeIPA'; Listing = @('Get-FreeIPASeededObject'); Step = 18 }
        @{
            Provider = 'Okta'
            Listing = 'Get-OktaSeededApp', 'Get-OktaSeededGroup', 'Get-OktaSeededObject', 'Get-OktaSeededUser',
            'Get-OktaSeedReference'
            Step = 6
        }
        @{ Provider = 'OneLogin'; Listing = @('Get-OneLoginSeededObject'); Step = 11 }
        # PingOne's steps list by a request of their own, which the test below covers.
        @{ Provider = 'PingOne'; Listing = @('Get-PingOneSeededObject'); Step = 0 }
    ) {
        # A step that takes a refused listing for an empty service creates everything again where a name may
        # be used twice, and is refused object by object, or refers to nothing, where it may not. A teardown
        # that does reports that nothing was left.
        $steps = @($script:ModuleSource | Where-Object {
                $_.Path -match "^Providers.$Provider.(Public.(New|Set|Update|Remove)|Private.Add)-" })
        $listingSteps = @($steps | Where-Object {
                $text = $_.Ast.Extent.Text
                @($Listing | Where-Object { $text.Contains($_) }).Count -gt 0
            })
        $listingSteps.Count | Should-BeGreaterThanOrEqual $Step

        $offending = @(
            foreach ($source in $steps) {
                foreach ($name in $Listing) {
                    foreach ($line in Get-TestUnguardedCall -Ast $source.Ast -Name $name) {
                        '{0}:{1}' -f $source.Path, $line
                    }
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'takes no deleted object of Entra for an existing one, outside the teardown' {
        # Entra goes on listing an object after it was deleted. A seed step that reused one ended without an
        # error, and a verification that counted one passed, for an object that is gone. The teardown does
        # not ask, because an object that is wrongly left out would stay behind.
        $language = 'System.Management.Automation.Language'
        $calls = @(foreach ($source in $script:ModuleSource) {
                if ($source.Path -notmatch '^Providers.Entra.' -or
                    $source.Path -match 'Remove-EntraEnvironment') { continue }
                $found = Find-TestAstNode -Ast $source.Ast -Type CommandAst |
                    Where-Object { $_.GetCommandName() -eq 'Get-EntraSeededObject' }
                foreach ($call in $found) {
                    foreach ($set in @(Get-TestSplatSet -Command $call -Scope $source.Ast)) {
                        $given = @(
                            $call.CommandElements | Where-Object { $_ -is "$language.CommandParameterAst" } |
                                ForEach-Object { $_.ParameterName }
                            $set.Splats | Where-Object { $null -ne $_.Table } |
                                ForEach-Object { $_.Table.KeyValuePairs } |
                                ForEach-Object { $_.Item1.Extent.Text }
                        )
                        [PSCustomObject]@{
                            Place = '{0}:{1}' -f $source.Path, $call.Extent.StartLineNumber
                            Skips = $given -contains 'SkipDeleted'
                        }
                    }
                }
            })

        $calls.Count | Should-Be 37
        @($calls | Where-Object { -not $_.Skips } | ForEach-Object { $_.Place }) | Should-BeCollection @()
    }

    It 'passes what a seed step of Entra reads by itself through the same check' {
        # As above, for a step that asks Graph for a collection of seeded objects and not through
        # Get-EntraSeededObject. Service principals are looked up by the appId of an application that was
        # checked. New-EntraServiceApp is no seed step: it asks for the one app that it replaces.
        $language = 'System.Management.Automation.Language'
        $typeOf = @{
            '/users' = 'Users'
            '/groups' = 'Groups'
            '/devices' = 'Devices'
            '/applications' = 'Applications'
            '/directory/administrativeUnits' = 'AdministrativeUnits'
            '/identity/conditionalAccess/policies' = 'ConditionalAccessPolicies'
            '/identity/conditionalAccess/namedLocations' = 'NamedLocations'
            '/identity/conditionalAccess/authenticationStrength/policies' = 'AuthenticationStrengths'
            '/roleManagement/directory/roleDefinitions' = 'DirectoryRoles'
            '/roleManagement/directory/roleEligibilitySchedules' = 'RoleEligibilities'
        }
        $argumentOf = {
            param($call, $set)
            $given = @{}
            $elements = @($call.CommandElements)
            for ($i = 1; $i -lt $elements.Count - 1; $i++) {
                if ($elements[$i] -is "$language.CommandParameterAst") {
                    $given[$elements[$i].ParameterName] = $elements[$i + 1].Extent.Text.Trim("'", '"')
                }
            }
            foreach ($pair in $set.Splats | Where-Object { $null -ne $_.Table } |
                    ForEach-Object { $_.Table.KeyValuePairs }) {
                $given[$pair.Item1.Extent.Text] = $pair.Item2.Extent.Text.Trim("'", '"')
            }
            $given
        }

        $reads = @(foreach ($source in $script:ModuleSource) {
                if ($source.Path -notmatch '^Providers.Entra.(Public.(New|Set|Update)|Private.(Add|Resolve))-' -or
                    $source.Path -match 'New-EntraServiceApp') { continue }
                $commands = @(Find-TestAstNode -Ast $source.Ast -Type CommandAst)
                $selects = @($commands | Where-Object { $_.GetCommandName() -eq 'Select-EntraLiveObject' })
                $checks = @(foreach ($call in $selects) {
                        foreach ($set in @(Get-TestSplatSet -Command $call -Scope $source.Ast)) {
                            [PSCustomObject]@{
                                Type = (& $argumentOf $call $set)['Type']
                                At = $call.Extent.StartOffset
                            }
                        }
                    })
                foreach ($call in $commands | Where-Object { $_.GetCommandName() -eq 'Invoke-EntraRequest' }) {
                    foreach ($set in @(Get-TestSplatSet -Command $call -Scope $source.Ast)) {
                        $given = & $argumentOf $call $set
                        # One user is asked for by the login, which is a lookup as well.
                        $byLogin = '^(/users)/\$\(\[uri\]::EscapeDataString.*$'
                        $collection = [string]$given['Path'] -replace $byLogin, '$1'
                        if ($given['Method'] -ne 'GET' -or -not $typeOf.ContainsKey($collection)) { continue }
                        # The resolver makes the type from the kind it was asked for.
                        $accepted = $typeOf[$collection], '${Kind}s'
                        $later = @($checks | Where-Object { $_.At -gt $call.Extent.StartOffset })
                        [PSCustomObject]@{
                            Place = '{0}:{1} {2}' -f $source.Path, $call.Extent.StartLineNumber, $collection
                            IsChecked = @($later | Where-Object { $_.Type -in $accepted }).Count -gt 0
                        }
                    }
                }
            })

        # Two of the guest step, two of the resolver, the strengths and the eligibilities.
        $reads | Should-BeCollection -Count 6
        @($reads | Where-Object { -not $_.IsChecked } | ForEach-Object { $_.Place }) | Should-BeCollection @()
    }

    It 'sends every request of a seed step and the teardown of <Provider> in a try with a catch' -ForEach @(
        @{ Provider = 'Authentik'; Step = 13 }
        @{ Provider = 'Entra'; Step = 10 }
        @{ Provider = 'FreeIPA'; Step = 15 }
        @{ Provider = 'Okta'; Step = 10 }
        @{ Provider = 'OneLogin'; Step = 12 }
        @{ Provider = 'PingOne'; Step = 6 }
    ) {
        # The request functions raise a failure with throw, and only a try up the stack stops a caller's
        # SilentlyContinue from stepping over it. Then a read has no answer, and what follows takes that
        # for nothing there.
        $request = "Invoke-${Provider}Request"
        $steps = @($script:ModuleSource | Where-Object {
                $_.Path -match "^Providers.$Provider.(Public.(New|Set|Update|Remove)|Private.(Add|Set))-" })
        @($steps | Where-Object { $_.Ast.Extent.Text.Contains($request) }).Count |
            Should-BeGreaterThanOrEqual $Step

        $offending = @(
            foreach ($source in $steps) {
                foreach ($line in Get-TestUnguardedCall -Ast $source.Ast -Name $request -AnyPreference) {
                    '{0}:{1}' -f $source.Path, $line
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'keeps a failure of a seed step of <Provider> through a function that also says it' -ForEach @(
        # On these two the teardown counts as well.
        @{ Provider = 'OneLogin'; Step = 13 }
        @{ Provider = 'PingOne'; Step = 7 }
        @{ Provider = 'Authentik'; Step = 13 }
        @{ Provider = 'FreeIPA'; Step = 20 }
        @{ Provider = 'Okta'; Step = 11 }
    ) {
        # These put what failed into the Errors of a result, which leaves a command only with -PassThru.
        # An entry added to the list by itself is one that a person who runs the command never sees.
        # Add-TestStepFailure warns of it, and Add-TestStepError keeps an error for the end of the step.
        $teardown = ''
        if ($Provider -in 'OneLogin', 'PingOne') { $teardown = '|Remove-.*Environment' }
        $steps = @($script:ModuleSource | Where-Object {
                $_.Path -match "^Providers.$Provider.Public.(New-(?!.*(Environment|ServiceApp)\.ps1$)$teardown)"
            })
        $steps | Should-BeCollection -Count $Step

        $offending = @(
            foreach ($source in $steps) {
                # The list is the one that the result takes its Errors from, whatever its name is, or the
                # Errors of the result itself.
                $listName = @(Get-TestErrorListName -Ast $source.Ast)
                if ($listName.Count -eq 0) { $listName = @('$result.Errors') }
                if ($listName.Count -ne 1) {
                    "$($source.Path) takes its Errors from $($listName.Count) lists"
                    continue
                }
                $keeps = "(?s)Add-TestStep(Failure|Error) [^\r\n]*-ErrorList $([regex]::Escape($listName[0]))\s"
                if ($source.Ast.Extent.Text -notmatch $keeps) { $source.Path }
                $isList = {
                    param($node)
                    $node.Extent.Text -eq $listName[0] -or $node.Extent.Text -match '^\$\S+\.Errors$'
                }
                $source.Ast.FindAll({
                        param($node)
                        $language = 'System.Management.Automation.Language'
                        ($node -is "$language.InvokeMemberExpressionAst" -and
                        $node.Member.Extent.Text -in 'Add', 'AddRange', 'Insert' -and
                        (& $isList $node.Expression)) -or
                        ($node -is "$language.AssignmentStatementAst" -and $node.Operator -ne 'Equals' -and
                        (& $isList $node.Left)) -or
                        # Another name for the list would hide an entry from the two above.
                        ($node -is "$language.AssignmentStatementAst" -and
                        $node.Right.Extent.Text -match '^\$\S+\.Errors$')
                    }, $true) | ForEach-Object { '{0}:{1}' -f $source.Path, $_.Extent.StartLineNumber }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'keeps what a seed step of <Provider> warns about in its Errors' -ForEach @(
        @{ Provider = 'Authentik'; Step = 13; Alone = @() }
        # A realm without DNS, and hosts without a zone: a zone that was refused is in the Errors of the first.
        @{ Provider = 'FreeIPA'; Step = 20; Alone = @('New-FreeIPADnsZone.ps1', 'New-FreeIPAHost.ps1') }
        @{ Provider = 'Okta'; Step = 11; Alone = @() }
        # The three of the policy step are in its Warnings, which New-ADEnvironment passes on. The others: a
        # server without the DnsServer module, and a switch that has no effect.
        @{
            Provider = 'AD'; Step = 9
            Alone = @(
                'New-ADTestDnsZone.ps1'
                @('New-ADTestGroupPolicy.ps1') * 3
                'New-ADTestServiceAccount.ps1'
            )
        }
        # A secret that can no longer be read, the users whose manager was not selected, and grants that
        # OneLogin accepted and has not shown yet. Each is in a property of the result.
        @{ Provider = 'OneLogin'; Step = 12; Alone = @('New-OneLoginApp.ps1') + @('New-OneLoginUser.ps1') * 2 }
        @{ Provider = 'PingOne'; Step = 6; Alone = @() }
        # A step of Entra has no Errors and reports through its error records. Alone are the devices that Graph
        # lets nobody create, an eligibility without the licence for it, a tenant without a free licence, and
        # of the extensions: an application that cannot be read yet, a listing that could not confirm them, and
        # one the caller declined.
        @{
            Provider = 'Entra'; Step = 14
            Alone = @(
                'New-EntraDevice.ps1'
                @('New-EntraDirectoryExtension.ps1') * 3
                'New-EntraRoleEligibility.ps1'
                'Set-EntraLicense.ps1'
            )
        }
    ) {
        # A caller that reads the result sees no warning, and Invoke-TestSeedStep judges a step by its Errors.
        $steps = @($script:ModuleSource | Where-Object {
                $_.Path -match "^Providers.$Provider.Public.(New|Set|Update)-" -and
                $_.Path -notmatch '(Environment|ServiceApp)\.ps1$' })
        $steps | Should-BeCollection -Count $Step

        $warning = @(
            foreach ($source in $steps) {
                $calls = Find-TestAstNode -Ast $source.Ast -Type CommandAst -Where {
                    param($node)
                    $node.GetCommandName() -eq 'Write-Warning'
                }
                foreach ($call in $calls) { Split-Path -Path $source.Path -Leaf }
            }
        )

        $warning | Should-BeCollection $Alone
    }

    It 'takes the answer of a provider command that only reads in a try with a catch: <Command>' -ForEach @(
        @{ Command = 'Compare-TestEnvironment'; Call = 1 }
        @{ Command = 'Get-TestEnvironmentReport'; Call = 1 }
        @{ Command = 'Repair-TestEnvironment'; Call = 1 }
        @{ Command = 'Test-TestEnvironment'; Call = 2 }
    ) {
        # The provider commands behind these read without a try of their own, so the one here is what makes
        # a refused read end them.
        $source = @($script:ModuleSource | Where-Object { $_.Path -match "^Public.$Command\.ps1$" })
        $source | Should-BeCollection -Count 1
        $language = 'System.Management.Automation.Language'
        $calls = @(Find-TestAstNode -Ast $source[0].Ast -Type CommandAst -Where {
                param($node)
                $node.InvocationOperator -eq 'Ampersand' -and
                $node.CommandElements[0].Extent.Text -in '$target', '$verify', '$reader'
            } | Where-Object {
                # Invoke-TestResultCall has the try around the block that it is given.
                $holder = (Get-TestEnclosingScriptBlock -Ast $_).Parent.Parent
                $holder -isnot "$language.CommandAst" -or
                $holder.GetCommandName() -ne 'Invoke-TestResultCall'
            })
        $calls | Should-BeCollection -Count $Call

        $offending = @($calls | Where-Object { -not (Test-TestCaughtNode -Node $_ -Root $source[0].Ast) })

        $offending | Should-BeCollection @()
    }

    It 'accepts a listing under Stop in a try with a catch and refuses every other: <Source>' -ForEach @(
        @{ Source = 'try { Get-Listing -Type A -ErrorAction Stop } catch { }'; Refused = $false }
        @{ Source = 'try { foreach ($i in @(Get-Listing -ErrorAction:Stop)) { $i } } catch { }'; Refused = $false }
        @{ Source = '$a = @{ ErrorAction = "Stop" }; try { Get-Listing @a } catch { }'; Refused = $false }
        @{ Source = 'try { Get-Listing -Type A } catch { }'; Refused = $true }
        @{ Source = 'try { Get-Listing -ErrorAction Continue } catch { }'; Refused = $true }
        @{ Source = 'Get-Listing -ErrorAction Stop'; Refused = $true }
        @{ Source = 'try { } catch { Get-Listing -ErrorAction Stop }'; Refused = $true }
        @{ Source = '$a = @{ Type = "A" }; try { Get-Listing @a } catch { }'; Refused = $true }
        @{ Source = 'try { Get-Listing @unknown } catch { }'; Refused = $true }
        @{ Source = 'try { Get-Listing -ErrorAction Stop } finally { }'; Refused = $true }
        @{ Source = 'try { try { Get-Listing -ErrorAction Stop } finally { } } catch { }'; Refused = $false }
        @{ Source = 'try { $b = { Get-Listing -ErrorAction Stop } } catch { }; & $b'; Refused = $true }
        @{ Source = '$b = { Get-Listing -ErrorAction Stop }; try { & $b } catch { }'; Refused = $false }
        @{ Source = '$b = { Get-Listing -ErrorAction Stop }; try { & $b } catch { }; & $b'; Refused = $true }
        @{ Source = '$b = { Get-Listing -ErrorAction Stop }; try { Invoke-Other $b } catch { }'; Refused = $true }
        @{ Source = '$b = { Get-Listing -ErrorAction Stop }'; Refused = $true }
        @{ Source = 'Invoke-TestParallel -Process { Get-Listing -ErrorAction Stop }'; Refused = $false }
        @{ Source = 'try { function Get-A { Get-Listing -ErrorAction Stop } } catch { }'; Refused = $true }
        @{ Source = 'try { & { Get-Listing -ErrorAction Stop } } catch { }'; Refused = $false }
        @{ Source = 'try { 1 | ForEach-Object { Get-Listing -ErrorAction Stop } } catch { }'; Refused = $false }
        @{
            Source = '$a = @{ T = 1 }; if ($b) { $a = @{ ErrorAction = "Stop" } }
                try { Get-Listing @a } catch { }'
            Refused = $true
        }
    ) {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)

        $found = @(Get-TestUnguardedCall -Ast $ast -Name 'Get-Listing')

        $found | Should-BeCollection -Count ([int]$Refused)
    }

    It 'names no command in a message that the module does not export' {
        # A message that tells its reader to run a command names one they can run. The provider
        # commands behind the dispatchers are not exported, so "Run Connect-OktaEnvironment" or
        # "Create it first using New-ADTestSecretVault" sends the reader to a command that is not
        # there. Every string in the module's source is read, apart from the ones only a
        # developer sees: the message of Write-Verbose and Write-Debug, and the arguments of an
        # attribute. Code inside $( ) in a string is a call, not text, and is left out. A string
        # that is a command's name and nothing else is not excused: the name could reach a
        # message through a variable, and no string in the module is one today. Command names
        # are not case-sensitive, so neither is the match.
        $language = 'System.Management.Automation.Language'
        $offending = @(
            foreach ($source in $script:ModuleSource) {
                $stringTypes = 'ExpandableStringExpressionAst', 'StringConstantExpressionAst'
                $strings = Find-TestAstNode -Ast $source.Ast -Type $stringTypes -Where {
                    param($node)
                    $node -is "$language.ExpandableStringExpressionAst" -or
                    ($node -is "$language.StringConstantExpressionAst" -and
                    $node.StringConstantType -ne 'BareWord')
                }
                foreach ($string in $strings) {
                    $developerOnly = $false
                    for ($parent = $string.Parent; $null -ne $parent; $parent = $parent.Parent) {
                        if ($parent -is "$language.AttributeAst") { $developerOnly = $true; break }
                        if ($parent -is "$language.CommandAst") {
                            $developerOnly = $parent.GetCommandName() -in 'Write-Verbose', 'Write-Debug'
                            break
                        }
                        if ($parent -is "$language.StatementAst" -and
                            $parent -isnot "$language.PipelineBaseAst") { break }
                    }
                    if ($developerOnly) { continue }

                    $text = $string.Extent.Text
                    if ($string -is "$language.ExpandableStringExpressionAst") {
                        $calls = @($string.NestedExpressions |
                                Where-Object { $_ -is "$language.SubExpressionAst" } |
                                Sort-Object -Property { $_.Extent.StartOffset } -Descending)
                        foreach ($call in $calls) {
                            $start = $call.Extent.StartOffset - $string.Extent.StartOffset
                            $text = $text.Remove($start, $call.Extent.Text.Length)
                        }
                    }

                    $match = $script:NamesUnexported.Match($text)
                    if (-not $match.Success) { continue }
                    '{0}:{1} names {2}' -f $source.Path, $string.Extent.StartLineNumber, $match.Value
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'names no command in the help, the about topic or the README that the module does not export' {
        # The Markdown is the only help an export has, so a page that says "Remove-ADEnvironment
        # removes it" or "Called by New-EntraEnvironment" names a command Get-Command does not
        # list; the about topic and the README are what a user reads before any of it. Every line
        # is read apart from the DefaultValue metadata, which PlatyPS writes from a parameter's
        # default and which may be a call to a private helper. A related link has to stand on
        # one line as well: two names inside one pair of brackets is one link to a topic that
        # does not exist.
        $exported = @((Get-Module -Name TestEnvironment).ExportedFunctions.Keys)
        $docs = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'docs') -ChildPath 'TestEnvironment'
        $pages = @(Get-ChildItem -LiteralPath $docs -Filter '*.md' -File)
        $pages.Count | Should-BeGreaterThan $exported.Count
        $about = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'en-US') -ChildPath 'about_TestEnvironment.help.txt'
        $readme = Join-Path -Path $script:ModuleRoot -ChildPath 'README.md'
        $pages += @(Get-Item -LiteralPath $about, $readme)
        $offending = @(
            foreach ($page in $pages) {
                $number = 0
                foreach ($line in [System.IO.File]::ReadAllLines($page.FullName)) {
                    $number++
                    if ($line.StartsWith('DefaultValue:')) { continue }
                    $match = $script:NamesUnexported.Match($line)
                    if ($match.Success) { '{0}:{1} names {2}' -f $page.Name, $number, $match.Value }
                    if ($line -match '^- \[[^\]]*$') { '{0}:{1} has a link that does not end on its line' -f $page.Name, $number }
                }
            }
        )

        $offending | Should-BeCollection @()
    }

    It 'serves help with a description for every exported function' {
        # With .EXTERNALHELP on every export there is no comment block to fall back on, so
        # a description here proves Get-Help found and read en-US/TestEnvironment-Help.xml.
        $missing = @(
            foreach ($command in (Get-Command -Module TestEnvironment)) {
                $help = Get-Help -Name $command.Name -ErrorAction SilentlyContinue
                if (-not $help.Description) { $command.Name }
            }
        )
        $missing | Should-BeCollection @()
    }
}

Describe 'Compiled help' -Tag 'Unit', 'Contract' {
    # The exported surface is documented in docs/TestEnvironment/*.md and compiled to MAML.
    # Everything else - Core, every Private folder, and the provider commands that are reached
    # only through the dispatchers - is invisible to PlatyPS and keeps full comment-based
    # help. The split is by export, not by folder: each provider's Public/ folder holds both
    # kinds, so a folder sweep in either direction would be wrong.

    BeforeAll {
        $script:ModuleRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent

        $script:HelpFile = 'TestEnvironment-Help.xml'
        $script:Exported = @((Get-Module -Name TestEnvironment).ExportedFunctions.Keys)
        $script:ExportedFile = @(
            foreach ($name in $script:Exported) {
                (Get-Command -Name $name -Module TestEnvironment).ScriptBlock.File
            }
        )
        # Two-argument Join-Path throughout: the three-argument form is PowerShell 6+ and
        # this suite also runs under Windows PowerShell 5.1.
        $otherFolder = @(
            (Join-Path -Path $script:ModuleRoot -ChildPath 'Core')
            (Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -ChildPath '*\Private')
            (Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Providers') -ChildPath '*\Public')
        )
        $script:OtherFile = @(
            Get-ChildItem -Path $otherFolder -Filter *.ps1 |
                Where-Object { $_.FullName -notin $script:ExportedFile } |
                Select-Object -ExpandProperty FullName
        )

        # Every function in the module's code and its scripts, the helpers inside the seed
        # generators and the build scripts among them, with the help Get-Help reads for it. Read
        # through the parser, as Get-Help reads it, so a block in a place Get-Help does not look
        # (between [CmdletBinding()] and param(), say) is no help at all. Walked once, here, for
        # every test below that judges help. A file with a param() block of its own is a script,
        # and its own help is recorded too; a file the module dot-sources, such as a provider's
        # Initialize.ps1, has none and is no script. Tests is walked for its runner, its helpers
        # and the stub scripts, which a maintainer runs or reads too; the test files themselves
        # are Pester containers, not commands, and the generated stubs are .psm1 files.
        $helpFolder = foreach ($name in 'Core', 'Providers', 'Public', 'Build', 'Verify', 'Tests') {
            Join-Path -Path $script:ModuleRoot -ChildPath $name
        }
        $helpFiles = Get-ChildItem -LiteralPath $helpFolder -Filter '*.ps1' -Recurse -File |
            Where-Object { $_.Name -notlike '*.Tests.ps1' }
        $functionHelp = [System.Collections.Generic.List[hashtable]]::new()
        $scriptHelp = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($file in $helpFiles) {
            $ast = (& $script:GetParsed $file.FullName).Ast
            if ($ast.ParamBlock) {
                $scriptHelp.Add(@{
                        Where = 'the script {0}' -f $file.Name
                        Help = $ast.GetHelpContent()
                        Parameters = @($ast.ParamBlock.Parameters)
                    })
            }
            # A method of a class is parsed as a function too. Get-Help reads no help on one, and
            # DOC-01 asks for none, so a class is described in comments.
            $functions = Find-TestAstNode -Ast $ast -Type FunctionDefinitionAst -Where {
                param($node)
                $node.Parent -isnot [System.Management.Automation.Language.FunctionMemberAst]
            }
            foreach ($function in $functions) {
                $parameters = @()
                if ($function.Body.ParamBlock) {
                    $parameters = @($function.Body.ParamBlock.Parameters)
                } elseif ($function.Parameters) {
                    $parameters = @($function.Parameters)
                }
                $functionHelp.Add(@{
                        Function = $function
                        Where = ('{0} in {1}' -f $function.Name, $file.Name)
                        Help = $function.GetHelpContent()
                        Parameters = $parameters
                    })
            }
        }
        $script:FunctionHelp = $functionHelp.ToArray()
        $script:ScriptHelp = $scriptHelp.ToArray()
        $script:Help = @($script:FunctionHelp) + @($script:ScriptHelp)
    }

    It 'names the MAML file with the capital H that Export-MamlCommandHelp produces' {
        # Most documentation writes -help.xml. On Windows the difference is invisible; on a
        # case-sensitive filesystem Get-Help finds nothing and every command loses its help.
        Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'en-US') -ChildPath $script:HelpFile) | Should-BeTrue
    }

    It 'ships an about topic beside the MAML' {
        Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'en-US') -ChildPath 'about_TestEnvironment.help.txt') | Should-BeTrue
    }

    It 'has a Markdown page for every export and none for anything else' {
        $documented = @((Get-ChildItem -Path (Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'docs') -ChildPath 'TestEnvironment') -Filter *.md).BaseName |
                Where-Object { $_ -ne 'TestEnvironment' } | Sort-Object)
        $documented | Should-BeCollection ($script:Exported | Sort-Object)
    }

    It 'keeps each list item of a help page in one piece' {
        # Get-Help prints the text as it is stored. A continued line that has lost its indent ends the
        # item there, and the rest reads as a paragraph of its own. A marker can stand alone on its line,
        # with the text of the item below. A line of a paragraph that only happens to start with a dash
        # is an item too, for everything that reads Markdown, and is found when a line without an
        # indent follows it.
        $docsPath = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'docs') -ChildPath 'TestEnvironment'
        $pages = @(Get-ChildItem -LiteralPath $docsPath -Filter *.md)
        $itemCount = 0
        $broken = @(
            foreach ($page in $pages) {
                $inFence = $false
                $inItem = $false
                $number = 0
                foreach ($line in [System.IO.File]::ReadAllLines($page.FullName)) {
                    $number++
                    if ($line -match '^\s*```') {
                        $inFence = -not $inFence
                        $inItem = $false
                    } elseif ($inFence) {
                        continue
                    } elseif ($line -match '^\s*([-*+]|\d+\.)(\s|$)') {
                        $inItem = $true
                        $itemCount++
                    } elseif ($line -match '^\s*$' -or $line -match '^(#|---)') {
                        $inItem = $false
                    } elseif ($inItem -and $line -notmatch '^\s') {
                        '{0}:{1}' -f $page.Name, $number
                    }
                }
            }
        )
        $itemCount | Should-BeGreaterThan 100
        $broken | Should-BeCollection @()
    }

    It 'keeps each paragraph of a help page in one piece, and says nothing twice in it' {
        # Get-Help prints the lines as they are stored, so a line that breaks off in the middle of a
        # paragraph shows in the console. A line is broken where the next word would still fit within 80
        # characters. A line that starts with a label, as Author: and USE CASE: do, stands on its own.
        $findBreak = {
            param([string[]]$Line)

            $inFence = $false
            $previous = ''
            $paragraph = [System.Collections.Generic.List[string]]::new()
            for ($index = 0; $index -le $Line.Count; $index++) {
                $text = if ($index -lt $Line.Count) { $Line[$index] } else { '' }
                if ($text -match '^\s*```') { $inFence = -not $inFence }
                if ($inFence -or $text -match '^(\s|$|#|```|[-*+|]|\d+\.)') {
                    $sentences = @(($paragraph -join ' ') -split '(?<=[.!?])\s+' | Where-Object { $_ })
                    if (@($sentences | Select-Object -Unique).Count -lt $sentences.Count) { "$index twice" }
                    $paragraph.Clear()
                    $previous = ''
                    continue
                }
                $label = '^[A-Z]\w*( \w+)?: '
                if ($previous -and $previous -cnotmatch $label -and $text -cnotmatch $label -and
                    $previous.Length + 1 + ($text -split '\s')[0].Length -le 80) {
                    "$($index + 1)"
                }
                $previous = $text
                $paragraph.Add($text)
            }
        }
        $planted = @('The tag is removed last.', 'That', ('order matters. ' + 'x' * 70), 'end.', '', 'Author: A',
            'Blog: B', '', 'All of them. All of them.', '', '```', 'one', 'two', '```', '- item', '  more')
        @(& $findBreak $planted) | Should-BeCollection @('2', '3', '9 twice')

        $docsPath = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'docs') -ChildPath 'TestEnvironment'
        $pages = @(Get-ChildItem -LiteralPath $docsPath -Filter *.md)
        $pages.Count | Should-BeGreaterThan 50
        $broken = foreach ($page in $pages) {
            # The header of a page is data and not text.
            $lines = [System.IO.File]::ReadAllLines($page.FullName)
            $end = [System.Array]::IndexOf($lines, '---', 1)
            for ($index = 0; $index -le $end; $index++) { $lines[$index] = '' }
            foreach ($found in & $findBreak $lines) { '{0}:{1}' -f $page.Name, $found }
        }
        @($broken) | Should-BeCollection @()
    }

    It 'carries .EXTERNALHELP inside the help block of every exported function' {
        # Inside the <# #> block, on the same line as the keyword, filename only. Each of
        # those is a way the keyword can be present and still silently ignored.
        $pattern = '(?m)^\s*<#\s*\r?\n\s*\.EXTERNALHELP ' + [regex]::Escape($script:HelpFile) + '\s*$'
        $missing = @(
            foreach ($file in $script:ExportedFile) {
                if ((Get-Content -LiteralPath $file -Raw) -notmatch $pattern) { Split-Path -Path $file -Leaf }
            }
        )
        $missing | Should-BeCollection @()
    }

    It 'separates the help block from any comment that follows it' {
        # A '#' comment directly under the closing '#>' with no blank line between them is
        # parsed as part of the same comment group, and a group that opens with prose is not
        # a help topic. Get-Help then ignores .EXTERNALHELP with no error and serves an
        # autogenerated stub. Five dispatchers shipped exactly this shape.
        $offending = @(
            foreach ($file in $script:ExportedFile) {
                if ((Get-Content -LiteralPath $file -Raw) -match '#>[ \t]*\r?\n[ \t]*#') { Split-Path -Path $file -Leaf }
            }
        )
        $offending | Should-BeCollection @()
    }

    It 'keeps the exported comment block to the synopsis alone' {
        # .EXTERNALHELP makes Get-Help ignore the block, so anything more than a synopsis is a
        # second copy of the Markdown that nobody sees and that drifts.
        $offending = @(
            foreach ($file in $script:ExportedFile) {
                $text = Get-Content -LiteralPath $file -Raw
                $block = [regex]::Match($text, '(?s)<#(.*?)#>').Groups[1].Value
                if ($block -match '\.(DESCRIPTION|PARAMETER|EXAMPLE|OUTPUTS|INPUTS|NOTES|LINK)\b') { Split-Path -Path $file -Leaf }
            }
        )
        $offending | Should-BeCollection @()
    }

    It 'keeps full comment-based help on every function that is not exported' {
        $offending = @(
            foreach ($file in $script:OtherFile) {
                $text = Get-Content -LiteralPath $file -Raw
                if ($text -match '\.EXTERNALHELP') {
                    "$(Split-Path -Path $file -Leaf) carries .EXTERNALHELP"
                } elseif ($text -notmatch '\.DESCRIPTION') {
                    "$(Split-Path -Path $file -Leaf) has no .DESCRIPTION"
                }
            }
        )
        $offending | Should-BeCollection @()
    }

    It 'finds the scripts as well as the functions' {
        # A walk that found nothing would pass every check below.
        $script:FunctionHelp.Count | Should-BeGreaterThan $script:Exported.Count
        $scripts = @($script:ScriptHelp | ForEach-Object { $_.Where })
        $expected = @(
            'the script Build-Help.ps1'
            'the script Publish-Module.ps1'
            'the script Invoke-LiveCycle.ps1'
            'the script New-EntraTestSeedData.ps1'
            'the script Update-ADTestStub.ps1'
            'the script Invoke-UnitTest.ps1'
        )
        @($expected | Where-Object { $scripts -notcontains $_ }) | Should-BeCollection @()
        $scripts -contains 'the script Initialize.ps1' | Should-BeFalse
    }

    It 'gives every script and unexported function the DOC-01 help sections, and no version or date' {
        $offending = @(
            foreach ($entry in $script:Help) {
                $where = $entry.Where
                $help = $entry.Help
                # An export's help is compiled, and the tests above hold it. Only a block Get-Help
                # reads as external help is skipped, not a function that mentions the keyword.
                if ($help -and $help.MamlHelpFile) { continue }
                if (-not $help) {
                    "$where has no help Get-Help can find"
                    continue
                }
                if (-not $help.Synopsis) { "$where has no .SYNOPSIS" }
                if (-not $help.Description) { "$where has no .DESCRIPTION" }
                if (@($help.Inputs).Count -eq 0) { "$where has no .INPUTS" }
                if (@($help.Outputs).Count -eq 0) { "$where has no .OUTPUTS" }
                if (@($help.Examples).Count -eq 0) { "$where has no .EXAMPLE" }
                $documented = @($help.Parameters.Keys | ForEach-Object { $_.ToUpperInvariant() })
                foreach ($parameter in $entry.Parameters) {
                    $name = $parameter.Name.VariablePath.UserPath
                    if ($documented -notcontains $name.ToUpperInvariant()) { "$where has no .PARAMETER $name" }
                }
                # DOC-07: a version or a date in help is stale from the next edit on.
                if (@($help.Notes) -join "`n" -match '(?im)^\s*(Version|Date|Last Updated)\s*:') {
                    "$where has a version or date line in .NOTES"
                }
            }
        )
        $offending | Should-BeCollection @()
    }

    It 'keeps the synopsis of every function and every script to one line of at most 80 characters' {
        # DOC-10. Get-Help prints the synopsis as one line under NAME's command, and a longer one
        # wraps there; a synopsis that needs more room is a description. An export's synopsis is
        # read from its stub here, and the next test holds its Markdown to the same text.
        $offending = @(
            foreach ($entry in $script:Help) {
                $help = $entry.Help
                if (-not $help -or -not $help.Synopsis) { continue }
                $lines = @($help.Synopsis.Trim() -split '\r?\n')
                $length = $lines[0].Trim().Length
                if ($lines.Count -gt 1) {
                    '{0} has a synopsis on {1} lines' -f $entry.Where, $lines.Count
                } elseif ($length -gt 80) {
                    '{0} has a synopsis of {1} characters' -f $entry.Where, $length
                }
            }
        )
        $offending | Should-BeCollection @()
    }

    It 'gives every export the same synopsis in its stub, its Markdown page and the module page' {
        # The compiled help is built from the Markdown page, the module page lists the synopsis
        # again, and the stub's is what a reader of the source sees. Nothing else ties the three
        # together, so a synopsis shortened in one place would leave the others as they were.
        $docs = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'docs') -ChildPath 'TestEnvironment'
        $modulePage = [System.IO.File]::ReadAllText((Join-Path -Path $docs -ChildPath 'TestEnvironment.md'))
        # Each export's stub help, from the walk every help test shares. Every export has to be
        # found there, or a missed one would pass without being compared.
        $stubHelp = @{}
        foreach ($walked in $script:FunctionHelp) {
            $function = $walked.Function
            if ($script:Exported -contains $function.Name -and
                $script:ExportedFile -contains $function.Extent.File) {
                $stubHelp[$function.Name] = $walked.Help
            }
        }
        $stubHelp.Count | Should-Be $script:Exported.Count
        $offending = @(
            foreach ($name in $script:Exported) {
                $stub = $stubHelp[$name].Synopsis.Trim()
                $pageText = [System.IO.File]::ReadAllText((Join-Path -Path $docs -ChildPath "$name.md"))
                $synopsisPattern = '(?ms)^## SYNOPSIS[ \t]*\r?\n\s*(.*?)\s*\r?\n## '
                $page = [regex]::Match($pageText, $synopsisPattern).Groups[1].Value
                $entryPattern = '(?ms)^### \[' + [regex]::Escape($name) +
                    '\]\([^)]*\)[ \t]*\r?\n\s*(.*?)\s*(?:\r?\n###? |\z)'
                $entry = [regex]::Match($modulePage, $entryPattern).Groups[1].Value
                if (-not [string]::Equals($page, $stub, [System.StringComparison]::Ordinal)) {
                    "$name page says '$page' where the stub says '$stub'"
                }
                if (-not [string]::Equals($entry, $stub, [System.StringComparison]::Ordinal)) {
                    "$name module page says '$entry' where the stub says '$stub'"
                }
            }
        )
        $offending | Should-BeCollection @()
    }

    It 'installs every module in a workflow through the script that tries again' {
        # One failed answer from the Gallery failed a job before any of its checks had run.
        $workflowFolder = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath '.github') -ChildPath 'workflows'
        $lines = @(
            foreach ($file in Get-ChildItem -LiteralPath $workflowFolder -File) {
                foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                    if ($line -notmatch '^\s*#') { "$($file.Name): $($line.Trim())" }
                }
            }
        )

        @($lines -match '\b(Install|Save)-(PSResource|Module)\b') | Should-BeCollection @()
        @($lines -match 'Install-BuildModule\.ps1 -Name \S+ -Version ''\d+(\.\d+)+''').Count | Should-Be 11
    }

    It 'is built with one exact PlatyPS version, in the workflows and on a workstation' {
        # The help job compares the compiled file byte for byte, and another PlatyPS may write the
        # XML differently. A minimum version lets a workstation build with a newer one than CI has.
        $workflowFolder = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath '.github') -ChildPath 'workflows'
        $helpScript = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Build') -ChildPath 'Build-Help.ps1'
        $sources = @(Get-ChildItem -LiteralPath $workflowFolder -File | Select-Object -ExpandProperty FullName) + $helpScript
        $uses = @(
            foreach ($path in $sources) {
                foreach ($line in [System.IO.File]::ReadAllLines($path)) {
                    if ($line -match 'Microsoft\.PowerShell\.PlatyPS') {
                        $exact = [regex]::Match($line, '(?:PlatyPS -(?:Required)?Version |RequiredVersion = )''?(\d+(?:\.\d+)+)')
                        [PSCustomObject]@{ Line = $line.Trim(); Version = $exact.Groups[1].Value }
                    }
                }
            }
        )

        # Two jobs of the quality gates, the release, and the #Requires line and import of the script.
        $uses | Should-BeCollection -Count 5
        @($uses | Where-Object { -not $_.Version } | ForEach-Object { $_.Line }) | Should-BeCollection @()
        @($uses | Select-Object -ExpandProperty Version -Unique) | Should-BeCollection -Count 1
    }
}


Describe 'Scripts that run on Windows PowerShell' -Tag 'Unit', 'Contract' {

    BeforeDiscovery {
        # Every script in the repository that takes parameters and does not require PowerShell 6 or
        # later: the seed generators, the test runner, the stub generator. A function file has no
        # param block of its own, and a test file is run by Pester.
        $repositoryRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
        . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/RepositoryFile.ps1')
        $script:DesktopScript = @(
            foreach ($file in Get-TestRepositoryFile -RepositoryRoot $repositoryRoot) {
                $relative = $file.FullName.Substring($repositoryRoot.Length).TrimStart('\', '/')
                if ($file.Name -like '*.Tests.ps1') {
                    continue
                }
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                $required = $null
                if ($ast.ScriptRequirements) {
                    $required = $ast.ScriptRequirements.RequiredPSVersion
                }
                if ($ast.ParamBlock -and ($null -eq $required -or $required.Major -lt 6)) {
                    @{ Name = $relative; LiteralPath = $file.FullName }
                }
            }
        )
    }

    BeforeAll {
        # Windows PowerShell 5.1 leaves these empty while it binds the parameter defaults of a script
        # run with -File, and gives no error: a default built from one points at the current folder
        # or makes Join-Path refuse an empty path. They have their value in the script's body.
        $script:FindLocationDefault = {
            param([System.Management.Automation.Language.ScriptBlockAst]$Ast)

            foreach ($parameter in $Ast.ParamBlock.Parameters) {
                if (-not $parameter.DefaultValue) {
                    continue
                }
                $names = @($parameter.DefaultValue.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.VariableExpressionAst] -and
                            $node.VariablePath.UserPath -in 'PSScriptRoot', 'PSCommandPath', 'MyInvocation'
                        }, $true) | ForEach-Object { $_.VariablePath.UserPath })
                if ($names.Count -gt 0) {
                    '${0} defaults from ${1}' -f $parameter.Name.VariablePath.UserPath, $names[0]
                }
            }
        }
    }

    It 'finds a default built from the script''s location, the shape this suite refuses' {
        $source = "param([string]`$Data = (Join-Path `$PSScriptRoot 'Data'), [string]`$Name = 'x')"
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)

        @(& $script:FindLocationDefault -Ast $ast) | Should-BeCollection -Count 1
    }

    It '<Name> sets no parameter default from its own location' -ForEach $script:DesktopScript {
        $ast = (& $script:GetParsed $LiteralPath).Ast

        $found = @(& $script:FindLocationDefault -Ast $ast)
        $found | Should-BeCollection @()
    }
}

Describe 'Scripts that are run directly' -Tag 'Unit', 'Contract' {

    BeforeDiscovery {
        # ERR-01. Every script is run directly by a person or a workflow, whether or not it has a
        # param block, unless the module loads it or another script dot-sources it: then it runs
        # in its loader's scope and must not change that scope's strict mode. The module loads
        # the files directly under Core/ and Public/, each provider's Private/ and Public/, and
        # its Initialize.ps1 (TestEnvironment.psm1). The test files are run by Pester. The
        # staged copy in out/ and a worktree checked out below this folder are other copies of
        # these files, and Get-TestRepositoryFile leaves them out.
        $repositoryRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
        . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/RepositoryFile.ps1')
        . (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Helpers/AstNode.ps1')
        $moduleLoaded = @('Core/*.ps1', 'Public/*.ps1', 'Providers/*/Private/*.ps1',
            'Providers/*/Public/*.ps1', 'Providers/*/Initialize.ps1')
        $parsed = @(
            foreach ($file in Get-TestRepositoryFile -RepositoryRoot $repositoryRoot) {
                $relative = $file.FullName.Substring($repositoryRoot.Length).TrimStart('\', '/')
                $relative = $relative.Replace('\', '/')
                # -like lets * cross a /, so a pattern counts only when the path has its depth.
                $depth = $relative.Split('/').Count
                $loaded = @($moduleLoaded | Where-Object {
                        $relative -like $_ -and $_.Split('/').Count -eq $depth
                    })
                $ast = [System.Management.Automation.Language.Parser]::ParseFile(
                    $file.FullName, [ref]$null, [ref]$null)
                @{ Name = $relative; File = $file; Ast = $ast; ModuleLoaded = ($loaded.Count -gt 0) }
            }
        )

        $dotSourced = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($source in $parsed) {
            $calls = Find-TestAstNode -Ast $source.Ast -Type CommandAst -Where {
                param($node)
                $node.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
            }
            foreach ($call in $calls) {
                $names = $call.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                        $node.Value -like '*.ps1'
                    }, $true)
                foreach ($name in $names) {
                    $null = $dotSourced.Add((Split-Path -Path $name.Value -Leaf))
                }
            }
        }

        $script:DirectScript = @(
            foreach ($source in $parsed) {
                if ($source.File.Name -like '*.Tests.ps1' -or $source.ModuleLoaded) {
                    continue
                }
                # A dot-sourced file is named by its leaf, because the path is usually built from
                # $PSScriptRoot at run time. A run-directly script that shares a leaf name with a
                # dot-sourced one would be left out; none does.
                if ($dotSourced.Contains($source.File.Name)) {
                    continue
                }
                @{ Name = $source.Name; LiteralPath = $source.File.FullName }
            }
        )
        $script:DirectScriptNames = @{ Names = @($script:DirectScript | ForEach-Object { $_.Name }) }
    }

    It 'finds the scripts that are run directly and leaves out the loaded and dot-sourced ones' -ForEach (
        $script:DirectScriptNames) {
        $Names.Count | Should-BeGreaterThan 9
        $Names | Should-ContainCollection 'Verify/Invoke-LiveCycle.ps1'
        $Names | Should-ContainCollection 'Tests/Stubs/Update-ADTestStub.ps1'
        $Names | Should-ContainCollection 'Providers/PingOne/Tools/New-PingOneTestSeedData.ps1'
        $leftOut = @('Core/Get-TestRuntime.ps1', 'Providers/Okta/Initialize.ps1', 'Add-ADTestStubPath.ps1',
            'SeedGeneratorHelper.ps1', 'CommandAst.ps1', 'RepositoryFile.ps1')
        foreach ($name in $leftOut) {
            @($Names | Where-Object { $_ -like "*$name" }).Count | Should-Be 0
        }
    }

    It '<Name> sets strict mode and stops on errors as its first two statements' -ForEach $script:DirectScript {
        $ast = (& $script:GetParsed $LiteralPath).Ast
        $first = @($ast.EndBlock.Statements | Select-Object -First 2 | ForEach-Object { $_.Extent.Text })

        # ERR-01 asks for both, directly after the param block where there is one, in either
        # order.
        $first | Should-BeCollection -Count 2
        $first | Should-ContainCollection 'Set-StrictMode -Version Latest'
        $first | Should-ContainCollection '$ErrorActionPreference = ''Stop'''
    }
}
