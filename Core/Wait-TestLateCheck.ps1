function Wait-TestLateCheck {
    <#
    .SYNOPSIS
        Verifies failed checks again, for a limited time, while a directory catches up

    .DESCRIPTION
        A directory with several copies can answer a read from one that does not have the last writes yet.
        A check that fails right after a repair is then not known to have failed. This verifies again after
        each of the given pauses until every named check has passed or the pauses are used up.

        Only the named checks are judged again. One that has passed stays passed, because a later answer can
        come from a copy that is further behind. One that still fails is reported as the last read found it.

        A verification that fails to run ends the waiting. Its error is in Failure, and what was known until
        then is the answer.

    .PARAMETER Verification
        The verification that was made right after the repair

    .PARAMETER CheckName
        The names of the failed checks to judge again

    .PARAMETER Delay
        The seconds to wait before each further verification

    .PARAMETER Call
        The script block that makes a further verification and returns it

    .INPUTS
        None.

    .OUTPUTS
        TestLateCheckResult with Verification and Failure, the last an ErrorRecord or $null.

    .EXAMPLE
        $verifyAgain = { Test-EntraEnvironment -Quiet }
        Wait-TestLateCheck -Verification $after -CheckName 'Groups' -Delay 10, 20 -Call $verifyAgain

        Judges the Groups check again after 10 seconds, and after 20 more when it still fails.
    #>
    [CmdletBinding()]
    [OutputType('TestLateCheckResult')]
    param(
        [Parameter(Mandatory)]
        [PSObject]$Verification,

        [Parameter(Mandatory)]
        [string[]]$CheckName,

        [Parameter(Mandatory)]
        [int[]]$Delay,

        [Parameter(Mandatory)]
        [scriptblock]$Call
    )

    $checks = @($Verification.Checks)
    $waiting = @($CheckName)
    $failure = $null
    foreach ($seconds in $Delay) {
        Write-Verbose "Verifying again in $seconds second(s): $($waiting -join ', ')"
        Start-Sleep -Seconds $seconds
        $verifyCall = Invoke-TestResultCall -Call $Call
        if ($null -ne $verifyCall.Failure -or $null -eq $verifyCall.Result) {
            $failure = $verifyCall.Failure
            break
        }

        $checks = @(foreach ($check in $checks) {
                $again = $null
                if ($waiting -contains $check.Name) {
                    $again = $verifyCall.Result.Checks | Where-Object { $_.Name -eq $check.Name } |
                        Select-Object -First 1
                }
                if ($null -ne $again) { $again } else { $check }
            })
        $waiting = @($checks | Where-Object { $waiting -contains $_.Name -and $_.Passed -eq $false } |
                ForEach-Object { $_.Name })
        if ($waiting.Count -eq 0) { break }
    }

    $verificationArgs = @{
        Provider = $Verification.Provider
        Target = $Verification.Target
        Check = $checks
        Quiet = $true
    }
    [PSCustomObject]@{
        PSTypeName = 'TestLateCheckResult'
        Verification = New-TestEnvironmentVerification @verificationArgs
        Failure = $failure
    }
}
