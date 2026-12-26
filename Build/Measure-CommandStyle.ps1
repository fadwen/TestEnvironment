#Requires -Version 7.6

<#
.SYNOPSIS
Counts the aliases and positional arguments in command calls, for STY-14.

.DESCRIPTION
STY-14 asks for commands to be called by their full name with named parameters, and allows one
leading positional argument where it cannot be misread. Contract tests hold Join-Path, Split-Path
and Where-Object to that, in the source and in the documented examples. This script finds the calls
of every other command that break the rule, and the aliases. It is run by hand and is not a test,
because it resolves every command that the repository calls, which takes about 25 seconds.

The files measured are the .ps1 and .psm1 files that git tracks under -Path, apart from the
generated stubs under Tests/Stubs, so that the result does not depend on what else is in the working
tree. A folder outside a git repository, or any folder where git is not installed, is walked
instead, by the function the contract tests list the repository with. The walk leaves out .git and
out/ directly under the folder, Tests/Stubs, and any folder below it that holds a git worktree or a
clone, because such a folder is a second copy of the module or another repository.

A call is counted when its name is an alias, when more than one argument binds by position, or when
its one positional argument is not the first argument. A value counts as named only when the
parameter name in front of it is that parameter's own, written in full, shortened, as an alias or
in the -Name:value form; a switch in front of a value does not name it.

How a call binds is decided in this order:

- A function the file itself defines is bound from its definition in the file: its parameters,
  their aliases and switches are read from the syntax tree, in the param() form or the
  function Name($Parameter) form, and every argument that no parameter name takes counts as
  positional. A name the definition does not declare, such as -ErrorAction, is taken to be a
  common parameter that takes the value after it, unless it is -Verbose, -Debug, -WhatIf or
  -Confirm. Nothing of the file is run or defined.
- A function that a file other than a test file defines, such as a helper the tests dot-source, is
  bound the same way. When two such files define one name with different parameters, the first
  file in path order is used and a warning names the name.
- Anything else is resolved with Get-Command inside the module's scope, so that its private
  functions resolve, and bound with the parser's StaticParameterBinder. The generated stubs are on
  PSModulePath for this, as in the unit suite, so the RSAT and SecretManagement cmdlets resolve
  where they are not installed.

A call to Pester's blocks (Describe, Context, It, Mock, InModuleScope, BeforeAll, BeforeEach,
AfterAll, AfterEach and BeforeDiscovery) with a name and a block by position is counted as kind
PesterBlock, because that is the form Pester documents. A call whose command cannot be resolved,
such as a native program, is counted as Unresolved, because which of its arguments bind by position
is not known.

The measurement runs in a background job, a child process, which imports the module and the stub modules it
needs; the session that runs the script is left as it was, and no file is changed. The script
writes one object for each folder, kind and command, and with -Detail one object for each call.

.PARAMETER Path
The folder whose files are measured. Defaults to the repository root. The module is imported from
the repository either way, so that its commands resolve.

.PARAMETER Detail
Writes one object for each counted call, with its file and line, instead of the totals.

.EXAMPLE
./Build/Measure-CommandStyle.ps1 | Where-Object -Property Kind -NE -Value 'PesterBlock'

Shows, for each top-level folder and command, how many calls use an alias or more positional
arguments than STY-14 allows, leaving out Pester's own blocks.

.EXAMPLE
./Build/Measure-CommandStyle.ps1 -Detail | Where-Object -Property Folder -EQ -Value 'Providers'

Lists each counted call in the provider code, with its file and line.

.INPUTS
None.

