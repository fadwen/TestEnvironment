function Test-TestEnvironment {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Verifies that what is seeded through the active provider matches the seed data
    #>

    [CmdletBinding()]
    [OutputType('TestEnvironmentVerification')]
    param(
        [Parameter()]
        [switch]$Wait
    )

    dynamicparam {
        return Get-TestProviderParameter -CommandName ('Test-{0}Environment' -f $script:ActiveProvider)
    }

    begin {
        if (-not $script:ActiveProvider) {
            Write-Error 'Not connected. Run Connect-TestEnvironment -Provider <name> first.' -ErrorAction Stop
            return
        }
    }

    process {
        $target = 'Test-{0}Environment' -f $script:ActiveProvider
        if (-not (Get-Command -Name $target -ErrorAction SilentlyContinue)) {
            Write-Error "The $($script:ActiveProvider) provider does not implement $target." -ErrorAction Stop
            return
        }

        $arguments = @{} + $PSBoundParameters
        $arguments.Remove('Wait')
        if (-not $Wait) {
            # The try is what stops a read that is refused. Without one up the stack, a caller who passes
            # -ErrorAction SilentlyContinue has the provider command go on past it, as if nothing was there.
            try {
                $verification = & $target @arguments
            } catch {
                $PSCmdlet.ThrowTerminatingError($_)
            }
            if ($null -ne $verification) { $verification }
            return
        }

        # The verdict is printed once, for the last answer, so every read is a quiet one.
        $isQuiet = $arguments.ContainsKey('Quiet') -and $arguments['Quiet']
        $arguments['Quiet'] = $true
        try {
            $verification = & $target @arguments
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        if ($null -eq $verification) { return }

        $map = Get-Variable -Name "$($script:ActiveProvider)RepairStep" -Scope Script -ValueOnly
        $lateArgs = @{
            Command = $target
            Map = $map
            Verification = $verification
            Quiet = $isQuiet
        }
        $late = Invoke-TestLateVerification @lateArgs
        $resultArgs = @{
            Provider = $late.Verification.Provider
            Target = $late.Verification.Target
            Check = $late.Verification.Checks
            Quiet = $isQuiet
        }
        New-TestEnvironmentVerification @resultArgs

        # After the result, so that a caller who asked to stop has what was known until the read failed.
        if ($null -ne $late.Failure) { $PSCmdlet.WriteError($late.Failure) }
    }
}
