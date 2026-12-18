#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The measurement behind the STY-14 decision (#184). It is a build script for PowerShell 7.6
    that imports the module again with -Force, so it runs in a process of its own here, against a
    folder of files whose calls are known.
#>

BeforeAll {
    $script:RepositoryRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $script:ScriptPath = Join-Path -Path (Join-Path -Path $script:RepositoryRoot -ChildPath 'Build') -ChildPath 'Measure-CommandStyle.ps1'
    $script:Pwsh = Get-Command -Name pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
}

Describe 'Measure-CommandStyle' -Tag 'Unit', 'Build' {

    Context 'Core Functionality' {

        BeforeAll {
            $fixture = Join-Path -Path $TestDrive -ChildPath 'fixture'
            $null = New-Item -Path $fixture -ItemType Directory
            $lines = @(
                'gci -LiteralPath .'
                "Split-Path 'C:\a\b' -Leaf"
                "Join-Path 'a' 'b'"
                "Get-ChildItem -Recurse 'C:\x'"
                'function Use-Mine { param($First, $Second) }'
                'Use-Mine 1 2'
                'Use-Mine -First 1 -Second 2'
                'no-such-native-tool --flag'
            )
            [System.IO.File]::WriteAllLines((Join-Path -Path $fixture -ChildPath 'calls.ps1'), $lines)

            $script:Calls = @()
            if ($null -ne $script:Pwsh) {
                $command = "& '$($script:ScriptPath)' -Path '$fixture' -Detail | ConvertTo-Json -Compress -Depth 3"
                $json = & $script:Pwsh.Source -NoProfile -NonInteractive -Command $command
                if ($LASTEXITCODE -ne 0) { throw "The measurement failed with exit code $LASTEXITCODE." }
                # Windows PowerShell passes a JSON array on as one object; this unrolls it on both.
                $script:Calls = @($json | ConvertFrom-Json | ForEach-Object { $_ })
            }
        }

        It 'counts an alias, the calls past one leading positional argument, and the unresolved command' {
            if ($null -eq $script:Pwsh) {
                Set-ItResult -Skipped -Because 'PowerShell 7 is not installed on this host'
                return
            }

            $found = @($script:Calls | ForEach-Object { '{0}:{1}:{2}' -f $_.Line, $_.Kind, $_.Command })

            $found | Should-BeCollection -Count 5
            $found | Should-ContainCollection @(
                '1:Alias:gci'
                '3:Positional:Join-Path'
                '4:Positional:Get-ChildItem'
                '6:Positional:Use-Mine'
                '8:Unresolved:no-such-native-tool'
            )
        }
    }
}
