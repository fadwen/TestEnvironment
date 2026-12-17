function Invoke-OktaRequest {
    <#
    .SYNOPSIS
        Single entry point for every Okta management API call this module makes

    .DESCRIPTION
        Wraps Invoke-WebRequest with the things the Okta API needs and PowerShell does not do
        by default:

        - UTF-8 on both sides, TLS 1.2 and no progress bar, through Invoke-TestWebRequest,
          which is the one place every provider's HTTP call is made.
        - Cursor pagination. Okta pages with a Link header, not a page number, so -Paginate
          follows rel="next" until a page comes back empty.
        - 429 handling. The Integrator Free Plan has a low per-minute ceiling and seeding an
          environment will hit it. Retries honour X-Rate-Limit-Reset when Okta sends it and
          fall back to exponential backoff when it does not.
        - Readable errors. Okta puts the useful part in errorCauses inside the response body,
          which PowerShell discards by default on both editions.

        Invoke-WebRequest is used rather than Invoke-RestMethod because the Link and
        X-Rate-Limit headers are only reachable through the response object, and Windows
        PowerShell's Invoke-RestMethod does not expose them at all.

    .PARAMETER Method
        HTTP method

    .PARAMETER Path
        Path below the org URL, beginning with a slash, for example /api/v1/users

    .PARAMETER Body
        Request body. A string is sent as-is, anything else is serialised to JSON.

    .PARAMETER Query
        Query string parameters. Values are URL-encoded.

    .PARAMETER Paginate
        Follow the Link rel="next" header and return every item across all pages

    .PARAMETER ContentType
        Overrides the request content type. Only the token endpoint needs this, because it
        takes form encoding rather than JSON.

    .PARAMETER Connection
        Connection hashtable to use instead of the module's active connection. Used by
        Connect-OktaEnvironment to validate credentials before storing them.

    .PARAMETER IgnoreStatus
        HTTP statuses to treat as an empty result rather than a failure. A DELETE names 404: an
        object that is gone is what it asked for, and a DELETE that worked and lost its reply is
        sent again and answered that way.

    .PARAMETER MaxRetry
        Attempts made against a rate limit, a server error or, for a GET or a DELETE, a dropped
        connection before giving up

    .INPUTS
        None.

    .OUTPUTS
        The deserialised response body, or $null for a 204

    .EXAMPLE
        Invoke-OktaRequest -Method GET -Path '/api/v1/users' -Paginate

    .EXAMPLE
        Invoke-OktaRequest -Method POST -Path '/api/v1/groups' -Body @{
            profile = @{ name = 'OKTALAB-Dept-Engineering'; description = 'Engineering' }
        }

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('GET', 'POST', 'PUT', 'DELETE')]
        [string]$Method,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^/')]
        [string]$Path,

        [Parameter()]
        [object]$Body,

        [Parameter()]
        [hashtable]$Query,

        [Parameter()]
        [switch]$Paginate,

        [Parameter()]
        [string]$ContentType = 'application/json; charset=UTF-8',

        [Parameter()]
        [hashtable]$Connection,

        [Parameter()]
        [int[]]$IgnoreStatus = @(),

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaxRetry = 5
    )

    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-OktaConnection }

    $uri = '{0}{1}' -f $activeConnection.OrgUrl.TrimEnd('/'), $Path
    if ($Query -and $Query.Count -gt 0) {
        $pairs = foreach ($key in $Query.Keys) {
            if ($null -eq $Query[$key] -or '' -eq $Query[$key]) { continue }
            '{0}={1}' -f [uri]::EscapeDataString($key), [uri]::EscapeDataString([string]$Query[$key])
        }
        if ($pairs) { $uri = '{0}?{1}' -f $uri, ($pairs -join '&') }
    }

    # The token endpoint is the one Okta endpoint that must not carry an Authorization
    # header: the client assertion in the body is the credential, and sending both makes Okta
    # reject the request. Callers signal that by passing a connection with no header.
    $headers = @{ 'Accept' = 'application/json' }
    if (-not [string]::IsNullOrWhiteSpace($activeConnection.AuthorizationHeader)) {
        $headers['Authorization'] = $activeConnection.AuthorizationHeader
    }

    $collected = [System.Collections.Generic.List[object]]::new()
    $result = $null

    $nextUri = $uri

    while ($nextUri) {
        $attempt = 0
        $response = $null
        $failure = $null

        while ($true) {
            $attempt++
            try {
                # Encoding, TLS and the progress bar are Invoke-TestWebRequest's job; the
                # body goes through as given and comes out as UTF-8 bytes.
                $requestArgs = @{ Uri = $nextUri; Method = $Method; Headers = $headers }
                if ($null -ne $Body) {
                    $requestArgs['Body'] = $Body
                    $requestArgs['ContentType'] = $ContentType
                }
                Write-Verbose "Okta $Method $nextUri (attempt $attempt)"
                $response = Invoke-TestWebRequest @requestArgs
                break
            } catch {
                $statusCode = 0
                if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) {
                    try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
                }

                if ($IgnoreStatus -contains $statusCode) {
                    Write-Verbose "Okta $Method $Path answered HTTP $statusCode, which the caller ignores"
                    return $null
                }

                # A failure with no status is a connection that dropped or was never made. It is
                # retried only for the verbs that are safe to repeat: a GET reads the same thing
                # twice and a DELETE that already happened answers 404, but a POST or PUT repeated
                # after a lost reply can do its work a second time. A refused redirect has no status
                # either, and asking again gets the same answer.
                $redirectRefused = $_.FullyQualifiedErrorId -like 'TestWebRequestRedirectRefused*'
                $retryable = ($statusCode -eq 429 -or $statusCode -ge 500) -or
                ($statusCode -eq 0 -and -not $redirectRefused -and $Method -in 'GET', 'DELETE')
                if (-not $retryable -or $attempt -ge $MaxRetry) {
                    # The constructor takes the message and the inner exception as two
                    # arguments, so the caller can read the original failure from
                    # InnerException.
                    $statusText = if ($statusCode) { " with HTTP $statusCode" } else { '' }
                    $message = "Okta $Method $Path failed${statusText}: " +
                    (Get-OktaErrorDetail -ErrorRecord $_)

                    $failure = [System.Exception]::new($message, $_.Exception)
                    break
                }

                # Okta answers a 429 with the epoch second the window resets. Prefer it
                # over guessing, but cap it: a clock skew between here and Okta would
                # otherwise park the run for an arbitrarily long time.
                $waitSeconds = [Math]::Min(60, [Math]::Pow(2, $attempt))
                try {
                    $resetHeader = $_.Exception.Response.Headers['X-Rate-Limit-Reset']
                    if ($resetHeader) {
                        $resetEpoch = [long](@($resetHeader)[0])
                        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                        $fromHeader = $resetEpoch - $now + 1
                        if ($fromHeader -gt 0) { $waitSeconds = [Math]::Min(60, $fromHeader) }
                    }
                } catch {
                    Write-Verbose "No usable X-Rate-Limit-Reset header; backing off instead."
                }

                $reason = if ($statusCode) {
                    "returned HTTP $statusCode"
                } else {
                    "could not be reached ($($_.Exception.Message))"
                }
                Write-Warning ("Okta $reason for $Method $Path. " +
                    "Retrying in $waitSeconds second(s) (attempt $attempt of $MaxRetry).")
                Start-Sleep -Seconds $waitSeconds
            }
        }

        if ($null -ne $failure) {
            # Raised here and not in the catch. With SilentlyContinue from any caller and no try up the
            # stack PowerShell steps over a throw, and from inside the catch it goes on with the loop,
            # which sent the same request without end. The return ends what would follow here.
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

        $pageItems = @($page)
        if ($pageItems.Count -eq 0) { break }
        $collected.AddRange($pageItems)

        # Okta pages with an opaque cursor in a Link header. Windows PowerShell gives the
        # header back as one comma-joined string and PowerShell 7 as a collection, so
        # normalise before parsing. The self-comparison is the loop guard: Okta will
        # happily hand back a next link identical to the one just fetched.
        $currentUri = $nextUri
        $nextUri = $null
        $linkHeader = $response.Headers['Link']
        if ($linkHeader) {
            $linkText = (@($linkHeader) -join ', ')
            $match = [regex]::Match($linkText, '<(?<url>[^>]+)>\s*;\s*rel="next"')
            if ($match.Success -and $match.Groups['url'].Value -ne $currentUri) {
                $nextUri = $match.Groups['url'].Value
                # The authorization header goes only to the origin that was asked. A next link
                # that points anywhere else ends the request before the credential is sent there.
                if (-not (Test-TestSameOrigin -Uri $nextUri -Reference $currentUri)) {
                    # The credential must not follow the link when the throw is stepped over.
                    throw ("Okta $Method $Path returned a next-page link that is not an absolute address on " +
                        'the origin that was asked, and it is not followed.')
                    return
                }
            }
        }
    }

    if ($Paginate) { return $collected.ToArray() }
    return $result
}
