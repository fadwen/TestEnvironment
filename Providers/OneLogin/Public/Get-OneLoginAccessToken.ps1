function Get-OneLoginAccessToken {
    <#
    .SYNOPSIS
        Returns a live OneLogin access token, renewing it when it is about to expire

    .DESCRIPTION
        OneLogin issues an API credential a bearer token through the OAuth 2 client credentials
        grant, at https://<subdomain>.onelogin.com/auth/oauth2/v2/token, authenticated with the
        client id and secret as HTTP Basic and a JSON body naming the grant. Verified live, the
        token lives ten hours and its scope comes back empty: what it may do is decided by the
        credential's scope in the admin portal, not by the token request.

        Ten hours is longer than any seed, but a connection held open across a working day
        outlives it, so the token is renewed here, a minute before expiry, and written back onto
        the connection. Invoke-OneLoginRequest also renews once on a 401, for a token revoked
        from the portal.

        The secret is held on the connection as a SecureString and converted for exactly as long
        as the request takes.

    .PARAMETER AsPlainText
        Return the bare token string rather than an object. Used by the request function, which
        needs it for an Authorization header.

    .PARAMETER Connection
        The connection to use. Defaults to the session's.

    .INPUTS
        None.

    .OUTPUTS
        OneLoginAccessToken, describing the token, or System.String with -AsPlainText.

    .EXAMPLE
        Get-TestAccessToken

        DESCRIPTION: Returns the current token's expiry and account
        OUTPUT: An object with ExpiresUtc and AccountId
        USE CASE: Checking that a connection is still good before a long run

    .EXAMPLE
        $bearer = Get-OneLoginAccessToken -AsPlainText

        DESCRIPTION: Fetches the raw token for an Authorization header
        OUTPUT: The token string
        USE CASE: Called by Invoke-OneLoginRequest on every request

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('OneLoginAccessToken', [string])]
    param(
        [Parameter()]
        [switch]$AsPlainText,

        [Parameter()]
        [hashtable]$Connection
    )

    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-OneLoginConnection }

    $needsToken = (
        [string]::IsNullOrWhiteSpace($activeConnection.AccessToken) -or
        -not $activeConnection.TokenExpiresUtc -or
        [DateTime]::UtcNow -ge $activeConnection.TokenExpiresUtc.AddSeconds(-60)
    )

    if ($needsToken) {
        Write-Verbose 'Requesting a OneLogin access token'
        $uri = 'https://{0}/auth/oauth2/v2/token' -f $activeConnection.ApiHost

        $basic = $null
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($activeConnection.ClientSecret)
        try {
            $pair = ('{0}:{1}' -f $activeConnection.ClientId,
                [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr))
            $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))
            $pair = $null
        } finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }

        $requestedAt = [DateTime]::UtcNow
        try {
            $requestArgs = @{
                Method = 'POST'
                Uri = $uri
                Headers = @{ Authorization = "Basic $basic" }
                Body = @{ grant_type = 'client_credentials' }
            }
            $response = Invoke-TestWebRequest @requestArgs
            $payload = $response.Content | ConvertFrom-Json
        } catch {
            $detail = Get-OneLoginErrorDetail -ErrorRecord $_
            # Formatted as one string first: -f binds tighter than +, and a template built by
            # concatenation in the same expression goes out with its placeholders unfilled.
            $template = 'Could not get a OneLogin access token from {0}: {1}. A 401 here means the client id or secret is ' +
            'wrong, or the API credential was deleted in the admin portal.'
            throw ($template -f $uri, (Get-TestErrorMessage -Text $detail.Summary))
        } finally {
            $basic = $null
        }

        $activeConnection.AccessToken = $payload.access_token
        $activeConnection.TokenExpiresUtc = $requestedAt.AddSeconds([int]$payload.expires_in)
        if ($payload.account_id) { $activeConnection.AccountId = [string]$payload.account_id }
    }

    if ($AsPlainText) { return $activeConnection.AccessToken }

    return [PSCustomObject]@{
        PSTypeName = 'OneLoginAccessToken'
        Subdomain = $activeConnection.Subdomain
        AccountId = $activeConnection.AccountId
        ClientId = $activeConnection.ClientId
        ExpiresUtc = $activeConnection.TokenExpiresUtc
        ExpiresInSeconds = [int]([Math]::Max(0,
                ($activeConnection.TokenExpiresUtc - [DateTime]::UtcNow).TotalSeconds))
    }
}
