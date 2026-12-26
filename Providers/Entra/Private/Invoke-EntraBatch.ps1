function Invoke-EntraBatch {
    <#
    .SYNOPSIS
        Sends many Graph requests through the $batch endpoint, in chunks of twenty

    .DESCRIPTION
        Seeding means creating roughly 500 objects and wiring several
        thousand references between them. One HTTP request each would take the better part of
        an hour and burn the tenant's request quota for no reason.

        Graph's $batch endpoint takes up to twenty requests per call - verified against a live
        tenant, where a twenty-first is refused with "Number of requests inside batch exceed
        the limit" - so this chunks whatever it is given and reports per-request outcomes.

        These things about $batch are worth knowing because none of them behaves like a normal
        call:

        - The outer call returns 200 even when every request inside it failed. The real status
          is per response, so a caller that checks only the outer result sees success while
          nothing was created.
        - Responses come back in an arbitrary order. They are correlated by the id sent with
          each request, never by position, and this function returns them keyed by the caller's
          own reference rather than by index.
        - Throttling appears per response as a 429, not as a failure of the batch. Those
          individual requests are retried in a fresh batch rather than the whole chunk being
          resent, so a single throttled request does not duplicate the nineteen that succeeded.
          The pass before they go again waits at least as long as the longest Retry-After those
          responses carry, so a pass is not spent before Graph will take the requests again.
        - A batch call that ended in a server error or a dropped connection may have run. A
          DELETE in it, or one whose own response was a server error, may already have worked,
          and its repeat is then answered 404. That 404 is taken as done once the attempts are
          spent, as Invoke-EntraRequest does for a single DELETE: under -RetryOnNotFound the
          attempts first give a replica that has not caught up its time.
        - A failure of the batch call itself is judged by the rule Test-TestRequestRetry holds
          for a single request. A 429 or a server error sends every request in it again. A
          refusal such as a 400 or a 403 sends nothing again: each request ends with the batch
          call's own error and status. After a connection that dropped, the requests that are
          safe to send twice go again: a GET or a DELETE, a PATCH or a PUT, which set fixed
          values, and a POST to a $ref, whose repeat Graph answers as already there. Any other
          POST creates an object, and Graph lets two groups, devices, applications or units
          share a name, so it is reported as a failure whose Error says it may have been done,
          and why no answer came, rather than sent twice.
        - Graph's answer can leave a request out. The batch ran, so that request is treated like
          one of a batch whose connection dropped.

        Failures are reported rather than thrown. At this volume an individual failure is
        expected - a name collision, a licence refused for a user with no usage location - and
        abandoning the run over one of them leaves a half-seeded tenant that is harder to clean
        up than a complete one.

    .PARAMETER Request
        The requests to send. Each needs Reference (the caller's own key, returned with the
        result), Method, and Url relative to the API version; Body is optional.

    .PARAMETER ApiVersion
        v1.0 or beta

    .PARAMETER Activity
        Progress bar title

    .PARAMETER ShowProgress
        Draws a progress bar, since a few thousand requests is not instant

    .PARAMETER RetryOnNotFound
        Treat a 404 on an individual response as retryable. Needed whenever the batch
        references objects created moments earlier: the reference is rejected until the object
        is addressable on the replica handling it, and without this the first pass places only
        a fraction of them and reports the rest as failures.

    .PARAMETER MaxRetry
        Passes made over the requests: each pass sends again, in a fresh batch, those whose own
        response was throttled, a server error, or a failure -RetryOnNotFound or
        -RetryOnErrorMatch names as retryable, and those of a batch call that ended in a server
        error or a dropped connection. A batch call that Graph throttled is sent again inside
        Invoke-EntraRequest, after the wait Graph asks for, and does not use a pass. The function
        waits between passes only: what still fails after the last one is reported at once.

    .PARAMETER Connection
        Connection to use instead of the module's active one

    .PARAMETER RetryOnErrorMatch
        Treat an individual 4xx response whose error text matches this regular expression as
        retryable, as Invoke-EntraRequest does for a single request: Graph reports some
        replication failures as 400 or 403, which the status code alone cannot tell from a
        malformed request or a real refusal.

    .INPUTS
        None.

    .OUTPUTS
        EntraBatchResult[], one per request, carrying Reference, Success, Status, Body and
        Error. A request that still failed after the last pass carries the status, body and error
        of its last answer, and its Error says how many passes it had.

    .EXAMPLE
        $requests = foreach ($u in $users) {
                [PSCustomObject]@{ Reference = $u.Key; Method = 'POST'; Url = '/users'; Body = $u.Body }
            }
        $results = Invoke-EntraBatch -Request $requests -ShowProgress

        DESCRIPTION: Creates every user in chunks of twenty
        OUTPUT: One result per user, correlated by its seed key
        USE CASE: Every bulk create and reference this module makes

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('EntraBatchResult')]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Request,

        [Parameter()]
        [ValidateSet('v1.0', 'beta')]
        [string]$ApiVersion = 'v1.0',

        [Parameter()]
        [string]$Activity = 'Sending Graph batch',

        [Parameter()]
        [switch]$ShowProgress,

        [Parameter()]
        [switch]$RetryOnNotFound,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$RetryOnErrorMatch,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaxRetry = 5,

        [Parameter()]
        [hashtable]$Connection
    )

    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-EntraConnection }
    if (-not $Request -or $Request.Count -eq 0) { return @() }

    # Graph's own cap, verified live. Not configurable, because exceeding it is a hard error
    # rather than something to negotiate.
    $batchLimit = 20

    $results = [System.Collections.Generic.List[object]]::new()
    # Each request travels in an envelope of its own, which remembers whether it may already
    # have run and what its last answer was: the caller's objects are not this function's to mark.
    $pending = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Request) {
        $pending.Add(@{ Request = $item; MayHaveRun = $false; Status = 0; Body = $null; Error = $null })
    }

    $attempt = 0
    $total = $pending.Count

    # Decides what becomes of a request that got no answer of its own, because the batch call
    # failed or because Graph's answer left the request out. It goes again when the caller's rule
    # says so, or when it may have run and gives the same result twice. A creation that may have
    # run is reported instead. Both lists it adds to are changed in place, so a child scope can.
    $settleUnanswered = {
        param($Envelope, [bool]$SendAgain, [bool]$MayHaveRun, [int]$Status, [string]$Reason)

        # The rule for a single request cannot tell a write that creates from one that sets a
        # value; the batch can, from the method and the address.
        $method = "$($Envelope.Request.Method)"
        $isReference = $method -eq 'POST' -and "$($Envelope.Request.Url)".EndsWith('/$ref')
        $repeatable = $method -in 'GET', 'DELETE', 'PATCH', 'PUT' -or $isReference

        if ($SendAgain -or ($MayHaveRun -and $repeatable)) {
            if ($MayHaveRun) { $Envelope.MayHaveRun = $true }
            $Envelope.Status = $Status
            $Envelope.Body = $null
            $Envelope.Error = $Reason
            $retryable.Add($Envelope)
            return
        }

        $errorText = $Reason
        if ($MayHaveRun) {
            $errorText = ("No answer came for this $method, so it may have created its object. It was not " +
                "sent again, so that the object is not created twice. $Reason")
        }
        $results.Add([PSCustomObject]@{
                PSTypeName = 'EntraBatchResult'
                Reference = $Envelope.Request.Reference
                Success = $false
                Status = $Status
                Body = $null
                Error = $errorText
            })
    }

    while ($pending.Count -gt 0 -and $attempt -lt $MaxRetry) {
        $attempt++
        $retryable = [System.Collections.Generic.List[object]]::new()
        # The longest wait a throttled request of this pass asked for, in seconds.
        $askedWait = 0

        for ($offset = 0; $offset -lt $pending.Count; $offset += $batchLimit) {
            $envelopes = @($pending[$offset..([Math]::Min($offset + $batchLimit - 1, $pending.Count - 1))])
            $chunk = @($envelopes | ForEach-Object { $_.Request })

            # The id is the chunk position, not the caller's reference: Graph requires ids
            # unique within the batch and says nothing about their format, and a caller's key
            # could be anything. The mapping back is held here.
            $byId = @{}
            $requests = @(for ($i = 0; $i -lt $chunk.Count; $i++) {
                    $id = [string]$i
                    $byId[$id] = $envelopes[$i]

                    $entry = [ordered]@{
                        id = $id
                        method = $chunk[$i].Method
                        url = $chunk[$i].Url
                    }
                    # Headers are per inner request, not per batch. A $count segment needs its
                    # own ConsistencyLevel, and a body needs its own Content-Type - the outer
                    # call's headers do not reach either.
                    $headers = @{}
                    if ($chunk[$i].PSObject.Properties['Headers'] -and $chunk[$i].Headers) {
                        foreach ($key in $chunk[$i].Headers.Keys) { $headers[$key] = $chunk[$i].Headers[$key] }
                    }
                    if ($null -ne $chunk[$i].Body) {
                        $entry.body = $chunk[$i].Body
                        # Required on any batched request carrying a body. Without it Graph
                        # rejects the inner request rather than the batch, so the failure looks
                        # like a bad payload.
                        $headers['Content-Type'] = 'application/json'
                    }
                    if ($headers.Count -gt 0) { $entry.headers = $headers }
                    $entry
                })

            $response = $null
            try {
                # A batch call that may have run is not sent again inside Invoke-EntraRequest, where
                # this function could not see it repeated; the passes below decide what goes again.
                # One refused before it ran, a 429 above all, is sent again there, after the wait
                # Graph asked for, and costs no pass.
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/$batch'
                    ApiVersion = $ApiVersion
                    Connection = $activeConnection
                    Body = @{ requests = $requests }
                    NoRepeatIfMayHaveRun = $true
                }
                $response = Invoke-EntraRequest @requestArgs
            } catch {
                # A 429 or any other refusal means the batch did not run. A server error or a
                # dropped connection may have come after it ran, so its requests may have done
                # their work.
                $batchMayHaveRun = $_.Exception.Data.Contains('EntraMayHaveRun') -and $_.Exception.Data['EntraMayHaveRun']
                $batchStatus = 0
                if ($_.Exception.Data.Contains('EntraStatusCode')) { $batchStatus = [int]$_.Exception.Data['EntraStatusCode'] }
                Write-Verbose "Batch call failed: $($_.Exception.Message)"
                $batchError = $_.Exception.Message
                foreach ($envelope in $envelopes) {
                    $retryArgs = @{
                        ErrorRecord = $_
                        Method = "$($envelope.Request.Method)"
                        StatusCode = $batchStatus
                    }
                    $settleArgs = @{
                        Envelope = $envelope
                        SendAgain = Test-TestRequestRetry @retryArgs
                        MayHaveRun = $batchMayHaveRun
                        Status = $batchStatus
                        Reason = $batchError
                    }
                    & $settleUnanswered @settleArgs
                }
                continue
            }

            $answers = @()
            if ($null -ne $response -and $response.PSObject.Properties['responses']) {
                $answers = @($response.responses | Where-Object { $null -ne $_ })
            }
            foreach ($item in $answers) {
                $envelope = $byId[[string]$item.id]
                if (-not $envelope) {
                    Write-Warning "Batch returned a response with id '$($item.id)', which was not sent. Ignoring it."
                    continue
                }
                # What is left here after the loop got no response.
                $byId.Remove([string]$item.id)
                $original = $envelope.Request

                $status = [int]$item.status

                $errorText = $null
                if ($status -lt 200 -or $status -ge 300) {
                    $errorText = if ($item.body -and $item.body.error) {
                        '{0}: {1}' -f $item.body.error.code, $item.body.error.message
                    } else { "HTTP $status" }
                }

                # Throttled or transiently failed: retried individually in a later batch, so
                # the requests that succeeded alongside it are not sent twice. A 404 counts
                # only where the caller says so - for a reference to a just-created object it
                # means the replica has not caught up, and without the retry a first pass
                # places roughly a quarter of them and reports the rest as failures.
                #
                # Some replication failures arrive as a 400 or a 403 whose only signal is the
                # message: a just-created directory extension reports itself "not available" with
                # a 400, and a service principal whose backing application has not replicated is
                # refused with a 403. The caller can name that text as retryable too.
                $isClientError = $status -ge 400 -and $status -lt 500
                $matchesRetryText = ($RetryOnErrorMatch -and $errorText -and $isClientError -and
                    $errorText -match $RetryOnErrorMatch)
                $retryThis = ($status -eq 429 -or $status -ge 500 -or
                    ($RetryOnNotFound -and $status -eq 404) -or $matchesRetryText)

                # A DELETE that may already have run is answered 404 when it is repeated: the
                # first one deleted the object.
                $repeatedDelete = ($envelope.MayHaveRun -and $status -eq 404 -and "$($original.Method)" -eq 'DELETE')
                $lastPass = $attempt -ge $MaxRetry
                if ($repeatedDelete -and ($lastPass -or -not $RetryOnNotFound)) {
                    $retryThis = $false
                }

                if ($retryThis) {
                    if ($status -eq 429) {
                        # A request inside a batch is throttled on its own, and its answer carries
                        # Graph's Retry-After in its own headers, whose name is matched in any case.
                        $retryAfter = $null
                        if ($item.PSObject.Properties['headers'] -and $item.headers) {
                            foreach ($header in $item.headers.PSObject.Properties) {
                                if ($header.Name -eq 'Retry-After') { $retryAfter = [string]$header.Value }
                            }
                        }
                        if ($retryAfter) {
                            $innerWait = Get-TestRetryDelay -RetryAfter $retryAfter -Attempt $attempt
                            $askedWait = [Math]::Max($askedWait, $innerWait)
                        }
                    }
                    if ($status -ge 500) { $envelope.MayHaveRun = $true }
                    $envelope.Status = $status
                    $envelope.Body = $item.body
                    # An answer without an error of its own is already described by its status.
                    $envelope.Error = $errorText
                    if ($errorText -ne "HTTP $status") { $envelope.Error = "HTTP $status, $errorText" }
                    $retryable.Add($envelope)
                    continue
                }

                $succeeded = ($status -ge 200 -and $status -lt 300) -or $repeatedDelete
                if ($repeatedDelete) {
                    $errorText = $null
                    Write-Verbose "$($original.Url) answered 404 to a repeated DELETE, so the object is gone"
                }

                $results.Add([PSCustomObject]@{
                        PSTypeName = 'EntraBatchResult'
                        Reference = $original.Reference
                        Success = $succeeded
                        Status = $status
                        Body = $item.body
                        Error = $errorText
                    })
            }

            # The batch ran, so a request that its answer leaves out is in the position of one whose
            # reply was lost.
            for ($i = 0; $i -lt $envelopes.Count; $i++) {
                if (-not $byId.ContainsKey([string]$i)) { continue }
                $settleArgs = @{
                    Envelope = $envelopes[$i]
                    SendAgain = $false
                    MayHaveRun = $true
                    Status = 0
                    Reason = "Graph's answer to the batch held no response for this request."
                }
                & $settleUnanswered @settleArgs
            }

            if ($ShowProgress -and $total -gt 0) {
                $completed = $results.Count
                $progressArgs = @{
                    Activity = $Activity
                    Status = "$completed of $total"
                    PercentComplete = ([int](100 * [Math]::Min($completed, $total) / $total))
                    ShowProgress = $true
                }
                Write-TestProgress @progressArgs
            }
        }

        $pending = $retryable
        # No wait after the last pass, which no pass follows: the survivors are reported below.
        if ($pending.Count -gt 0 -and $attempt -lt $MaxRetry) {
            # Backoff between whole passes rather than per request. Graph throttles per
            # resource, so retrying the survivors immediately just collects more 429s. A pass
            # waits at least as long as the longest Retry-After a throttled request asked for.
            $wait = [Math]::Max($askedWait, (Get-TestRetryDelay -RetryAfter '' -Attempt $attempt))
            Write-Warning "$($pending.Count) batched request(s) were throttled or failed transiently. Retrying in $wait second(s) (pass $attempt of $MaxRetry)."
            Start-Sleep -Seconds $wait
        }
    }

    # Anything still pending exhausted the retries. Reported as failures rather than dropped,
    # so a caller counting results always gets one per request it sent. The last answer is what
    # tells throttling from an object that has not replicated, so it goes with the result.
    foreach ($envelope in $pending) {
        $results.Add([PSCustomObject]@{
                PSTypeName = 'EntraBatchResult'
                Reference = $envelope.Request.Reference
                Success = $false
                Status = $envelope.Status
                Body = $envelope.Body
                Error = "Still failing after $MaxRetry pass(es). Last answer: $($envelope.Error)"
            })
    }

    if ($ShowProgress) {
        Write-TestProgress -Activity $Activity -Completed -ShowProgress
    }

    $failed = @($results | Where-Object { -not $_.Success })
    if ($failed.Count -gt 0) {
        Write-Verbose "$($failed.Count) of $total batched request(s) failed"
    }

    return $results.ToArray()
}
