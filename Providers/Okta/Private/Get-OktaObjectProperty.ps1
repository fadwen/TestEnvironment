function Get-OktaObjectProperty {
    <#
    .SYNOPSIS
    Reads one property of an Okta object, however deep it sits.

    .DESCRIPTION
    Follows a dotted path through an object and returns what is at the end of it, or nothing when
    any step is missing. It reads a dictionary and an object the same way, because the API answers
    with objects and a caller may build hashtables, and an absent property is no value rather
    than an error under strict mode.

    A collection is unrolled on the way out, so a caller that needs a list wraps the call in @().

    .PARAMETER InputObject
    The object or dictionary to read.

    .PARAMETER Path
    The property name, or several joined with dots, such as channel.config.uri.

    .EXAMPLE
    Get-OktaObjectProperty -InputObject $hook -Path 'channel.config.uri'

    Returns the address an event hook posts to.

    .INPUTS
    None.

    .OUTPUTS
    System.Object. The value, or nothing.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $current = $InputObject
    foreach ($name in $Path.Split('.')) {
        if ($null -eq $current) {
            return
        }

        if ($current -is [System.Collections.IDictionary]) {
            $current = if ($current.Contains($name)) { $current[$name] } else { $null }
            continue
        }

        $property = $current.PSObject.Properties[$name]
        $current = if ($null -ne $property) { $property.Value } else { $null }
    }

    $current
}
