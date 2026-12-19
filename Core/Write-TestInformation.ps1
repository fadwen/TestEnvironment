function Write-TestInformation {
    <#
    .SYNOPSIS
        Writes a line for the person at the console to the information stream.

    .DESCRIPTION
        Every line this module prints for a person - the seed and teardown progress, the
        summaries, the reports and the bootstrap instructions - goes through this function,
        which writes it with Write-Information as a HostInformationMessage, so the colour a
        console shows travels with the text.

        Write-Information is silent by default, and these lines are meant to be seen by a person
        watching a run, while a caller running the module unattended must be able to silence
        them. So the line is shown unless a command of this module further up the call stack
        was given -InformationAction. The nearest such
        command decides, and its value is passed to Write-Information as it was given, because
        Windows PowerShell 5.1 refuses Ignore as a value of the preference variable a parameter
        would otherwise set.

        A preference set outside the module, such as $InformationPreference in a script or
        -InformationAction on a function of the caller's own, does not reach the module's
        functions, so it is not read: the module's command has to be given -InformationAction.

        Every line is written to the information stream whether it is shown or not, so
        -InformationVariable and 6>&1 capture it either way.

    .PARAMETER MessageData
        The line to write. Anything that is not a string is converted with the same rules as an
        expandable string, so an array is joined with spaces. Takes
        pipeline input, one line for each object, which is how a table rendered with Out-String
        reaches the console.

    .PARAMETER ForegroundColor
        The colour a console shows the line in. Without it the console's own colour is used.

    .EXAMPLE
        Write-TestInformation 'Users: 310 created' -ForegroundColor Green

        DESCRIPTION: Prints a line in green.
        OUTPUT: None; the line goes to the information stream.
        USE CASE: A seed step reporting what it did.

    .EXAMPLE
        $report.Users | Format-Table -AutoSize | Out-String | Write-TestInformation

        DESCRIPTION: Prints a rendered table.
        OUTPUT: None; the table goes to the information stream as one record.
        USE CASE: A report's console renderer.

    .INPUTS
        System.Object. The lines to write.

    .OUTPUTS
        None.

    .NOTES
        The call stack is read once for each line. The module prints a few hundred lines in a
        run, so the cost does not show.
    #>
    [CmdletBinding(PositionalBinding = $false)]
    [OutputType([void])]
    param(
        [Parameter(Position = 0, ValueFromPipeline = $true)]
        [AllowNull()]
        [AllowEmptyString()]
        [object]$MessageData = '',

        [Parameter()]
        [System.ConsoleColor]$ForegroundColor
    )

    begin {
        # Decided once for the whole pipeline: the call stack does not change between its items.
        # Frame 0 is this function. ActionPreference.SilentlyContinue is 0, so the choice is kept
        # as the value itself and never tested for truth.
        $action = [System.Management.Automation.ActionPreference]::Continue
        $module = $ExecutionContext.SessionState.Module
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
    }

    process {
        $message = [System.Management.Automation.HostInformationMessage]@{
            Message = "$MessageData"
            NoNewLine = $false
        }
        if ($PSBoundParameters.ContainsKey('ForegroundColor')) {
            $message.ForegroundColor = $ForegroundColor
        }

        Write-Information -MessageData $message -InformationAction $action
    }
}
