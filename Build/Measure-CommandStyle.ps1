#Requires -Version 7.6

<#
.SYNOPSIS
Counts the command calls that STY-14 asks about: aliases and arguments given by position.

.DESCRIPTION
STY-14 asks for commands to be called by their full name with named parameters, and allows one
leading positional argument where it cannot be misread. Join-Path is already held to that by a
contract test. This script measures the rest of the rule across the repository, so that whether to
sweep it, and how far, can be decided from the numbers.

Every .ps1 and .psm1 file under the repository root is parsed, apart from out/ and the generated
stubs under Tests/Stubs. Each command call is bound with the parser's StaticParameterBinder, inside
the module's scope so that its private functions resolve as well. A call is counted when its name
is an alias, when more than one argument binds by position, or when its one positional argument is
not the first argument. The generated stubs under Tests/Stubs are appended to PSModulePath for
this process, as the unit suite does, so that the RSAT and SecretManagement cmdlets resolve where
they are not installed, and every function a file defines, in a test or a dot-sourced helper, is
defined in the measuring scope from its parsed body, without running any of the file. A call whose
command still cannot be resolved, such as a native program, is counted apart, because which of its
arguments bind by position is not known.

The script imports the module again with -Force, in the session that runs it, and puts
PSModulePath back when it ends; it changes no file. It writes one object for each folder and
command, and with -Detail one object for each call.

.PARAMETER Path
The folder whose files are measured. Defaults to the repository root. The module is imported from
the repository either way, so that its commands resolve.

.PARAMETER Detail
Writes one object for each counted call, with its file and line, instead of the totals.

.EXAMPLE
./Build/Measure-CommandStyle.ps1 | Format-Table -AutoSize

Shows, for each top-level folder and command, how many calls use an alias or more positional
arguments than STY-14 allows.

.EXAMPLE
./Build/Measure-CommandStyle.ps1 -Detail | Where-Object Folder -EQ 'Providers'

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
$manifestPath = Join-Path -Path $repositoryRoot -ChildPath 'TestEnvironment.psd1'
$module = Import-Module -Name $manifestPath -Force -PassThru
$measureRoot = (Resolve-Path -LiteralPath $Path).Path
$stubPath = Join-Path -Path (Join-Path -Path $repositoryRoot -ChildPath 'Tests') -ChildPath 'Stubs'

$skipped = @(
    (Join-Path -Path $measureRoot -ChildPath 'out')
    (Join-Path -Path (Join-Path -Path $measureRoot -ChildPath 'Tests') -ChildPath 'Stubs')
    (Join-Path -Path $measureRoot -ChildPath '.git')
)
$files = @(Get-ChildItem -LiteralPath $measureRoot -Recurse -File -Include '*.ps1', '*.psm1' |
        Where-Object {
            $filePath = $_.FullName
            $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
            -not @($skipped | Where-Object { $filePath.StartsWith($_, $ignoreCase) })
        })

# Bound inside the module, so that a private function resolves as an exported one does.
$measure = {
    param([System.IO.FileInfo[]]$File, [string]$Root)

    $language = 'System.Management.Automation.Language'
    $parsed = [ordered]@{}
    foreach ($item in $File) {
        $tokens = $null
        $parseErrors = $null
        $parsed[$item.FullName] = [System.Management.Automation.Language.Parser]::ParseFile(
            $item.FullName, [ref]$tokens, [ref]$parseErrors)
    }

    # A function that only a test file or a dot-sourced helper defines is defined here from its body,
    # which binds a call to it without running the file.
    foreach ($fileAst in $parsed.Values) {
        $isDefinition = { param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }
        foreach ($definition in $fileAst.FindAll($isDefinition, $true)) {
            if (-not (Get-Command -Name $definition.Name -ErrorAction SilentlyContinue)) {
                Set-Item -Path "function:script:$($definition.Name)" -Value $definition.Body.GetScriptBlock()
            }
        }
    }

    foreach ($item in $File) {
        $ast = $parsed[$item.FullName]
        $relative = [System.IO.Path]::GetRelativePath($Root, $item.FullName)
        $folder = ($relative -split '[\\/]')[0]
        if ($folder -eq $item.Name) { $folder = '(root)' }

        $isCall = { param($node) $node -is [System.Management.Automation.Language.CommandAst] }
        foreach ($call in $ast.FindAll($isCall, $true)) {
            $name = $call.GetCommandName()
            if (-not $name) { continue }

            $kind = $null
            $resolved = Get-Command -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -eq $resolved) {
                $kind = 'Unresolved'
            } elseif ($resolved.CommandType -eq 'Alias') {
                $kind = 'Alias'
            } elseif ($resolved.CommandType -in 'Function', 'Cmdlet', 'Filter') {
                $elements = @($call.CommandElements | Select-Object -Skip 1)
                $binding = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($call, $true)
                $positions = @(
                    foreach ($entry in $binding.BoundParameters.GetEnumerator()) {
                        $value = $entry.Value.Value
                        if ($null -eq $value -or $value -is "$language.CommandParameterAst") { continue }
                        $index = [array]::IndexOf($elements, $value)
                        if ($index -lt 0) { continue }
                        # Named only when the name before the value is this parameter's, written in
                        # full, shortened or as an alias. A switch before a value does not name it.
                        $names = @($entry.Key)
                        if ($resolved.Parameters.ContainsKey($entry.Key)) {
                            $names += $resolved.Parameters[$entry.Key].Aliases
                        }
                        $previous = $null
                        if ($index -gt 0) { $previous = $elements[$index - 1] }
                        $named = ($previous -is "$language.CommandParameterAst" -and
                            $null -eq $previous.Argument -and
                            @($names | Where-Object { $_ -like "$($previous.ParameterName)*" }).Count -gt 0)
                        if (-not $named) { $index }
                    }
                )
                $leadingOnly = $positions.Count -eq 1 -and $positions[0] -eq 0
                if ($positions.Count -gt 0 -and -not $leadingOnly) {
                    $kind = 'Positional'
                }
            }
            if ($null -eq $kind) { continue }

            [PSCustomObject]@{
                PSTypeName = 'TestEnvironment.Build.CommandStyleCall'
                Folder = $folder
                Command = $name
                Kind = $kind
                Path = $relative
                Line = $call.Extent.StartLineNumber
            }
        }
    }
}

# Appended, as the unit suite appends it, so that a host with RSAT binds the real cmdlets.
$savedModulePath = $env:PSModulePath
try {
    $env:PSModulePath = $env:PSModulePath + [System.IO.Path]::PathSeparator + $stubPath
    $calls = @(& $module $measure -File $files -Root $measureRoot)
} finally {
    $env:PSModulePath = $savedModulePath
}
if ($Detail) {
    $calls
    return
}

foreach ($group in ($calls | Group-Object -Property Folder, Kind, Command | Sort-Object -Property Name)) {
    $first = $group.Group[0]
    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.Build.CommandStyleCount'
        Folder = $first.Folder
        Kind = $first.Kind
        Command = $first.Command
        Count = $group.Count
    }
}
