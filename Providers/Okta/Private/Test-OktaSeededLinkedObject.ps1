function Test-OktaSeededLinkedObject {
    <#
    .SYNOPSIS
    Tests whether a linked-object definition was created by the seed.

    .DESCRIPTION
    A linked-object definition has two names and two descriptions and nothing else to carry a
    mark, so the proof lives in those, as it does for a group. A definition is the seed's when
    both its names start with the prefix in the form Get-OktaLinkedObjectName writes it, and both
    its descriptions end with the seed marker.

    Both halves are required. A real definition could share the prefix by accident, or carry the
    marker in a description somebody copied; one that has both was written by this module.
    Deleting a definition removes every link made with it, on every user, so teardown deletes
    only what this proves, and the seed refuses to adopt a definition of its own name that this
    does not prove.

    .PARAMETER Definition
    One definition as GET /api/v1/meta/schemas/user/linkedObjects returns it, with primary and
    associated halves.

    .PARAMETER Prefix
    The connection's prefix, bare or with a trailing separator.

    .PARAMETER SeedMarker
    The suffix the seed appends to a description, the connection's SeedMarker.

    .EXAMPLE
    Test-OktaSeededLinkedObject -Definition $definition -Prefix 'ZZ-TEST' -SeedMarker '[ZZ-TEST-seed]'

    Returns $true for a zztestLabMentor definition whose descriptions end with the marker.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$Definition,

        [Parameter(Mandatory)]
        [string]$Prefix,

        [Parameter(Mandatory)]
        [string]$SeedMarker
    )

    if ($null -eq $Definition) {
        return $false
    }

    $namePrefix = Get-OktaUserTypeName -Prefix $Prefix -UserTypeKey ''
    foreach ($halfName in 'primary', 'associated') {
        $name = [string](Get-OktaObjectProperty -InputObject $Definition -Path "$halfName.name")
        $description = [string](Get-OktaObjectProperty -InputObject $Definition -Path "$halfName.description")
        $hasPrefix = ($name.StartsWith($namePrefix, [System.StringComparison]::Ordinal) -and
            $name.Length -gt $namePrefix.Length)
        $hasMarker = $description.EndsWith($SeedMarker, [System.StringComparison]::OrdinalIgnoreCase)
        if (-not ($hasPrefix -and $hasMarker)) {
            return $false
        }
    }

    $true
}
