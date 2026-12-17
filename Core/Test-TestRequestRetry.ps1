function Test-TestRequestRetry {
    <#
    .SYNOPSIS
        Tells whether a failed web request is safe and worth sending again

    .DESCRIPTION
        The one place the REST providers decide this, so that a request that is lost on one of them
        is not handled another way on the next.

        A throttle (429) and a server error (5xx) are worth another attempt for every verb. A
        failure with no status at all is a connection that dropped or was never made. It is sent
        again only for a GET, which reads the same thing twice, and a DELETE, which answers 404 when
        the first one worked. A POST, PUT or PATCH whose reply was lost may have done its work, and
        a second one can create a second object.

        A redirect that Invoke-TestWebRequest refused has no status either, and asking again gets
        the same answer. Every other status is the service's answer to the request as it is.

        What only one service needs, such as waiting out replication on Graph, stays in that
        provider's request function, and so does the number of attempts.

    .PARAMETER ErrorRecord
        The error the request raised.

    .PARAMETER Method
        The HTTP method of the request.

    .PARAMETER StatusCode
        The HTTP status of the answer, or 0 when there was none.

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean. True when the request should be sent again.

    .EXAMPLE
        $request = @{ Method = 'GET'; Uri = 'https://lab.example.com/users' }
        try { Invoke-TestWebRequest @request } catch { Test-TestRequestRetry -ErrorRecord $_ -Method GET -StatusCode 0 }

        DESCRIPTION: Asks about a read whose connection dropped
        OUTPUT: True
        USE CASE: The retry loop of every provider's Invoke-<Provider>Request

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter(Mandatory = $true)]
        [string]$Method,

        [Parameter(Mandatory = $true)]
        [int]$StatusCode
    )

    if ($StatusCode -eq 429 -or $StatusCode -ge 500) { return $true }
    if ($StatusCode -ne 0) { return $false }
    if ($ErrorRecord.FullyQualifiedErrorId -like 'TestWebRequestRedirectRefused*') { return $false }
    $Method -in 'GET', 'DELETE'
}
