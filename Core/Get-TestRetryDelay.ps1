function Get-TestRetryDelay {
    <#
    .SYNOPSIS
        Gets the seconds to wait before a failed web request is sent again

    .DESCRIPTION
        The answer's Retry-After header in seconds when it has a usable one, and otherwise a wait
        that doubles with each attempt. Both are capped at a minute, so that a malformed header
        cannot park a run.

    .PARAMETER ErrorRecord
        The error the request raised, as Invoke-TestWebRequest raises it.

    .PARAMETER RetryAfter
        The Retry-After value itself, for an answer that is not an error record: a request inside a
        Graph batch reports its own headers in the batch's reply. Empty when it had none.

    .PARAMETER Attempt
        The number of attempts made so far.

    .INPUTS
        None.

    .OUTPUTS
        System.Int32. The seconds to wait, from 1 to 60.

    .EXAMPLE
        Start-Sleep -Seconds (Get-TestRetryDelay -ErrorRecord $_ -Attempt $attempt)

        DESCRIPTION: Waits before the next attempt
        OUTPUT: 2 after the first attempt, 4 after the second, or what the service asked for
        USE CASE: The retry loop of a provider's Invoke-<Provider>Request

    .EXAMPLE
        Get-TestRetryDelay -RetryAfter $innerRetryAfter -Attempt $attempt

        DESCRIPTION: The wait a throttled request inside a batch asked for
        OUTPUT: The seconds asked for, at most 60, or the doubling wait when none were
        USE CASE: Invoke-EntraBatch, between passes

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(DefaultParameterSetName = 'ErrorRecord')]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'ErrorRecord')]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter(Mandatory = $true, ParameterSetName = 'RetryAfter')]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$RetryAfter,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 100)]
        [int]$Attempt
    )

    $longest = 60
    $asked = $RetryAfter
    if ($PSCmdlet.ParameterSetName -eq 'ErrorRecord') {
        $response = $ErrorRecord.Exception.PSObject.Properties['Response']
        if ($null -ne $response -and $null -ne $response.Value) {
            $headers = $response.Value.PSObject.Properties['Headers']
            if ($null -ne $headers -and $null -ne $headers.Value) {
                $asked = [string](@($headers.Value['Retry-After'])[0])
            }
        }
    }

    $seconds = 0
    if ([int]::TryParse([string]$asked, [ref]$seconds) -and $seconds -gt 0) {
        return [Math]::Min($longest, $seconds)
    }

    [int][Math]::Min($longest, [Math]::Pow(2, $Attempt))
}