.OUTPUTS
TestEnvironment.Build.CommandStyleCount, or TestEnvironment.Build.CommandStyleCall with -Detail.
#>
[CmdletBinding()]
[OutputType('TestEnvironment.Build.CommandStyleCount', 'TestEnvironment.Build.CommandStyleCall')]
param(
    [Parameter()]
    [string]$Path = (Split-Path -Path $PSScriptRoot -Parent),

    [Parameter()]
    [switch]$Detail
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Path $PSScriptRoot -Parent
$measureRoot = (Resolve-Path -LiteralPath $Path).Path
$separator = [System.IO.Path]::DirectorySeparatorChar
$ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
$stubRoot = Join-Path -Path (Join-Path -Path $repositoryRoot -ChildPath 'Tests') -ChildPath 'Stubs'

$inRepository = $false
if (Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue) {
    $null = & git -C $measureRoot rev-parse --is-inside-work-tree 2>$null
    $inRepository = $LASTEXITCODE -eq 0
}
if ($inRepository) {
    $tracked = @(& git -C $measureRoot -c core.quotePath=false ls-files -- '*.ps1' '*.psm1')
    if ($LASTEXITCODE -ne 0) {
        throw "git ls-files failed in '$measureRoot' with exit code $LASTEXITCODE."
    }
    $candidates = @($tracked | ForEach-Object {
            [System.IO.Path]::GetFullPath((Join-Path -Path $measureRoot -ChildPath $_))
        })
    $skipped = @($stubRoot)
} else {
    $helperRoot = Join-Path -Path (Join-Path -Path $repositoryRoot -ChildPath 'Tests') -ChildPath 'Helpers'
    . (Join-Path -Path $helperRoot -ChildPath 'RepositoryFile.ps1')
    $candidates = @(foreach ($filter in '*.ps1', '*.psm1') {
            Get-TestRepositoryFile -RepositoryRoot $measureRoot -Filter $filter | ForEach-Object { $_.FullName }
        })
    $skipped = @(
        $stubRoot
        (Join-Path -Path (Join-Path -Path $measureRoot -ChildPath 'Tests') -ChildPath 'Stubs')
    )
}
# A folder matches only with the separator after it, so that Stubs does not also take StubsOfMine.
$skippedFolders = @($skipped | ForEach-Object { $_.TrimEnd($separator) + $separator })
$files = @($candidates | Where-Object {
        $filePath = $_
        -not @($skippedFolders | Where-Object { $filePath.StartsWith($_, $ignoreCase) })
    } | Sort-Object)

# Run in a background job: it imports the module and the stub modules that Get-Command loads, and
# none of that is left in the session that runs this script.
$measure = {
    param([string]$RepositoryRoot, [string]$MeasureRoot, [string[]]$File)

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Appended, as the unit suite appends it, so that a host with RSAT binds the real cmdlets.
    $stubPath = Join-Path -Path (Join-Path -Path $RepositoryRoot -ChildPath 'Tests') -ChildPath 'Stubs'
    $env:PSModulePath = $env:PSModulePath + [System.IO.Path]::PathSeparator + $stubPath
    $manifestPath = Join-Path -Path $RepositoryRoot -ChildPath 'TestEnvironment.psd1'
    $module = Import-Module -Name $manifestPath -PassThru -WarningAction SilentlyContinue

    # Bound inside the module, so that a private function resolves as an exported one does.
    & $module {
        param([string]$Root, [string[]]$File)

        $language = 'System.Management.Automation.Language'
        $commonSwitches = @('Verbose', 'Debug', 'WhatIf', 'Confirm')
        $pesterBlock = @(
            'Describe', 'Context', 'It', 'Mock', 'InModuleScope', 'BeforeAll', 'BeforeEach', 'AfterAll',
            'AfterEach', 'BeforeDiscovery'
        )

        # What the parser says a function defined in a file takes, read from the syntax tree.
        $readSignature = {
            param($Definition)

            $parameterAsts = @()
            $paramBlock = $Definition.Body.ParamBlock
            if ($null -ne $Definition.Parameters) {
                $parameterAsts = @($Definition.Parameters)
            } elseif ($null -ne $paramBlock) {
                $parameterAsts = @($paramBlock.Parameters)
            }

            $parameters = foreach ($parameterAst in $parameterAsts) {
                $aliases = [System.Collections.Generic.List[string]]::new()
                $position = $null
                $isSwitch = $false
                foreach ($attribute in $parameterAst.Attributes) {
                    $typeName = $attribute.TypeName.Name
                    if ($typeName -in 'switch', 'System.Management.Automation.SwitchParameter') {
                        $isSwitch = $true
                    } elseif ($typeName -eq 'Alias') {
                        foreach ($argument in $attribute.PositionalArguments) {
                            if ($argument -is "$language.StringConstantExpressionAst") {
                                $aliases.Add($argument.Value)
                            }
                        }
                    } elseif ($typeName -eq 'Parameter') {
                        foreach ($named in $attribute.NamedArguments) {
                            if ($named.ArgumentName -eq 'Position' -and
                                $named.Argument -is "$language.ConstantExpressionAst") {
                                $position = [int]$named.Argument.Value
                            }
                        }
                    }
                }
                [PSCustomObject]@{
                    Name = $parameterAst.Name.VariablePath.UserPath
                    Aliases = $aliases.ToArray()
                    IsSwitch = $isSwitch
                    Position = $position
                }
            }

            [PSCustomObject]@{
                Parameters = @($parameters)
                Text = (@($parameters | ForEach-Object {
                            '{0}:{1}:{2}' -f $_.Name, $_.IsSwitch, $_.Position
                        }) -join ',')
            }
        }

        # The indexes of the arguments a call gives by position, for a function read from its file.
        $bindFromSignature = {
            param($Call, $Signature)

            $elements = @($Call.CommandElements | Select-Object -Skip 1)
            $index = 0
            while ($index -lt $elements.Count) {
                $element = $elements[$index]
                if ($element -is "$language.CommandParameterAst") {
                    $typed = $element.ParameterName
                    $exact = @($Signature.Parameters | Where-Object {
                            $_.Name -eq $typed -or $_.Aliases -contains $typed
                        })
                    $matched = $exact
                    if ($exact.Count -eq 0) {
                        $matched = @($Signature.Parameters | Where-Object {
                                $shortened = @($_.Aliases | Where-Object { $_ -like "$typed*" })
                                $_.Name -like "$typed*" -or $shortened.Count -gt 0
                            })
                    }
                    if ($null -ne $element.Argument) {
                        $takesValue = $false
                    } elseif ($matched.Count -eq 1) {
                        $takesValue = -not $matched[0].IsSwitch
                    } else {
                        # A name the definition does not declare is a common parameter, or one the
                        # call gets wrong; either way the value after it is not given by position,
                        # unless the name is one of the common switches.
                        $commonSwitch = @($commonSwitches | Where-Object { $_ -like "$typed*" })
                        $takesValue = $commonSwitch.Count -eq 0
                    }
                    if ($takesValue) { $index += 2 } else { $index++ }
                    continue
                }
                $splatted = $element -is "$language.VariableExpressionAst" -and $element.Splatted
                if (-not $splatted) { $index }
                $index++
            }
        }

        # The indexes of the arguments a call gives by position, for a command Get-Command resolves.
        $bindResolved = {
            param($Call, $Resolved)

            $elements = @($Call.CommandElements | Select-Object -Skip 1)
            $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($Call, $true)
            foreach ($entry in $binding.BoundParameters.GetEnumerator()) {
                $value = $entry.Value.Value
                if ($null -eq $value -or $value -is "$language.CommandParameterAst") { continue }
                $index = [array]::IndexOf($elements, $value)
                if ($index -lt 0) { continue }
                # Named only when the name before the value is this parameter's, written in full,
                # shortened or as an alias. A switch before a value does not name it.
                $names = @($entry.Key)
                if ($Resolved.Parameters.ContainsKey($entry.Key)) {
                    $names += $Resolved.Parameters[$entry.Key].Aliases
                }
                $previous = $null
                if ($index -gt 0) { $previous = $elements[$index - 1] }
                $named = ($previous -is "$language.CommandParameterAst" -and
                    $null -eq $previous.Argument -and
                    @($names | Where-Object { $_ -like "$($previous.ParameterName)*" }).Count -gt 0)
                if (-not $named) { $index }
            }
        }

        $isDefinition = { param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }
        $isCall = { param($node) $node -is [System.Management.Automation.Language.CommandAst] }

        $parsed = [ordered]@{}
        foreach ($item in $File) {
            $tokens = $null
            $parseErrors = $null
            $parsed[$item] = [System.Management.Automation.Language.Parser]::ParseFile(
                $item, [ref]$tokens, [ref]$parseErrors)
        }

        # Functions of the files that are not test files, such as the helpers the tests dot-source.
        $shared = @{}
        foreach ($item in $File) {
            if ($item.EndsWith('.Tests.ps1', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            foreach ($definition in $parsed[$item].FindAll($isDefinition, $true)) {
                $signature = & $readSignature $definition
                if (-not $shared.ContainsKey($definition.Name)) {
                    $shared[$definition.Name] = $signature
                } elseif ($shared[$definition.Name].Text -ne $signature.Text) {
                    Write-Warning ("'$($definition.Name)' is defined with different parameters in more than one " +
                        'file; the first definition in path order is used.')
                }
            }
        }

        foreach ($item in $File) {
            $relative = [System.IO.Path]::GetRelativePath($Root, $item)
            $folder = ($relative -split '[\\/]')[0]
            if ($folder -eq $relative) { $folder = '(root)' }

            # The file's own functions, the last definition of a name winning as it does when run.
            $own = @{}
            foreach ($definition in $parsed[$item].FindAll($isDefinition, $true)) {
                $own[$definition.Name] = & $readSignature $definition
            }

            foreach ($call in $parsed[$item].FindAll($isCall, $true)) {
                $name = $call.GetCommandName()
                if (-not $name) { continue }

                $kind = $null
                $positions = $null
                if ($pesterBlock -contains $name) {
                    # A value is positional unless the parameter name before it takes it; -Skip and
                    # -Focus are the switches the blocks are written with.
                    $loose = 0
                    $elements = @($call.CommandElements | Select-Object -Skip 1)
                    for ($index = 0; $index -lt $elements.Count; $index++) {
                        $element = $elements[$index]
                        if ($element -is "$language.CommandParameterAst") { continue }
                        $previous = $null
                        if ($index -gt 0) { $previous = $elements[$index - 1] }
                        $takenByName = ($previous -is "$language.CommandParameterAst" -and
                            $null -eq $previous.Argument -and $previous.ParameterName -notin 'Skip', 'Focus')
                        if (-not $takenByName) { $loose++ }
                    }
                    if ($loose -ge 2) { $kind = 'PesterBlock' }
                } elseif ($own.ContainsKey($name)) {
                    $positions = @(& $bindFromSignature $call $own[$name])
                } elseif ($shared.ContainsKey($name)) {
                    $positions = @(& $bindFromSignature $call $shared[$name])
                } else {
                    $resolved = Get-Command -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($null -eq $resolved) {
                        $kind = 'Unresolved'
                    } elseif ($resolved.CommandType -eq 'Alias') {
                        $kind = 'Alias'
                    } elseif ($resolved.CommandType -in 'Function', 'Cmdlet', 'Filter') {
                        $positions = @(& $bindResolved $call $resolved)
                    }
                }

                if ($null -ne $positions) {
                    $leadingOnly = $positions.Count -eq 1 -and $positions[0] -eq 0
                    if ($positions.Count -gt 0 -and -not $leadingOnly) { $kind = 'Positional' }
                }
                if ($null -eq $kind) { continue }

                [PSCustomObject]@{
                    Folder = $folder
                    Command = $name
                    Kind = $kind
                    Path = $relative
                    Line = $call.Extent.StartLineNumber
                }
            }
        }
    } -Root $MeasureRoot -File $File
}

# A background job is a child process of its own, and its objects come back deserialized.
$job = Start-Job -ScriptBlock $measure -ArgumentList $repositoryRoot, $measureRoot, $files
try {
    $found = @(Receive-Job -Job $job -Wait -ErrorAction Stop)
} finally {
    Remove-Job -Job $job -Force
}

# The child's objects arrive deserialized; each is written again with this script's type name.
$calls = foreach ($call in $found) {
    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Build.CommandStyleCall'
        Folder = $call.Folder
        Command = $call.Command
        Kind = $call.Kind
        Path = $call.Path
        Line = $call.Line
    }
}
if ($Detail) {
    $calls
    return
}

foreach ($group in (@($calls) | Group-Object -Property Folder, Kind, Command | Sort-Object -Property Name)) {
    $first = $group.Group[0]
    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Build.CommandStyleCount'
        Folder = $first.Folder
        Kind = $first.Kind
        Command = $first.Command
        Count = $group.Count
    }
}
