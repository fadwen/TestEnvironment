function ConvertFrom-FreeIPADateTime {
    <#
    .SYNOPSIS
        Reads a FreeIPA date value into a DateTimeOffset

    .DESCRIPTION
        FreeIPA's JSON carries a date as an object, {"__datetime__": "20261210024734Z"}, and
        the generalized-time string inside it is always UTC. A value may also arrive as that
        bare string, as a list of one such object - most attributes are multi-valued in LDAP -
        or as nothing at all. Every shape is handled here, once, and anything unreadable is
        $null rather than an exception, because a report row with a blank expiry is more
        useful than a report that stopped.

    .PARAMETER Value
        The value as it came out of ConvertFrom-Json.

    .INPUTS
        None.

    .OUTPUTS
        System.DateTimeOffset, or $null.

    .EXAMPLE
        ConvertFrom-FreeIPADateTime -Value $user.krbpasswordexpiration

        DESCRIPTION: Reads a user's password expiry
        OUTPUT: The expiry as a DateTimeOffset in UTC
        USE CASE: The report

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([DateTimeOffset])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) { return $null }
    $singleValue = $Value
    if ($singleValue -is [array]) {
        if ($singleValue.Count -eq 0) { return $null }
        $singleValue = $singleValue[0]
    }
    if ($singleValue -is [DateTimeOffset]) { return $singleValue }
    if ($singleValue -is [DateTime]) {
        return [DateTimeOffset]::new($singleValue.ToUniversalTime(), [TimeSpan]::Zero)
    }

    $text = $null
    if ($singleValue -is [string]) {
        $text = $singleValue
    } elseif ($singleValue.PSObject.Properties['__datetime__']) {
        $text = [string]$singleValue.__datetime__
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }

    $parsed = [DateTime]::MinValue
    if ([DateTime]::TryParseExact($text, 'yyyyMMddHHmmssZ', [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$parsed)) {
        return [DateTimeOffset]::new($parsed, [TimeSpan]::Zero)
    }
    try {
        return [DateTimeOffset]::Parse($text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
    } catch {
        return $null
    }
}
