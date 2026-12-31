<#
.SYNOPSIS
    Seeds, verifies, removes and re-verifies one live provider
.DESCRIPTION
    The full cycle against a real tenant, domain, org, instance, realm or environment, using only
    what the module exports: Connect-TestEnvironment with the parameters given, New-TestEnvironment,
    Test-TestEnvironment -Wait (which must pass), Remove-TestEnvironment -Force, and Test-TestEnvironment
    again, which must now find nothing the module owns. Any other outcome is a non-zero exit.

    Entra can go on listing an object for some minutes after it was deleted. For a provider whose repair
    map has a LateReadDelay, which is Entra alone, what is still found after the teardown is therefore
    looked for again after each of those pauses, until nothing is left, and only what no read has found
    empty is a failure. The session remembers what it has deleted, and the script makes it forget that first,
    so that the answer comes from the tenant. The other providers are read once.

    A type that was counted after the seed and in no read after the teardown is a failure as well, and so is
    a last read that ended in an error, because neither says that nothing is left. A type
    that could be read neither after the seed nor after the teardown is no failure, because a licence or a
    permission can be the reason. The summary names it, so that nobody takes the cycle for proof that nothing
    of it is left.

    An error of the seed, of either verification or of the teardown is a failure too, and the cycle goes on
    after it whatever the error preference of the session is: what the seed did make is removed, and the
    summary comes out. Only a connection that fails ends the script, because nothing was made then.

    This is a development tool, not part of the module: nothing under Verify/ ships. It exists so
    the claim "verified live" in the changelog is one command anybody with a lab can repeat, and
    so the unit suite, which reaches no directory, is not the only evidence that a provider works.

    The module is imported from the repository root beside this folder, so what runs is the
    working tree, not an installed copy.
.PARAMETER Provider
    The provider to cycle, as Connect-TestEnvironment names it
.PARAMETER ConnectParameter
    Everything Connect-TestEnvironment needs beyond -Provider, as a hashtable to splat
.PARAMETER SeedParameter
    Anything to pass to New-TestEnvironment, such as a step to skip. The verification compares with the
    whole of the data, so a cycle that skips a step fails when what the step makes is judged, as it is for
    the guests of Entra. ErrorAction is not passed on, because the errors of the seed are findings.
.PARAMETER SkipSeed
    Verify and tear down what is already there rather than seeding first
.PARAMETER SkipTeardown
    Seed and verify, then leave the estate in place
.PARAMETER PassThru
    Return the two verification results as well as writing the summary
.EXAMPLE
    $connect = @{ EnvironmentId = $environmentId; ClientId = $client; UseStoredSecret = $true }
    ./Verify/Invoke-LiveCycle.ps1 -Provider PingOne -ConnectParameter $connect

    Seeds the PingOne sandbox, verifies it, removes it, and verifies the removal.
.EXAMPLE
    ./Verify/Invoke-LiveCycle.ps1 -Provider AD -ConnectParameter @{} -SkipSeed

    Verifies and removes whatever is seeded in the connected domain.
.INPUTS
    None.

.OUTPUTS
    None, or with -PassThru a PSCustomObject with Provider, Seeded, Removed, Failures and Unread.
    Seeded is $null when the verification of the seed gave no result.
    Removed holds for each type the answer that decided, which can come from different reads after the
    teardown. It is $null when every one of them ended in an error. Unread names the types that could be
    read neither after the seed nor after the teardown.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Entra', 'AD', 'Okta', 'Authentik', 'FreeIPA', 'PingOne', 'OneLogin')]
    [string]$Provider,

    [Parameter()]
    [hashtable]$ConnectParameter = @{},

    [Parameter()]
    [hashtable]$SeedParameter = @{},

    [Parameter()]
    [switch]$SkipSeed,

    [Parameter()]
    [switch]$SkipTeardown,

    [Parameter()]
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$manifestPath = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'TestEnvironment.psd1'
$module = Import-Module -Name $manifestPath -Force -PassThru

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$step = { param($text) Write-Information ('[{0:mm\:ss}] {1}' -f $stopwatch.Elapsed, $text) -InformationAction Continue }

& $step "Connecting to $Provider"
Connect-TestEnvironment -Provider $Provider @ConnectParameter | Out-Null

$failures = [System.Collections.Generic.List[string]]::new()
# Gives what a call writes, and makes a failure of each of its errors. Each call is given Continue, because
# under a global Stop, as in a workflow step, the first error would end it, and this script with the seed left.
$run = {
    param([string]$Label, [scriptblock]$Call)
    try {
        & $Call 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                $failures.Add("${Label}: $($_.Exception.Message)")
            } else {
                $_
            }
        }
    } catch {
        $failures.Add("${Label}: $($_.Exception.Message)")
    }
}

if (-not $SkipSeed) {
    & $step 'Seeding'
    # PowerShell takes the alias and the start of the name for ErrorAction as well.
    $seedArguments = @{ ErrorAction = 'Continue' }
    foreach ($name in $SeedParameter.Keys) {
        if ($name -notmatch '^(ea|ErrorA(c(t(i(on?)?)?)?)?)$') { $seedArguments[$name] = $SeedParameter[$name] }
    }
    $null = & $run 'seeding' { New-TestEnvironment @seedArguments }
}

