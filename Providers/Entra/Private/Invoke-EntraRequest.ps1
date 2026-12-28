function Invoke-EntraRequest {
    <#
    .SYNOPSIS
        Single entry point for every Microsoft Graph call this module makes

    .DESCRIPTION
        Wraps Invoke-WebRequest with the things Graph needs and PowerShell does not do by
        default:

        - Token lifecycle. The bearer token is fetched on demand and renewed before expiry,
          so no caller has to think about it. A 401 mid-run forces one renewal and retries
          once, which covers a token revoked or a clock that drifted during a long seed.
        - UTF-8 on both sides. The seed data carries accented names on purpose, and Windows
          PowerShell will otherwise send them as question marks and decode responses using
          the wrong code page.
        - @odata.nextLink pagination. Graph pages with an absolute URL rather than a cursor
          or an offset, and -Paginate follows it until it stops appearing. The link is
          compared against the URL just fetched, because a nextLink pointing at the current
          page is an infinite loop that looks like a hang.
        - Throttling. Graph answers 429 with a Retry-After in seconds. That value is
          honoured when present, with exponential backoff as the fallback, and it is capped
          so a bad header cannot park a run indefinitely.
        - Replication lag. An object created through Graph is not immediately addressable on
          every replica: a DELETE or PATCH issued seconds after the POST that created it can
          return 404. This is real and reproducible, so -RetryOnNotFound turns that specific
          case into a bounded retry rather than a spurious failure. It is opt-in, because
          for a read a 404 usually means what it says.
        - Lost replies. A GET or a DELETE whose connection dropped is sent again. When a repeated
          DELETE is answered 404, the first one worked, and that is success.
        - Readable errors. Graph puts the diagnosis and the request id in the response body,
          which PowerShell discards on both editions.

        Invoke-WebRequest is used rather than Invoke-RestMethod because Retry-After and the
        response status are only reachable through the response object, and Windows
        PowerShell's Invoke-RestMethod does not expose them at all.

    .PARAMETER Method
        HTTP method

    .PARAMETER Path
        Graph path below the API version, beginning with a slash, for example /users

    .PARAMETER Body
        Request body. A string is sent as-is, anything else is serialised to JSON.

    .PARAMETER Query
        Query string parameters. Values are URL-encoded. OData parameters keep their $ sign.

    .PARAMETER ApiVersion
        v1.0 or beta. Defaults to v1.0; several objects this module seeds only exist on beta.

    .PARAMETER Paginate
        Follow @odata.nextLink and return every item across all pages

    .PARAMETER ConsistencyLevel
        Sends ConsistencyLevel: eventual, which Graph requires for $count, $search and the
        advanced filter operators. Without it those queries fail rather than degrade.

    .PARAMETER RetryOnNotFound
        Treat a 404 as retryable. Use immediately after a create, where a 404 means the
        replica has not caught up rather than that the object is absent.

    .PARAMETER RetryOnErrorMatch
        Treat any 4xx whose error text matches this regular expression as retryable. Graph
        reports some replication failures as 400 or 403 rather than 404 - creating a service
        principal for an application created moments earlier returns "does not reference a
        valid application object" with HTTP 400, or "backing application of the service
        principal being created must in the local tenant" or "Request principal is not the
        owner" with HTTP 403 - and those cannot be told from a malformed request or a real
        refusal by status code alone. Matching on the message is narrow enough to be safe and
        is the only signal available.

    .PARAMETER Connection
        Connection to use instead of the module's active one

    .PARAMETER NoRepeatIfMayHaveRun
        Ends at the first failure that may have done its work, a server error or a dropped
        connection, and reports it with EntraMayHaveRun set, instead of sending the request again.
        A 429 and the other retryable answers are still sent again, after the wait Graph asks for.
        Invoke-EntraBatch passes it for the batch call, because a batch that ran is repeated by
        sending again only the requests in it that are safe to send twice.

    .PARAMETER MaxRetry
        Attempts made against a throttle, a server error, a GET or a DELETE whose connection
        dropped before the answer arrived, a 404 under -RetryOnNotFound, or a 4xx whose text
        matches -RetryOnErrorMatch. A DELETE that was sent again after a lost answer and is then
        answered 404 is taken as done, because the first one deleted it; under -RetryOnNotFound
        only once these attempts have given replication its time.

    .INPUTS
        None.

    .OUTPUTS
        The deserialised response body, the collected value array with -Paginate, or $null
        for a 204.

    .EXAMPLE
        Invoke-EntraRequest -Method GET -Path '/users' -Query @{ '$select' = 'displayName' } -Paginate

        DESCRIPTION: Reads every user, following pagination
        OUTPUT: An array of user objects
        USE CASE: The read half of almost everything this module does

    .EXAMPLE
        Invoke-EntraRequest -Method DELETE -Path "/groups/$id" -RetryOnNotFound

        DESCRIPTION: Deletes a group that may have been created moments ago
        OUTPUT: $null
        USE CASE: Teardown, where replication lag would otherwise look like a missing object

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')]
        [string]$Method,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^/')]
        [string]$Path,

        [Parameter()]
        [object]$Body,

        [Parameter()]
        [hashtable]$Query,

        [Parameter()]
        [ValidateSet('v1.0', 'beta')]
        [string]$ApiVersion = 'v1.0',

        [Parameter()]
        [switch]$Paginate,

        [Parameter()]
        [switch]$ConsistencyLevel,

        [Parameter()]
        [switch]$RetryOnNotFound,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$RetryOnErrorMatch,

        [Parameter()]
        [hashtable]$Connection,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaxRetry = 5,

        [Parameter()]
        [switch]$NoRepeatIfMayHaveRun
    )

    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-EntraConnection }

    $uri = '{0}/{1}{2}' -f $activeConnection.GraphBaseUri.TrimEnd('/'), $ApiVersion, $Path
    if ($Query -and $Query.Count -gt 0) {
        $pairs = foreach ($key in $Query.Keys) {
            if ($null -eq $Query[$key] -or '' -eq $Query[$key]) { continue }
            # The key is not escaped: OData parameters lead with a literal dollar sign, and
            # escaping it to %24 is accepted by Graph but makes every verbose trace and every
            # captured request unreadable.
            '{0}={1}' -f $key, [uri]::EscapeDataString([string]$Query[$key])
        }
        if ($pairs) { $uri = '{0}?{1}' -f $uri, ($pairs -join '&') }
    }

    $collected = [System.Collections.Generic.List[object]]::new()
    $result = $null

    $nextUri = $uri

    while ($nextUri) {
        $attempt = 0
        $renewed = $false
        $response = $null
        $failure = $null
        $replyLost = $false

        while ($true) {
            $attempt++

            $token = Get-EntraAccessToken -AsPlainText -Connection $activeConnection
            $headers = @{
                'Authorization' = "Bearer $token"
                'Accept' = 'application/json'
            }
            if ($ConsistencyLevel) { $headers['ConsistencyLevel'] = 'eventual' }

            try {
                # Encoding, TLS and the progress bar are Invoke-TestWebRequest's job.
                $requestArgs = @{ Uri = $nextUri; Method = $Method; Headers = $headers }
                if ($null -ne $Body) { $requestArgs['Body'] = $Body }
                Write-Verbose "Graph $Method $nextUri (attempt $attempt)"
                $response = Invoke-TestWebRequest @requestArgs
                break
            } catch {
                $statusCode = 0
                if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) {
                    try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
                }

                # One forced token renewal on a 401. Beyond that it is a real
                # authorisation problem, and retrying only delays the message.
                if ($statusCode -eq 401 -and -not $renewed) {
                    Write-Verbose "Graph returned 401; renewing the access token and retrying once."
                    $renewed = $true
                    $null = Get-EntraAccessToken -Force -Connection $activeConnection
                    continue
                }

                # Resolved once and reused: the message is needed both to decide whether
                # this is retryable and to build the exception if it is not, and reading
                # the response stream twice on Windows PowerShell yields nothing the
                # second time.
                $detail = Get-EntraErrorDetail -ErrorRecord $_

                # Whether the request may have done its work before it failed: a server error, or
                # a connection that dropped, which is a failure with no status apart from a
                # refused redirect. A 429 or any other 4xx was refused before it ran.
                $mayHaveRun = ($statusCode -ge 500 -or ($statusCode -eq 0 -and
                        $_.FullyQualifiedErrorId -notlike 'TestWebRequestRedirectRefused*'))

                $isClientError = $statusCode -ge 400 -and $statusCode -lt 500
                $matchesRetryText = $RetryOnErrorMatch -and $isClientError -and $detail -match $RetryOnErrorMatch
                $sendAgain = Test-TestRequestRetry -ErrorRecord $_ -Method $Method -StatusCode $statusCode
                $retryable = ($sendAgain -or
                    ($RetryOnNotFound -and $statusCode -eq 404) -or $matchesRetryText)
                if ($NoRepeatIfMayHaveRun -and $mayHaveRun) {
                    $retryable = $false
                }

                if (-not $retryable -or $attempt -ge $MaxRetry) {
                    # A DELETE whose reply was lost may have worked, and the repeat is then
                    # answered 404. With -RetryOnNotFound the attempts above have first given
                    # replication its time.
                    if ($replyLost -and $statusCode -eq 404) {
                        Write-Verbose "Graph $Method $Path answered HTTP 404 to a repeat, so the object is gone"
                        return $null
                    }

                    # The constructor takes the message and the inner exception as two
                    # arguments, so the caller can read the original failure from
                    # InnerException.
                    $statusText = if ($statusCode) { " with HTTP $statusCode" } else { '' }
                    $message = "Graph $Method $ApiVersion$Path failed$statusText`: $detail"

                    $failure = [System.Exception]::new($message, $_.Exception)
                    # Invoke-EntraBatch reads both to tell a batch that ran from one that was refused.
                    $failure.Data['EntraMayHaveRun'] = $mayHaveRun
                    $failure.Data['EntraStatusCode'] = $statusCode
                    break
                }

                if ($Method -eq 'DELETE' -and $mayHaveRun) {
                    $replyLost = $true
                }

                $waitSeconds = Get-TestRetryDelay -ErrorRecord $_ -Attempt $attempt
                $reason = if ($statusCode) {
                    "returned HTTP $statusCode"
                } else {
                    "could not be reached ($($_.Exception.Message))"
                }
                Write-Warning ("Graph $reason for $Method $Path. " +
                    "Retrying in $waitSeconds second(s) (attempt $attempt of $MaxRetry).")
                Start-Sleep -Seconds $waitSeconds
            }
        }

        if ($null -ne $failure) {
            # Raised here and not in the catch. With SilentlyContinue from any caller and no try up the
            # stack PowerShell steps over a throw, and from inside the catch it would go on with the
            # loop and send the same request again. The return ends what would follow here.
            throw $failure
            return
        }

        $content = $response.Content

        $page = $null
        if (-not [string]::IsNullOrWhiteSpace($content)) {
            $page = $content | ConvertFrom-Json
        }

        if (-not $Paginate) {
            $result = $page
            break
        }

        if ($page -and $page.PSObject.Properties['value']) {
            $items = @($page.value)
            if ($items.Count -gt 0) { $collected.AddRange($items) }
        }

        # Graph pages with an absolute URL carrying an opaque skiptoken. The
        # self-comparison is the loop guard.
        $currentUri = $nextUri
        $nextUri = $null
        if ($page -and $page.PSObject.Properties['@odata.nextLink']) {
            $link = [string]$page.'@odata.nextLink'
            if (-not [string]::IsNullOrWhiteSpace($link) -and $link -ne $currentUri) {
                $nextUri = $link
                # The authorization header goes only to the origin that was asked. A next link
                # that points anywhere else ends the request before the credential is sent there.
                if (-not (Test-TestSameOrigin -Uri $nextUri -Reference $currentUri)) {
                    # The credential must not follow the link when the throw is stepped over.
                    throw "Graph $Method $ApiVersion$Path returned a next-page link that is not an absolute address on the origin that was asked, and it is not followed."
                    return
                }
            }
        }
    }

    if ($Paginate) { return $collected.ToArray() }
    return $result
}
