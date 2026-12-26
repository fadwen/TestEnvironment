#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The measurement behind the STY-14 decision (#184). It is a build script for PowerShell 7.6, so
    it runs in a process of its own here, from a small script that takes the paths as arguments and
    writes what the measurement returned to a file, against folders of files whose calls are known.
#>

BeforeAll {
    $script:RepositoryRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $script:ScriptPath = Join-Path -Path (Join-Path -Path $script:RepositoryRoot -ChildPath 'Build') -ChildPath 'Measure-CommandStyle.ps1'
    $script:Pwsh = Get-Command -Name pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $script:Git = Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    $script:RunnerPath = Join-Path -Path $TestDrive -ChildPath 'Run-Measure.ps1'
    $runner = @'
param($Script, $Folder, $OutFile)
$ErrorActionPreference = 'Stop'
$warnings = $null
$calls = @(& $Script -Path $Folder -Detail -WarningVariable warnings -WarningAction SilentlyContinue)
$summary = @(& $Script -Path $Folder -WarningAction SilentlyContinue)
$result = [PSCustomObject]@{
    Calls = @($calls | ForEach-Object { '{0}:{1}:{2}:{3}' -f $_.Path, $_.Line, $_.Kind, $_.Command })
    Summary = @($summary | ForEach-Object { '{0}:{1}:{2}:{3}' -f $_.Folder, $_.Kind, $_.Command, $_.Count })
    SummaryType = @($summary | ForEach-Object { $_.PSObject.TypeNames[0] } | Select-Object -Unique)
    Warnings = @($warnings | ForEach-Object { "$_" })
    Modules = @(Get-Module | ForEach-Object { $_.Name })
}
[System.IO.File]::WriteAllText($OutFile, ($result | ConvertTo-Json -Depth 3))
'@
    [System.IO.File]::WriteAllText($script:RunnerPath, $runner)

    # Measures a folder in a PowerShell 7 process and gives back what the runner wrote. The paths
    # go to the runner as arguments, so no command text is built from them.
    $script:InvokeMeasure = {
        param([string]$Folder)

        $outFile = Join-Path -Path $TestDrive -ChildPath ([System.IO.Path]::GetRandomFileName())
        $arguments = @('-NoProfile', '-NonInteractive', '-File', $script:RunnerPath, $script:ScriptPath, $Folder, $outFile)
        $output = & $script:Pwsh.Source @arguments 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "The measurement failed with exit code ${LASTEXITCODE}: $($output -join "`n")"
        }
        [System.IO.File]::ReadAllText($outFile) | ConvertFrom-Json
    }

    $script:WriteFixture = {
        param([string]$Folder, [string]$Name, [string[]]$Line)

        $filePath = Join-Path -Path $Folder -ChildPath $Name
        $null = New-Item -Path (Split-Path -Path $filePath -Parent) -ItemType Directory -Force
        [System.IO.File]::WriteAllLines($filePath, $Line)
    }
}

Describe 'Measure-CommandStyle' -Tag 'Unit', 'Build' {

    Context 'Core Functionality' {

        Context 'A folder outside a git repository' {

            BeforeAll {
                $fixture = Join-Path -Path $TestDrive -ChildPath 'fixture'
                & $script:WriteFixture $fixture 'calls.ps1' @(
                    'gci -LiteralPath .'
                    "Split-Path 'C:\a\b' -Leaf"
                    "Join-Path 'a' 'b'"
                    "Get-ChildItem -Recurse 'C:\x'"
                    'function Use-Mine { param($First, $Second) }'
                    'Use-Mine 1 2'
                    'Use-Mine -First 1 -Second 2'
                    'no-such-native-tool --flag'
                    "Join-Path -Pa 'a' -Child 'b'"
                    'Get-ChildItem -LP .'
                    "Join-Path -Path:'a' -ChildPath:'b'"
                    "Join-Path 'c' 'd'"
                    'function Use-Paren($First, $Second) { }'
                    'Use-Paren 1 2'
                    'Use-Paren -First 1 -Second 2'
                    "Get-ADUser -Identity 'someone'"
                    'Use-Mine -ErrorAction Stop -Verbose'
                    'Use-Mine -WhatIf 1'
                )
                & $script:WriteFixture $fixture 'blocks.Tests.ps1' @(
                    "Describe 'outer' {"
                    "    It 'inner' { }"
                    "    It -Name 'named' -Test { }"
                    '    Use-Shared 1 2'
                    '}'
                )
                & $script:WriteFixture $fixture 'helper.ps1' @(
                    'function Use-Shared { param($Value, $Other) }'
                )
                & $script:WriteFixture $fixture 'other-helper.ps1' @(
                    'function Use-Shared { param([switch]$Flag) }'
                )
                & $script:WriteFixture $fixture '.github/scripts/workflow.ps1' @('gci .')
                & $script:WriteFixture $fixture '.git/hooks/hook.ps1' @('gci .')
                & $script:WriteFixture $fixture 'out/staged.ps1' @('gci .')
                & $script:WriteFixture $fixture 'outline.ps1' @('gci .')
                & $script:WriteFixture $fixture 'Tests/Stubs/stub.ps1' @('gci .')
                & $script:WriteFixture $fixture 'module.psm1' @('gci .')
                # A worktree has a .git file and a clone a .git folder. Both are other repositories.
                & $script:WriteFixture $fixture '.claude/worktrees/copy/.git' @('gitdir: elsewhere')
                & $script:WriteFixture $fixture '.claude/worktrees/copy/Core/copy.ps1' @('gci .')
                & $script:WriteFixture $fixture 'vendor/other/.git/hooks/hook.ps1' @('gci .')
                & $script:WriteFixture $fixture 'vendor/other/other.ps1' @('gci .')
                # A name that starts with a dot is hidden on Linux and macOS. On Windows it takes the
                # attribute, so that the listing meets a hidden folder on every platform.
                $dotFolder = Get-Item -LiteralPath (Join-Path -Path $fixture -ChildPath '.github') -Force
                $dotFolder.Attributes = $dotFolder.Attributes -bor [System.IO.FileAttributes]::Hidden

                $script:Result = $null
                if ($null -ne $script:Pwsh) {
                    $script:Result = & $script:InvokeMeasure $fixture
                }
            }

            It 'counts an alias, the calls past one leading positional argument, and the unresolved command' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                $found = @($script:Result.Calls | Where-Object { $_ -like 'calls.ps1:*' })

                $found | Should-BeCollection -Count 8
                $found | Should-ContainCollection @(
                    'calls.ps1:1:Alias:gci'
                    'calls.ps1:3:Positional:Join-Path'
                    'calls.ps1:4:Positional:Get-ChildItem'
                    'calls.ps1:6:Positional:Use-Mine'
                    'calls.ps1:8:Unresolved:no-such-native-tool'
                    'calls.ps1:12:Positional:Join-Path'
                    'calls.ps1:14:Positional:Use-Paren'
                    'calls.ps1:18:Positional:Use-Mine'
                )
            }

            It 'takes a value as named after its parameter name written shortened, as an alias, with a colon, or common' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                $named = @($script:Result.Calls | Where-Object { $_ -match '^calls\.ps1:(7|9|10|11|15|17):' })

                $named | Should-BeCollection -Count 0
            }

            It 'counts a Pester block given by position as PesterBlock, and a named one not at all' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                $found = @($script:Result.Calls | Where-Object { $_ -like 'blocks.Tests.ps1:*' })

                $found | Should-BeCollection -Count 3
                $found | Should-ContainCollection @(
                    'blocks.Tests.ps1:1:PesterBlock:Describe'
                    'blocks.Tests.ps1:2:PesterBlock:It'
                    'blocks.Tests.ps1:4:Positional:Use-Shared'
                )
            }

            It 'warns when two files define one function with different parameters' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                @($script:Result.Warnings) | Should-BeCollection -Count 1
                @($script:Result.Warnings)[0] |
                    Should-BeLikeString "*'Use-Shared' is defined with different parameters*"
            }

            It 'measures .github and leaves out .git, out, the stubs, and a nested worktree and clone' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                $found = @($script:Result.Calls |
                        Where-Object { $_ -notlike 'calls.ps1:*' -and $_ -notlike 'blocks.Tests.ps1:*' })

                $found | Should-BeCollection -Count 3 -Because ($found -join ', ')
                $found | Should-ContainCollection @(
                    ('.github{0}scripts{0}workflow.ps1:1:Alias:gci' -f [System.IO.Path]::DirectorySeparatorChar)
                    'module.psm1:1:Alias:gci'
                    'outline.ps1:1:Alias:gci'
                )
            }

            It 'leaves no module loaded in the session that ran it' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                $loaded = @($script:Result.Modules | Where-Object { $_ -in 'TestEnvironment', 'ActiveDirectory' })

                $loaded | Should-BeCollection -Count 0
            }

            It 'sums the calls by folder, kind and command' {
                if ($null -eq $script:Pwsh) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                    return
                }

                @($script:Result.SummaryType) | Should-BeCollection -Count 1
                @($script:Result.SummaryType)[0] | Should-Be 'TestEnvironment.Build.CommandStyleCount'
                $expected = @(
                    '(root):Positional:Join-Path:2'
                    '(root):Alias:gci:3'
                    '(root):PesterBlock:It:1'
                    '.github:Alias:gci:1'
                )
                $missing = @($expected | Where-Object { @($script:Result.Summary) -notcontains $_ })
                $missing | Should-BeCollection -Count 0 -Because ($script:Result.Summary -join ', ')
            }
        }

        Context 'A folder in a git repository' {

            BeforeAll {
                $repository = Join-Path -Path $TestDrive -ChildPath 'repository'
                & $script:WriteFixture $repository 'tracked.ps1' @('gci .')
                & $script:WriteFixture $repository 'untracked.ps1' @('gci .')

                $script:Result = $null
                if ($null -ne $script:Pwsh -and $null -ne $script:Git) {
                    $null = & $script:Git.Source -C $repository init --quiet 2>&1
                    $null = & $script:Git.Source -C $repository add -- tracked.ps1 2>&1
                    if ($LASTEXITCODE -ne 0) { throw "git add failed with exit code $LASTEXITCODE." }
                    $script:Result = & $script:InvokeMeasure $repository
                }
            }

            It 'measures the files git tracks and not the others' {
                if ($null -eq $script:Pwsh -or $null -eq $script:Git) {
                    Set-ItResult -Skipped -Because 'PowerShell 7 or git is not installed on this host'
                    return
                }

                @($script:Result.Calls) | Should-BeCollection -Count 1
                @($script:Result.Calls)[0] | Should-Be 'tracked.ps1:1:Alias:gci'
            }
        }
    }
}
