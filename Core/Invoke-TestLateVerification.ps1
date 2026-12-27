function Invoke-TestLateVerification {
    <#
    .SYNOPSIS
        Verifies a provider again while its directory can still be behind

    .DESCRIPTION
        A provider whose directory can answer from a copy that does not have the last writes yet says so in
        its repair map, with the pauses that are worth waiting: LateReadDelay. For such a provider this reads
        the checks again that time can still change, through Wait-TestLateCheck. The memberships cost the most
        to read, so they are read again only when a check of them is what fails, or one that MembershipOf in
        the map names: the memberships of an object that appears late have not been judged. A verification
        made with -SkipMembership has no check of memberships, so its later reads leave them out as well.

        For any other provider, and when no failed check is one that time can change, the given verification
        is the answer, and nothing is read.

    .PARAMETER Command
        The command that verifies the provider, for example Test-EntraEnvironment

    .PARAMETER Map
        The provider's repair map, as its Initialize.ps1 declares it

    .PARAMETER Verification
        The verification that was just made

    .PARAMETER SettledCheck
        The names of the checks that waiting cannot change, because a step has reported that it could not
        write what they look for. A check that no step owns is always one of them.

    .PARAMETER Quiet
        Do not say on the console that it waits

    .INPUTS
        None.

    .OUTPUTS
        TestLateCheckResult with Verification and Failure, the last an ErrorRecord or $null.

    .EXAMPLE
        $lateArgs = @{ Command = 'Test-EntraEnvironment'; Map = $script:EntraRepairStep; Verification = $first }
        (Invoke-TestLateVerification @lateArgs).Verification.Passed

        Gives the verdict on a tenant that was seeded a moment ago.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Command',
        Justification = 'Used inside the Call scriptblock, which the analyzer does not follow.')]
    [CmdletBinding()]
    [OutputType('TestLateCheckResult')]
    param(
        [Parameter(Mandatory)]
        [string]$Command,

        [Parameter(Mandatory)]
        [hashtable]$Map,

        [Parameter(Mandatory)]
        [PSObject]$Verification,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SettledCheck = @(),

        [Parameter()]
        [switch]$Quiet
    )

    $late = @()
    if ($Map.ContainsKey('LateReadDelay')) {
        $unowned = @($Verification.Checks | ForEach-Object { $_.Name } |
                Where-Object { -not $Map.Step.ContainsKey($_) })
        $settled = @($SettledCheck) + $unowned
        $late = @($Verification.Checks | Where-Object { Test-TestLateCheck -Check $_ -SettledCheck $settled } |
                ForEach-Object { $_.Name })
    }
    if ($late.Count -eq 0) {
        return [PSCustomObject]@{
            PSTypeName = 'TestLateCheckResult'
            Verification = $Verification
            Failure = $null
        }
    }

    if (-not $Quiet) {
        $seconds = ($Map.LateReadDelay | Measure-Object -Sum).Sum
        $line = ('Still failing: {0}. {1} can answer from a copy that does not have the last writes yet, so ' +
            'this is read again for up to {2} seconds.') -f ($late -join ', '), $Verification.Provider, $seconds
        Write-TestMessage -Message $line -Type Info
    }
    $membershipOf = if ($Map.ContainsKey('MembershipOf')) { $Map.MembershipOf } else { @{} }
    $judged = @($Verification.Checks | ForEach-Object { $_.Name })
    $lateMembership = @($Map.MembershipCheck | Where-Object {
            $judged -contains $_ -and ($late -contains $_ -or $late -contains $membershipOf[$_])
        })
    $verifyArgs = @{
        Quiet = $true
        SkipMembership = $lateMembership.Count -eq 0
        ErrorAction = 'Stop'
    }
    $waitArgs = @{
        Verification = $Verification
        SettledCheck = $settled
        Delay = $Map.LateReadDelay
        Call = { & $Command @verifyArgs }
    }
    Wait-TestLateCheck @waitArgs
}
