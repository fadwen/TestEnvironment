function Invoke-TestResultCall {
    <#
    .SYNOPSIS
    Runs a call and keeps its result when the call ends on an error

    .DESCRIPTION
    Runs a script block and gives back the last object it wrote and the error it ended on, either of
    which can be $null.

    The result is taken from the pipeline and not assigned from the call. A command that writes its
    result and then one error for each object it could not make ends on the first of those errors
    under an error preference of Stop. An assignment never happens then, and the result is lost, with
    the generated passwords it may hold. Through the pipeline it has arrived before the error.

    The block runs under the error preference of the caller. Under Continue, the errors it writes
    without ending go to the caller as they are written and are not in Failure. The block reads the
    variables of its caller, except one that has a name this function uses: Call, written, failure or
    result.

    .PARAMETER Call
    The call to run. It is expected to write one result object; the last one written is returned.

    .EXAMPLE
    $seedCall = Invoke-TestResultCall -Call { New-TestEnvironment -PassThru }
    if ($null -ne $seedCall.Failure) { $passOn.Add($seedCall.Failure) }

    DESCRIPTION: Runs a step, and keeps its error until the caller has written its own result
    OUTPUT: An object with Result and Failure
    USE CASE: A command that runs other steps and passes their errors on at its end

    .INPUTS
    None.

    .OUTPUTS
    TestResultCall with Result and Failure, the last an ErrorRecord.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType('TestResultCall')]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Call
    )

    $written = [System.Collections.Generic.List[object]]::new()
    $failure = $null
    try {
        & $Call | ForEach-Object { $written.Add($_) }
    } catch {
        # Handed to the caller, which decides when it is reported.
        $failure = $_
    }

    $result = $null
    if ($written.Count -gt 0) { $result = $written[$written.Count - 1] }
    [PSCustomObject]@{
        PSTypeName = 'TestResultCall'
        Result = $result
        Failure = $failure
    }
}
