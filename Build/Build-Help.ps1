#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Microsoft.PowerShell.PlatyPS'; RequiredVersion = '1.0.4' }

<#
.SYNOPSIS
    Validates the PlatyPS help Markdown and compiles it to MAML.

.DESCRIPTION
    One entry point for both the developer loop and CI, so the pipeline cannot validate
    something different from what a person runs locally.

    Validation always runs first and stops on the first failure. It checks five things,
    because each of them fails silently otherwise:

    - Structure, via Test-MarkdownCommandHelp.
    - Unfilled '{{ Fill in' templates. Test-MarkdownCommandHelp checks shape, not whether
      anyone wrote the content, so a file of placeholders passes it.
    - Relative links under RELATED LINKS. Test-MarkdownCommandHelp returns True for these,
      but Get-Help throws 'The specified URI ... is not valid' at read time and returns
      nothing at all for the command.
    - Drift between the documented commands and the exported ones. Stale MAML is worse than
      no MAML: .EXTERNALHELP guarantees a user is shown the stale content rather than
      falling back to anything correct.
    - The .EXTERNALHELP keyword on every exported function, in the file that defines it.
      Exported functions live in Public/ and in each provider's Public/ folder, alongside
      provider commands that are not exported and keep full comment-based help, so the
      check resolves each export to its file rather than sweeping a folder.

    With -ValidateOnly it stops there. Otherwise it compiles the Markdown to
    maml/TestEnvironment/TestEnvironment-Help.xml and copies it into en-US/, which is the
    file Get-Help actually reads and the one every .EXTERNALHELP keyword names.

.PARAMETER ValidateOnly
    Run the checks without rebuilding the MAML. This is what a pull request runs.

.PARAMETER ModuleRoot
    Repository root. Defaults to the parent of the folder holding this script.

.EXAMPLE
    ./Build/Build-Help.ps1

    DESCRIPTION: Validates the Markdown and rebuilds en-US/TestEnvironment-Help.xml
    OUTPUT: A summary line per check and the path of the compiled help file
    USE CASE: The normal developer loop after editing anything under docs/

.EXAMPLE
    ./Build/Build-Help.ps1 -ValidateOnly

    DESCRIPTION: Runs every gate without writing build output
    OUTPUT: Nothing on success; a terminating error naming the first failure
    USE CASE: The pull request check, where the committed help must be proven current

.INPUTS
    None.

.OUTPUTS
    System.IO.FileInfo. The compiled help file in en-US.

.NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/

    The compiled filename carries a capital H - TestEnvironment-Help.xml - because that is
    what Export-MamlCommandHelp produces, while most documentation writes '-help.xml'. On
    Windows the mismatch is invisible; on a case-sensitive filesystem the lookup fails and
    every command silently loses its help. The name is asserted below rather than assumed.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [switch]$ValidateOnly,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ModuleRoot = (Split-Path -Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$moduleName = 'TestEnvironment'
$helpFileName = "$moduleName-Help.xml"
$docsPath = Join-Path -Path $ModuleRoot -ChildPath 'docs' -AdditionalChildPath $moduleName
$manifest = Join-Path -Path $ModuleRoot -ChildPath "$moduleName.psd1"
$mamlRoot = Join-Path -Path $ModuleRoot -ChildPath 'maml'
$cultureDir = Join-Path -Path $ModuleRoot -ChildPath 'en-US'

if (-not (Test-Path -LiteralPath $docsPath)) {
    throw ("Help Markdown not found at '$docsPath'. Generate it with New-MarkdownCommandHelp " +
        "-ModuleInfo (Get-Module $moduleName) -OutputFolder (Split-Path -Path '$docsPath' -Parent).")
}

Import-Module $manifest -Force
# The exact version the workflows install, because the help job compares the compiled file byte
# for byte and another version may write the XML differently. In a session that has loaded another
# version, for example by a PlatyPS command run by hand, this import ends with "Assembly with same
# name is already loaded": run the script in a new session.
Import-Module Microsoft.PowerShell.PlatyPS -RequiredVersion 1.0.4

# The files are listed from the folder rather than matched by a pattern built on its path, so a
# checkout under a folder whose name holds [ or ] still finds them (STY-32), and this script
# validates and compiles the help there. The release rehearsal that calls it does not get that
# far in such a folder: Test-ModuleManifest has no -LiteralPath and refuses the manifest even
# with its path escaped, so Publish-Module.ps1 stops there. They are sorted
# because the order of the commands in the compiled help follows the order they are read in,
# and the help job compares that file byte for byte on Linux with the one built on Windows.
$markdownFiles = [string[]]@(Get-ChildItem -LiteralPath $docsPath -Filter '*.md' -File).FullName
[System.Array]::Sort($markdownFiles, [System.StringComparer]::OrdinalIgnoreCase)

# --- 1. Structure -----------------------------------------------------------------
$commandFiles = @(Measure-PlatyPSMarkdown -LiteralPath $markdownFiles |
        Where-Object -Property Filetype -Match -Value 'CommandHelp')
# Test-MarkdownCommandHelp -LiteralPath returns nothing in PlatyPS 1.0.4, in any folder, so the
# path goes to -Path with its wildcard characters escaped.
$structure = @($commandFiles |
        Test-MarkdownCommandHelp -Path { [WildcardPattern]::Escape($_.FilePath) } -DetailView)

# A file the cmdlet did not find gives no result and no error, so a count that falls short
# means the gate judged less than it was given.
if ($structure.Count -ne $commandFiles.Count) {
    throw "Structure validation judged $($structure.Count) of $($commandFiles.Count) help Markdown files."
}

$invalid = @($structure | Where-Object { -not $_.IsValid })
if ($invalid) {
    $names = ($invalid.Path | Split-Path -Leaf) -join ', '
    throw "Help Markdown failed structure validation: $names"
}
Write-Verbose "Structure: $(@($structure).Count) file(s) valid."

# --- 2. Unfilled templates --------------------------------------------------------
# PlatyPS writes templates, not content. A file still carrying a placeholder is not done.
$unfilled = Select-String -LiteralPath $markdownFiles -Pattern '\{\{\s*Fill in|\{\{Insert' -List
if ($unfilled) {
    $names = ($unfilled.Path | Split-Path -Leaf) -join ', '
    throw "Help Markdown still contains placeholders: $names"
}

# --- 3. Relative links ------------------------------------------------------------
# A .LINK value must be a bare topic name or an absolute http/https URL. A relative path
# passes Test-MarkdownCommandHelp and then breaks Get-Help at read time.
#
# The |\) in the lookahead permits a bare topic name, which PlatyPS writes as [Get-Thing]().
# Without it the check rejects every cross-reference between this module's own commands.
$relative = Select-String -LiteralPath $markdownFiles -Pattern '^\s*-?\s*\[.+\]\((?!https?://|\))'
if ($relative) {
    $first = $relative | Select-Object -First 1
    throw "Relative link in RELATED LINKS at $($first.Filename):$($first.LineNumber) - use an absolute URL or a bare topic name."
}

# --- 4. Drift against the exported command list -----------------------------------
$documented = $markdownFiles | ForEach-Object { [System.IO.Path]::GetFileNameWithoutExtension($_) } |
    Where-Object { $_ -ne $moduleName }
$exported = @((Get-Module $moduleName).ExportedFunctions.Keys)

$missing = @($exported | Where-Object { $_ -notin $documented })
$orphan = @($documented | Where-Object { $_ -notin $exported })

if ($missing) {
    throw "Exported commands with no help Markdown: $($missing -join ', ')"
}
if ($orphan) {
    throw "Help Markdown for commands that are no longer exported: $($orphan -join ', ')"
}

# --- 5. .EXTERNALHELP present and correctly named ---------------------------------
# The keyword is what makes Get-Help read the MAML at all. An exported function missing it
# silently serves its stub synopsis instead, and the compiled help is dead weight.
#
# Resolved per export rather than per folder: the provider Public/ folders also hold the
# connect, seed, report and teardown commands that are reached only through the shared
# dispatchers. Those are not exported, PlatyPS never sees them, and they keep full
# comment-based help - so a folder sweep would demand the keyword where it must not be.
$without = foreach ($name in ($exported | Sort-Object)) {
    $file = (Get-Command -Name $name -Module $moduleName).ScriptBlock.File
    $content = Get-Content -LiteralPath $file -Raw
    if ($content -notmatch [regex]::Escape(".EXTERNALHELP $helpFileName")) {
        $name
    }
}
if ($without) {
    throw "Exported functions missing '.EXTERNALHELP $helpFileName': $($without -join ', ')"
}

Write-Information "All help gates passed ($(@($exported).Count) commands)." -InformationAction Continue

if ($ValidateOnly) {
    return
}

# --- Compile ----------------------------------------------------------------------
$commandFiles |
    Import-MarkdownCommandHelp -LiteralPath { $_.FilePath } |
    Export-MamlCommandHelp -OutputFolder $mamlRoot -Force | Out-Null

$built = Join-Path -Path $mamlRoot -ChildPath $moduleName -AdditionalChildPath $helpFileName
if (-not (Test-Path -LiteralPath $built)) {
    # The output folder may not exist at all - on a fresh checkout maml/ is git-ignored and
    # absent, and it also stays absent if Export-MamlCommandHelp was suppressed. Listing it
    # unguarded throws 'Cannot find path' and buries the actual failure under a message
    # about the diagnostic.
    $outputDir = Join-Path -Path $mamlRoot -ChildPath $moduleName
    $produced = if (Test-Path -LiteralPath $outputDir) {
        (Get-ChildItem -LiteralPath $outputDir -File).Name -join ', '
    } else {
        '(nothing - the output folder was never created)'
    }
    throw "Expected '$helpFileName' but PlatyPS produced: $produced. Every .EXTERNALHELP value must match the produced name exactly, including the capital H."
}

New-Item -Path $cultureDir -ItemType Directory -Force | Out-Null
Copy-Item -LiteralPath $built -Destination $cultureDir -Force

$final = Join-Path -Path $cultureDir -ChildPath $helpFileName
Write-Information "Compiled help: $final" -InformationAction Continue
Get-Item -LiteralPath $final
