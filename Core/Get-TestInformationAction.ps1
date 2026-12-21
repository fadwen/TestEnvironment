function Get-TestInformationAction {
    <#
    .SYNOPSIS
        Gets the information action the module's calling command was given, or Continue.

    .DESCRIPTION
        The one place the module decides whether what it prints for a person is shown. It reads
        the call stack and returns the -InformationAction value of the nearest command of this
        module that was given one, as it was given. Without one it returns Continue, because
        the lines the module prints are meant to be seen by a person watching a run.

        A preference set outside the module, such as $InformationPreference in a script or
        -InformationAction on a function of the caller's own, does not reach the module's
        functions, so it is not read: the module's command has to be given -InformationAction.

        Write-TestInformation passes the answer to Write-Information. A command that cannot
        work when its lines are hidden, such as a device-code sign-in whose code a person has
        to type, asks it before it starts and refuses instead of waiting for nobody.

    .EXAMPLE
        Get-TestInformationAction

        DESCRIPTION: Returns the action the nearest module command up the stack was given.
        OUTPUT: An ActionPreference, Continue when no module command was given one.
        USE CASE: Deciding before a device-code sign-in whether its code can be seen.

    .INPUTS
        None.

    .OUTPUTS
        System.Management.Automation.ActionPreference.

    .NOTES
        ActionPreference.SilentlyContinue is 0, so a caller keeps the value it gets and compares
        it, and never tests it for truth.
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ActionPreference])]
    param()

    $action = [System.Management.Automation.ActionPreference]::Continue
    $module = $ExecutionContext.SessionState.Module
    # Frame 0 is this function. Its caller is read like any other frame, so a module function
    # given -InformationAction directly decides for itself.
    foreach ($frame in @(Get-PSCallStack | Select-Object -Skip 1)) {
        $invocation = $frame.InvocationInfo
        if ($null -eq $invocation -or $null -eq $invocation.MyCommand) {
            continue
        }
        if ($invocation.MyCommand.Module -ne $module) {
            continue
        }
        if ($invocation.BoundParameters.ContainsKey('InformationAction')) {
            $action = $invocation.BoundParameters['InformationAction']
            break
        }
    }

    $action
}
