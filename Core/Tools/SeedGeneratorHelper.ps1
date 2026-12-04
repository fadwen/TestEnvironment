<#
.SYNOPSIS
Defines the key and hash helpers every seed generator shares.

.DESCRIPTION
Each New-<Provider>TestSeedData.ps1 dot-sources this file, so there is one definition of the
two helpers the generators must agree on. A person keeps the same login in every lab only while
every generator derives keys the same way, and a bulk membership is sampled by the hash of the
person and the group, so one provider's change to either would give it different logins or
different memberships from the rest. SeedGeneratorHelper.Tests.ps1 fails when a generator
defines its own copy again.

This file is an authoring aid, not module code: the root module loads only the files directly
under Core, never this folder.

.EXAMPLE
. (Join-Path $PSScriptRoot '..\..\..\Core\Tools\SeedGeneratorHelper.ps1')

Defines Get-StableHash and ConvertTo-Key in a generator under Providers/<Provider>/Tools.

.INPUTS
None.

.OUTPUTS
None.
#>


function Get-StableHash {
    <#
    .SYNOPSIS
    Returns a number derived from text that is the same on every run.

    .DESCRIPTION
    Hashes the UTF-8 bytes of the text with SHA-256 and returns the first four bytes as an
    unsigned integer. The generators derive every attribute that has to vary from it rather than
    from Get-Random, so a rebuild produces identical files and a diff shows real changes.

    .PARAMETER Text
    The text to hash.

    .EXAMPLE
    Get-StableHash -Text 'awhitfield|Engineering'

    Returns the same number for that text on every run and every machine.

    .INPUTS
    None.

    .OUTPUTS
    System.UInt32.
    #>
    [CmdletBinding()]
    [OutputType([uint32])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string]$Text
    )

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    [System.BitConverter]::ToUInt32($hash, 0)
}


function ConvertTo-Key {
    <#
    .SYNOPSIS
    Reduces a name to the lower-case key used as a login in every lab.

    .DESCRIPTION
    Removes every character that is not an ASCII letter or digit, lower-cases the rest and keeps
    at most 40 characters. Every generator derives a person's key this way, so the same person
    has the same login in every provider. The result also satisfies FreeIPA's rule for a group
    name, which allows only letters, digits and a few punctuation characters.

    .PARAMETER Text
    The name to reduce.

    .EXAMPLE
    ConvertTo-Key -Text 'A.Whitfield'

    Returns awhitfield.

    .INPUTS
    None.

    .OUTPUTS
    System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string]$Text
    )

    $clean = ($Text -replace '[^A-Za-z0-9]', '').ToLowerInvariant()
    if ($clean.Length -gt 40) {
        $clean = $clean.Substring(0, 40)
    }
    $clean
}
