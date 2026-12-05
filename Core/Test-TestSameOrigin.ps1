function Test-TestSameOrigin {
    <#
    .SYNOPSIS
    Tests whether two addresses have the same scheme, host, and port.

    .DESCRIPTION
    Compares the origin of one absolute address with the origin of another, and returns $true
    only when the scheme, the host, and the port are all the same. The path and the query are
    not compared. The scheme and the host are compared without regard to case, and a port left
    out of an address is the default port of its scheme, so https://example.com and
    https://EXAMPLE.com:443/next have the same origin.

    A request function that follows a link taken from a response calls this before it sends
    the authorization header to that link. A link that points at another origin would
    otherwise receive the credential.

    Only http and https addresses have an origin here. An address that is empty, relative, of
    another scheme, or not an address at all has none, and the result is $false. That includes a
    rooted path such as /api/users, which .NET reads as a file address on Linux and macOS.

    .PARAMETER Uri
    The address that is about to be requested, such as the next-page link of a response.

    .PARAMETER Reference
    The address the credential was meant for, such as the address just requested.

    .EXAMPLE
    $asked = 'https://example.okta.com/api/v1/users'
    Test-TestSameOrigin -Uri 'https://example.okta.com/api/v1/users?after=abc' -Reference $asked

    Returns $true: the next page is on the host that was just asked.

    .EXAMPLE
    $asked = 'https://example.okta.com/api/v1/users'
    Test-TestSameOrigin -Uri 'https://elsewhere.example/api/v1/users' -Reference $asked

    Returns $false: the link points at another host.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    System.Boolean. $true when both addresses are absolute and share scheme, host, and port.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Uri,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Reference
    )

    $candidate = $null
    $expected = $null
    $absolute = [System.UriKind]::Absolute
    if (-not [System.Uri]::TryCreate($Uri, $absolute, [ref]$candidate)) {
        return $false
    }
    if (-not [System.Uri]::TryCreate($Reference, $absolute, [ref]$expected)) {
        return $false
    }

    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    foreach ($address in $candidate, $expected) {
        if ($address.Scheme -notin 'http', 'https') {
            return $false
        }
    }

    [string]::Equals($candidate.Scheme, $expected.Scheme, $ignoreCase) -and
    [string]::Equals($candidate.Host, $expected.Host, $ignoreCase) -and
    $candidate.Port -eq $expected.Port
}
