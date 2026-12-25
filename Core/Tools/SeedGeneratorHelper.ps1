<#
.SYNOPSIS
Defines the key, hash and sampling helpers every seed generator shares.

.DESCRIPTION
Each New-<Provider>TestSeedData.ps1 dot-sources this file, so there is one definition of what
the generators must agree on.

- ConvertTo-Key derives a person's login, so a person keeps the same login in every lab.
- Get-StableHash replaces Get-Random for every attribute that has to vary, so a rebuild writes
  identical files and a diff shows only real changes.
- Select-StableSample chooses the members of a group that nothing in the data decides. Each
  provider samples its own pool under its own group names, so the labs' samples differ by
  design; what the shared rule guarantees is that a provider's samples stay put when a row
  elsewhere in the data changes, and that the rule cannot drift between providers.
- Write-SeedCsv writes a data file, so every provider's files have the same encoding and line
  endings and a rebuild on Windows PowerShell 5.1 writes the same bytes as one on PowerShell 7.

SeedGeneratorHelper.Tests.ps1 pins their values, fails when a generator defines its own copy
again, sorts by the hash inline or writes a file another way, and regenerates every provider's
data to compare it byte for byte with the committed files.

This file is an authoring aid, not module code: the root module loads only the files directly
under Core, never this folder.

.EXAMPLE
. (Join-Path -Path $PSScriptRoot -ChildPath '..\..\..\Core\Tools\SeedGeneratorHelper.ps1')

Defines Get-StableHash, ConvertTo-Key, Select-StableSample and Write-SeedCsv in a generator under
Providers/<Provider>/Tools.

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


function Select-StableSample {
    <#
    .SYNOPSIS
    Chooses the members of a group that nothing in the seed data decides.

    .DESCRIPTION
    The group takes between three and eight members, a number derived from the hash of its key,
    so a report meets groups of several sizes. The members are the people whose hash with the
    group's key sorts lowest, ties broken by the name.

    Indexing into the pool by position, which the generators once did, meant that adding one
    person anywhere in the AD data moved every sampled membership in every provider, so a
    one-row change produced a five-hundred-line diff and a churned membership could hide a real
    one. With this rule, adding a person to the pool changes a group only when that person's
    own hash lands among its first few: they join, the last of the members leaves, and every
    other member stays.

    .PARAMETER GroupKey
    The group's key or name, as the provider's data writes it.

    .PARAMETER Pool
    The people the provider samples from, by key. Which people that is, and whether contractors
    are among them, is each provider's decision.

    .EXAMPLE
    Select-StableSample -GroupKey 'Project-Atlas' -Pool $pool

    Returns the keys of the three to eight people of the pool sampled into Project-Atlas.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The members' keys, in sampled order.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$GroupKey,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Pool
    )

    $take = 3 + ((Get-StableHash -Text $GroupKey) % 6)
    $byHash = @{ Expression = { Get-StableHash -Text "$GroupKey|$_" } }
    $byName = @{ Expression = { $_ } }
    $Pool | Sort-Object -Property $byHash, $byName | Select-Object -First $take
}


function Write-SeedCsv {
    <#
    .SYNOPSIS
    Writes seed data rows to a CSV file as UTF-8 with a byte order mark.

    .DESCRIPTION
    Converts each row to an object, writes a header and one quoted line per row, and ends every
    line with CRLF. The file is UTF-8 with a byte order mark: several rows carry accented names
    deliberately, and Windows PowerShell reads a file without one in the ANSI code page and
    silently changes them.

    The text is written with System.IO.File rather than Export-Csv, whose -Encoding UTF8 writes a
    byte order mark on Windows PowerShell 5.1 and none on PowerShell 7. Written this way, a
    rebuild gives the same bytes on both editions.

    .PARAMETER LiteralPath
    The full path of the file to write. An existing file is replaced.

    .PARAMETER Row
    The rows, as hashtables or objects. Every row has the same keys, in the order the columns
    are to appear.

    .EXAMPLE
    Write-SeedCsv -LiteralPath $path -Row @($output.Rows)

    Writes the rows to $path, or under -WhatIf reports that it would.

    .INPUTS
    None.

    .OUTPUTS
    None.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$LiteralPath,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Row
    )

    if (-not $PSCmdlet.ShouldProcess($LiteralPath, "Write $($Row.Count) rows")) {
        return
    }

    $objects = @(foreach ($item in $Row) {
            [PSCustomObject]$item
        })
    $convert = @{}
    if (-not (Get-Command -Name ConvertTo-Csv).Parameters.ContainsKey('IncludeTypeInformation')) {
        # Windows PowerShell 5.1 writes a #TYPE line unless this switch is passed. PowerShell 7
        # writes none, and from 7.7 warns that the switch is obsolete on every call.
        $convert['NoTypeInformation'] = $true
    }
    $csv = ($objects | ConvertTo-Csv @convert) -join "`r`n"
    [System.IO.File]::WriteAllText($LiteralPath, $csv + "`r`n", [System.Text.UTF8Encoding]::new($true))
}