& $step 'Verifying the seed'
# Entra can take minutes to show what the seed has just written.
$countBefore = $failures.Count
$seeded = & $run 'verifying the seed' { Test-TestEnvironment -Wait -ErrorAction Continue }
if ($null -eq $seeded -and $failures.Count -eq $countBefore) {
    $failures.Add('verifying the seed: it gave no result')
}
if ($null -ne $seeded -and -not $seeded.Passed) {
    foreach ($check in @($seeded.Checks | Where-Object { $_.Passed -eq $false })) {
        $failures.Add(('after seeding, {0}: {1} missing, {2} unexpected' -f $check.Name, @($check.Missing).Count, @($check.Unexpected).Count))
    }
}

$removed = $null
$unread = @()
if (-not $SkipTeardown) {
    if ($PSCmdlet.ShouldProcess($Provider, 'Remove the seeded environment')) {
        & $step 'Tearing down'
        $null = & $run 'tearing down' { Remove-TestEnvironment -Force -ErrorAction Continue }

        & $step 'Verifying the teardown'
        # An Entra session remembers what it has deleted and does not count that. The answer here has to come
        # from the tenant, so what the teardown has noted is forgotten.
        & $module { param($name) if ($name -eq 'Entra') { $script:EntraDeletedObject.Clear() } } $Provider

        # The answer that counts for each check, by its name. After teardown every identity check must find
        # nothing. The observational counts must be zero too: a leftover named location or role eligibility
        # is a leftover. A type that could not be read is open as well, unless it could not be read after the
        # seed either: then waiting is not what it needs. The checks of values say nothing about what is
        # left, so they are not kept.
        $answers = [ordered]@{}
        $neverRead = @(if ($null -ne $seeded) {
                $seeded.Checks | Where-Object { $_.Kind -eq 'Unread' } | ForEach-Object { $_.Name }
            })
        $getOpen = {
            foreach ($check in $answers.Values) {
                if ($check.Kind -eq 'Unread') {
                    if ($neverRead -notcontains $check.Name) { $check.Name }
                } elseif ($check.Found -gt 0) {
                    $check.Name
                }
            }
        }

        # A listing can come from a copy of the directory that does not have the deletions yet, and a
        # later one from a copy that is further behind. So a type that was once found empty stays so.
        $pauses = @(& $module {
                param($name)
                $map = Get-Variable -Name "${name}RepairStep" -Scope Script -ValueOnly
                if ($map.ContainsKey('LateReadDelay')) { $map.LateReadDelay }
            } $Provider)
        $latest = $null
        $readError = $null
        foreach ($seconds in @(0) + $pauses) {
            $open = @(& $getOpen)
            if ($seconds -gt 0) {
                if ($open.Count -eq 0 -and $null -eq $readError) { break }
                $reasons = @(
                    if ($null -ne $readError) { "the last read failed ($readError)" }
                    foreach ($name in $open) {
                        if ($answers[$name].Kind -eq 'Unread') {
                            "$name not read"
                        } else {
                            '{0} {1} still listed' -f $answers[$name].Found, $name
                        }
                    }
                )
                & $step "Reading again in $seconds seconds: $($reasons -join ', ')"
                Start-Sleep -Seconds $seconds
            }

            # A read that fails says nothing about what is left. The lag can be its cause, so the next one
            # is made all the same, and what the earlier ones have found stands.
            try {
                $answer = Test-TestEnvironment -SkipMembership -Quiet -ErrorAction Stop
                if ($null -eq $answer) { throw 'it gave no result' }
                $latest = $answer
                $readError = $null
            } catch {
                $readError = $_.Exception.Message
                continue
            }
            foreach ($check in $latest.Checks) {
                if ($check.Kind -eq 'Value') { continue }
                # What was not read never takes the place of an answer, and any answer takes the place of it.
                $isKnown = $answers.Contains($check.Name)
                $isBetter = $isKnown -and $check.Kind -ne 'Unread' -and
                ($open -contains $check.Name -or $answers[$check.Name].Kind -eq 'Unread')
                if (-not $isKnown -or $isBetter) { $answers[$check.Name] = $check }
            }
        }

        foreach ($name in @(& $getOpen)) {
            if ($answers[$name].Kind -eq 'Unread') {
                $failures.Add("after teardown, ${name}: could not be read")
            } else {
                $failures.Add(('after teardown, {0}: {1} still found' -f $name, $answers[$name].Found))
            }
        }
        $unread = @($answers.Values | Where-Object { $_.Kind -eq 'Unread' -and $neverRead -contains $_.Name } |
                ForEach-Object { $_.Name })
        if ($null -ne $readError) {
            $failures.Add("after teardown, the last verification failed: $readError")
        }
        if ($null -ne $latest) {
            # The verdict above and the object returned come from the same answers.
            $removed = & $module {
                param($verification, $check)
                $resultArgs = @{ Provider = $verification.Provider; Target = $verification.Target }
                New-TestEnvironmentVerification @resultArgs -Check $check -Quiet
            } $latest @($answers.Values)
        }
    }
}

& $step 'Done'
if ($unread.Count -gt 0) {
    Write-Warning ("Could be read neither after the seed nor after the teardown, so this cycle does not say " +
        "whether anything of it is left: $($unread -join ', ').")
}
if ($failures.Count -eq 0) {
    Write-Information "$Provider cycle verified." -InformationAction Continue
} else {
    foreach ($failure in $failures) { Write-Warning $failure }
    Write-Warning "$Provider cycle NOT verified: $($failures.Count) finding(s)."
}

if ($PassThru) {
    [PSCustomObject]@{
        Provider = $Provider
        Seeded = $seeded
        Removed = $removed
        Failures = $failures.ToArray()
        Unread = $unread
    }
}

if ($failures.Count -gt 0) { exit 1 }
