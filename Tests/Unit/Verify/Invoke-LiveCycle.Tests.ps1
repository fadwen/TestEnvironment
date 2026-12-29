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
    # The verification object is the module's own as well.
    $initializePath = 'Providers/Entra/Initialize.ps1', 'Providers/Okta/Initialize.ps1',
    'Core/New-TestEnvironmentVerification.ps1', 'Core/New-TestEnvironmentCheck.ps1' |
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
    $line = Get-Content -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'seed.txt')
    if (-not $Wait) {
        $line = $script:Found[[Math]::Min($script:Reads, $script:Found.Count - 1)]
        $script:Reads++
    }
    if ($line -eq 'error') { throw 'Graph answered 503' }
    $users, $groups, $locations = $line -split ' '
    $checks = @(
        New-TestEnvironmentCheck -Name 'Users' -Expected 'u1', 'u2' -Found @(1..9 | Select-Object -First $users)
        New-TestEnvironmentCheck -Name 'Groups' -Expected 'g1' -Found @(1..9 | Select-Object -First $groups)
        if ($locations -ne '-') {
            New-TestEnvironmentCheck -Name 'NamedLocations' -FoundCount $locations
        } else {
            New-TestEnvironmentCheck -Name 'NamedLocations' -Unread
        }
        New-TestEnvironmentCheck -Name 'User display names' -Compared $users
        if (-not $SkipMembership) { New-TestEnvironmentCheck -Name 'Group memberships' -Expected 'm' -Found 'm' }
    )
    if ($Wait) { foreach ($check in $checks) { if ($null -ne $check.Passed) { $check.Passed = $true } } }
    $resultArgs = @{ Provider = 'Stand-in'; Target = 'lab'; Check = $checks; Quiet = $true }
    New-TestEnvironmentVerification @resultArgs
}
'@
    $quoted = @($initializePath | ForEach-Object { "'{0}'" -f $_.Replace("'", "''") }) -join ', '
    $modulePath = Join-Path -Path $root -ChildPath 'TestEnvironment.psm1'
    Set-Content -LiteralPath $modulePath -Value $standIn.Replace('INITIALIZE', $quoted) -Encoding utf8
    $manifest = "@{ RootModule = 'TestEnvironment.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = '*' }"
    $manifestPath = Join-Path -Path $root -ChildPath 'TestEnvironment.psd1'
    Set-Content -LiteralPath $manifestPath -Value $manifest -Encoding utf8

    # Each text of Found is one read after the teardown: the users, groups and named locations in it, a
    # dash for locations that could not be read, or 'error' for a read that fails. The last one answers
    # every read after it. Seeded is what the verification of the seed has found, in the same form.
    $script:FoundPath = Join-Path -Path $root -ChildPath 'found.txt'
    $script:SeedPath = Join-Path -Path $root -ChildPath 'seed.txt'
    $script:InvokeCycle = {
        param([string]$Provider, [string[]]$Found, [string]$Seeded = '2 1 3')
        Set-Content -LiteralPath $script:FoundPath -Value $Found -Encoding ascii
        Set-Content -LiteralPath $script:SeedPath -Value $Seeded -Encoding ascii
        $shell = [powershell]::Create()
        try {
            $null = $shell.AddScript({
                    param($Path, $Provider)
                    $global:LASTEXITCODE = 0
                    $parts = @(& $Path -Provider $Provider -PassThru -Confirm:$false 3>&1 6>$null)
                    $isWarning = { $_ -is [System.Management.Automation.WarningRecord] }
                    $output = $parts | Where-Object { -not (& $isWarning) }
                    [PSCustomObject]@{
                        ExitCode = $LASTEXITCODE
                        Failures = @($output.Failures)
                        Unread = @($output.Unread)
                        Warnings = @($parts | Where-Object -FilterScript $isWarning | ForEach-Object { $_.Message })
                        # What the returned object says is left, as in the texts of Found.
                        Removed = if ($null -eq $output.Removed) { 'none' } else {
                            @(foreach ($name in 'Users', 'Groups', 'NamedLocations') {
                                    $check = $output.Removed.Checks | Where-Object { $_.Name -eq $name }
                                    if ($check.Kind -eq 'Unread') { '-' } else { $check.Found }
                                }) -join ' '
                        }
                        Slept = @(Get-Slept)
                        Kinds = if ($null -ne $output.Removed) { @($output.Removed.Checks.Kind) }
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
            $result = & $script:InvokeCycle 'Entra' @('9 3 1', '5 0 1', '0 0 0')

            $result.ExitCode | Should-Be 0
            $result.Removed | Should-Be '0 0 0'
            # The display names compared in the first read would stand beside users that are gone.
            @($result.Kinds) | Should-BeCollection @('Identity', 'Identity', 'Count')
            @($result.Failures) | Should-BeCollection -Count 0
            @($result.Slept) | Should-BeCollection @(10, 20)
        }

        It 'does not wait when the first read finds nothing' {
            $result = & $script:InvokeCycle 'Entra' @('0 0 0')

            $result.ExitCode | Should-Be 0
            @($result.Slept) | Should-BeCollection -Count 0
        }

        It 'does not count a type again that an earlier read has found empty, and returns it as empty' {
            $result = & $script:InvokeCycle 'Entra' @('0 3 0', '9 1 0', '9 0 0')

            $result.ExitCode | Should-Be 0
            $result.Removed | Should-Be '0 0 0'
            @($result.Slept) | Should-BeCollection @(10, 20)
        }

        It 'passes after <Case>, once a later read finds nothing' -ForEach @(
            @{ Case = 'a read that failed'; Seeded = '2 1 3'; Found = @('9 0 0', 'error', '0 0 0') }
            @{ Case = 'a first read that failed'; Seeded = '2 1 3'; Found = @('error', 'error', '0 0 0') }
            @{
                Case = 'a type that the first read was refused'; Seeded = '2 1 3'
                Found = @('0 0 -', '0 0 -', '0 0 0')
            }
            @{
                Case = 'a first read that failed, with nothing counted after the seed'
                Seeded = '2 1 -'; Found = @('error', 'error', '0 0 0')
            }
            @{
                Case = 'a type that could not be read after the seed'
                Seeded = '2 1 -'; Found = @('9 0 -', '1 0 -', '0 0 0')
            }
        ) {
            $result = & $script:InvokeCycle 'Entra' $Found $Seeded

            $result.ExitCode | Should-Be 0
            @($result.Failures) | Should-BeCollection -Count 0
            $result.Removed | Should-Be '0 0 0'
            @($result.Unread) | Should-BeCollection -Count 0
            @($result.Slept) | Should-BeCollection @(10, 20)
        }

        It 'names a type that could be read neither after the seed nor after the teardown, and waits for none' {
            $result = & $script:InvokeCycle 'Entra' @('0 0 -') '2 1 -'

            $result.ExitCode | Should-Be 0
            @($result.Failures) | Should-BeCollection -Count 0
            @($result.Unread) | Should-BeCollection @('NamedLocations')
            $result.Removed | Should-Be '0 0 -'
            @($result.Warnings) | Should-BeCollection -Count 1
            $result.Warnings[0] | Should-BeLikeString '*neither after the seed nor after*: NamedLocations.'
            @($result.Slept) | Should-BeCollection -Count 0
        }

        It 'fails for a type that only the read after the teardown gave, and that is still there' {
            $result = & $script:InvokeCycle 'Okta' @('0 0 2') '2 1 -'

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @('after teardown, NamedLocations: 2 still found')
            @($result.Unread) | Should-BeCollection -Count 0
        }
    }

    Context 'Error Handling' {

        It 'fails for a type that a later read was refused and the reads around it have found' {
            $result = & $script:InvokeCycle 'Entra' @('0 0 1', '0 0 -', '0 0 2')

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @('after teardown, NamedLocations: 2 still found')
            @($result.Slept) | Should-BeCollection @(10, 20, 30, 60)
        }

        It 'fails for a type that was found once and could not be read again' {
            $result = & $script:InvokeCycle 'Entra' @('0 0 1', '0 0 -')

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @('after teardown, NamedLocations: 1 still found')
            $result.Removed | Should-Be '0 0 1'
        }

        It 'fails on <Provider> for a type that only the seed''s verification could read' -ForEach @(
            @{ Provider = 'Entra' }
            @{ Provider = 'Okta' }
        ) {
            $result = & $script:InvokeCycle $Provider @('0 0 -')

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @('after teardown, NamedLocations: could not be read')
            $result.Removed | Should-Be '0 0 -'
        }

        It 'returns what it knows when the reads fail to the end: <Case>' -ForEach @(
            @{
                Case = 'after one that found something'; Provider = 'Entra'; Found = @('9 0 0', 'error')
                Removed = '9 0 0'; Finding = @('after teardown, Users: 9 still found')
            }
            @{ Case = 'all on Entra'; Provider = 'Entra'; Found = @('error'); Removed = 'none'; Finding = @() }
            @{ Case = 'the one on Okta'; Provider = 'Okta'; Found = @('error'); Removed = 'none'; Finding = @() }
        ) {
            $result = & $script:InvokeCycle $Provider $Found

            $result.ExitCode | Should-Be 1
            $last = 'after teardown, the last verification failed: Graph answered 503'
            @($result.Failures) | Should-BeCollection @($Finding + $last)
            $result.Removed | Should-Be $Removed
        }

        It 'fails for what every read of an Entra tenant has found, after two minutes at most' {
            $result = & $script:InvokeCycle 'Entra' @('9 3 1', '0 2 1')

            $result.ExitCode | Should-Be 1
            @($result.Failures) | Should-BeCollection @(
                'after teardown, Groups: 2 still found'
                'after teardown, NamedLocations: 1 still found'
            )
            $result.Removed | Should-Be '0 2 1'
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
