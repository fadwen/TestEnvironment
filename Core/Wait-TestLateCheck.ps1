function Wait-TestLateCheck {
    <#
    .SYNOPSIS
        Verifies failed checks again, for a limited time, while a directory catches up

    .DESCRIPTION
        A directory with several copies can answer a read from one that does not have the last writes yet.
        A check that fails right after a seed or a repair is then not known to have failed. This verifies
        again after each of the given pauses until no failed check is left that time can change, which
        Test-TestLateCheck decides, or the pauses are used up.

        A later answer can come from a copy that is further behind. So one that judged less than an earlier
        one is not used, and a check that has passed stays passed. The exception is an answer that judged
        more: some checks look at the objects that exist, and one that passed before a late object was there
        says nothing about that object. A check that still fails is reported as the last answer found it. One
        that could not be read never takes the place of an answer, and any answer takes the place of it.

        A verification that fails to run ends the waiting. Its error is in Failure, and what was known until
        then is the answer.

    .PARAMETER Verification
        The verification that was made right after the seed or the repair

    .PARAMETER SettledCheck
        The names of the checks that waiting cannot change, for Test-TestLateCheck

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
        Wait-TestLateCheck -Verification $after -SettledCheck 'Guests' -Delay 10, 20 -Call $verifyAgain

        Verifies again after 10 seconds, and after 20 more when a check other than Guests still lacks
        something.
    #>
    [CmdletBinding()]
    [OutputType('TestLateCheckResult')]
    param(
        [Parameter(Mandatory)]
        [PSObject]$Verification,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SettledCheck = @(),

        [Parameter(Mandatory)]
        [int[]]$Delay,

        [Parameter(Mandatory)]
        [scriptblock]$Call
    )

    $checks = @($Verification.Checks)
    $failure = $null
    foreach ($seconds in $Delay) {
        $waiting = @($checks | Where-Object { Test-TestLateCheck -Check $_ -SettledCheck $SettledCheck } |
                ForEach-Object { $_.Name })
        if ($waiting.Count -eq 0) { break }
        Write-Verbose "Verifying again in $seconds second(s): $($waiting -join ', ')"
        Start-Sleep -Seconds $seconds
        $verifyCall = Invoke-TestResultCall -Call $Call
        if ($null -ne $verifyCall.Failure -or $null -eq $verifyCall.Result) {
            $failure = $verifyCall.Failure
            break
        }

        $checks = @(foreach ($check in $checks) {
                $again = $verifyCall.Result.Checks | Where-Object { $_.Name -eq $check.Name } |
                    Select-Object -First 1
                $isUsed = $false
                if ($null -ne $again) {
                    $isWaitedFor = $again.Expected -eq $check.Expected -and $waiting -contains $check.Name
                    # One that could not be read expects $null, which is neither more nor the same.
                    $isUsed = $isWaitedFor -or $check.Kind -eq 'Unread' -or $again.Expected -gt $check.Expected
                }
                if ($isUsed) { $again } else { $check }
            })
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
