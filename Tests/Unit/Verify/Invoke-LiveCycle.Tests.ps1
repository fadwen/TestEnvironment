#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The cycle script reaches a real directory, so what is tested here is only how it judges a
    teardown. Entra goes on listing deleted objects for a while, and the script once failed a
    teardown that had worked because of it.

    The script imports the module beside its own folder. The copy under test therefore gets a small
    module of the same name beside it, whose verification answers from a list, and it runs in a
    runspace of its own, so that neither that module nor the script's exit reaches this session. That
    module has a Start-Sleep too, which only notes the seconds. No directory is reached.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $root = Join-Path -Path $TestDrive -ChildPath 'cycle'
    $verifyFolder = Join-Path -Path $root -ChildPath 'Verify'
    $null = New-Item -Path $verifyFolder -ItemType Directory -Force
    $sourceFolder = Join-Path -Path $moduleRoot -ChildPath 'Verify'
    $scriptPath = Join-Path -Path $sourceFolder -ChildPath 'Invoke-LiveCycle.ps1'
    Copy-Item -LiteralPath $scriptPath -Destination $verifyFolder
    $script:CyclePath = Join-Path -Path $verifyFolder -ChildPath 'Invoke-LiveCycle.ps1'

    # The real pauses, so that a provider that gets some is tested with them.
    $initializePath = 'Providers/Entra/Initialize.ps1', 'Providers/Okta/Initialize.ps1' |
        ForEach-Object { Join-Path -Path $moduleRoot -ChildPath $_ }
    $standIn = @'
foreach ($path in INITIALIZE) { . $path }
$script:Slept = [System.Collections.Generic.List[int]]::new()
$script:Reads = 0
$script:Found = @(Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'found.txt'))
function Connect-TestEnvironment { param($Provider) }
function New-TestEnvironment { }
function Remove-TestEnvironment { param([switch]$Force) }
function Start-Sleep { param([int]$Seconds) $script:Slept.Add($Seconds) }
function Get-Slept { $script:Slept }
function Test-TestEnvironment {
    param([switch]$Wait, [switch]$SkipMembership, [switch]$Quiet)
    if ($Wait) { return [PSCustomObject]@{ Passed = $true; Checks = @() } }
    $line = $script:Found[[Math]::Min($script:Reads, $script:Found.Count - 1)]
    $users, $groups, $locations = [int[]]($line -split ' ')
    $script:Reads++
    [PSCustomObject]@{
        Passed = $false
        Checks = @(
            [PSCustomObject]@{ Name = 'Users'; Kind = 'Identity'; Found = $users }
            [PSCustomObject]@{ Name = 'Groups'; Kind = 'Identity'; Found = $groups }
            [PSCustomObject]@{ Name = 'NamedLocations'; Kind = 'Count'; Found = $locations }
            [PSCustomObject]@{ Name = 'User display names'; Kind = 'Value'; Found = 9 }
        )
    }
}
'@
    $quoted = @($initializePath | ForEach-Object { "'{0}'" -f $_.Replace("'", "''") }) -join ', '
    $modulePath = Join-Path -Path $root -ChildPath 'TestEnvironment.psm1'
    Set-Content -LiteralPath $modulePath -Value $standIn.Replace('INITIALIZE', $quoted) -Encoding utf8
    $manifest = "@{ RootModule = 'TestEnvironment.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = '*' }"
    $manifestPath = Join-Path -Path $root -ChildPath 'TestEnvironment.psd1'
    Set-Content -LiteralPath $manifestPath -Value $manifest -Encoding utf8

    # Each text of Found is one read after the teardown: the users, groups and named locations in it.
    # The last one answers every read after it.
    $script:FoundPath = Join-Path -Path $root -ChildPath 'found.txt'
    $script:InvokeCycle = {
        param([string]$Provider, [string[]]$Found)
        Set-Content -LiteralPath $script:FoundPath -Value $Found -Encoding ascii
        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript({
                    param($Path, $Provider)
                    $global:LASTEXITCODE = 0
                    $output = & $Path -Provider $Provider -PassThru -Confirm:$false 3>$null 6>$null
                    [PSCustomObject]@{
                        ExitCode = $LASTEXITCODE
                        Failures = @($output.Failures)
                        Slept = @(Get-Slept)
                    }
                }).AddArgument($script:CyclePath).AddArgument($Provider)
            $answer = $shell.Invoke()
            # Not HadErrors, which is also true for a script that ends with another exit code than 0.
            if ($shell.Streams.Error.Count -gt 0) { throw "$($shell.Streams.Error[0])" }
            $answer[0]
        } finally {
            $shell.Dispose()
        }
    }
}

Describe 'Invoke-LiveCycle' -Tag 'Unit', 'Verify' {

    Context 'Core Functionality' {

        It 'reads an Entra tenant again until the deleted objects are no longer listed, and passes' {
            $result = & $script:InvokeCycle 'Entra' @('45 3 1', '12 0 1', '0 0 0')

            $result.ExitCode | Should-Be 0
            @($result.Failures) | Should-BeCollection -Count 0
            @($result.Slept) | Should-BeCollection @(10, 20)
        }

        It 'does not wait when the first read finds nothing' {
            $result = & $script:InvokeCycle 'Entra' @('0 0 0')

            $result.ExitCode | Should-Be 0
            @($result.Slept) | Should-BeCollection -Count 0
        }

        It 'does not count a type again that an earlier read has found empty' {
            $result = & $script:InvokeCycle 'Entra' @('0 3 0', '45 1 0', '45 0 0')

            $result.ExitCode | Should-Be 0
            @($result.Slept) | Should-BeCollection @(10, 20)
        }
    }

    Context 'Error Handling' {

        It 'fails for what every read of an Entra tenant has found, after two minutes at most' {
            $result = & $script:InvokeCycle 'Entra' @('45 3 1', '0 2 1')

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @(
                'after teardown, Groups: 2 still found'
                'after teardown, NamedLocations: 1 still found'
            )
            @($result.Slept) | Should-BeCollection @(10, 20, 30, 60)
        }

        It 'reads another provider once, and fails for what it finds' {
            $result = & $script:InvokeCycle 'Okta' @('1 0 0', '0 0 0')

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @('after teardown, Users: 1 still found')
            @($result.Slept) | Should-BeCollection -Count 0
        }
    }
}
