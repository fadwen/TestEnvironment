#Requires -Version 7.6
#Requires -Modules @{ ModuleName = 'Microsoft.PowerShell.PSResourceGet'; ModuleVersion = '1.0.0' }

<#
.SYNOPSIS
    Stages the shipping files into a clean folder and publishes them

.DESCRIPTION
    Publish-PSResource packages the whole directory that contains the manifest. This
    repository IS the module root, so publishing from here directly would ship the entire
    working tree - Tests, the generated RSAT stubs, Build, .github, and every object under
    .git.

    That matters more than package size. A Gallery version can never be deleted, only
    unlisted, and the .nupkg stays downloadable at its direct URL after unlisting. Anything
    published once is published permanently, including a full copy of the repository
    history.

    So the shipping set below is an allowlist, not an exclusion list. A new folder added to
    the repository does not ship until someone names it here deliberately, which is the safe
    direction for that mistake to fail in.

    Providers IS shipped whole, including each provider's Data folder - the seed CSVs are
    what the module seeds from - and the Entra provider's Tools folder, which regenerates
    that seed data and is documented in the README.

    Before staging, Build-Help.ps1 validates the help Markdown under docs/ and rebuilds
    en-US/TestEnvironment-Help.xml, which is the help every exported command serves.

.PARAMETER ApiKey
    PowerShell Gallery API key, from https://www.powershellgallery.com/account/apikeys.
    Usually omitted - see -SecretName. Required only if neither the secret vault nor
    $env:PSGALLERY_API_KEY holds a key, and never needed with -WhatIf.

.PARAMETER SecretName
    Name of the SecretManagement secret holding the Gallery API key. Defaults to
    'PSGallery-ApiKey'. Store it once with:

        Set-Secret -Name PSGallery-ApiKey -Vault <vault> -Secret '<key>'

    and, unless <vault> is the default vault, pass -VaultName <vault> on each run.

.PARAMETER VaultName
    The SecretManagement vault that holds the secret. Defaults to the vault that is registered
    as the default. The secret is read from this vault only, and stays a SecureString until the
    publish call.

.PARAMETER Repository
    Target repository name. Defaults to PSGallery.

.PARAMETER StagingPath
    Where to assemble the shipping tree. Defaults to out/ in the repository root, which is
    git-ignored. Removed and recreated on every run.

.PARAMETER ModuleRoot
    Repository root. Defaults to the parent of the folder holding this script.

.PARAMETER SkipHelpBuild
    Skip the help gates. Only for iterating on this script itself - the committed MAML is
    what users are served, and .EXTERNALHELP means stale help is shown in preference to
    anything correct.

.EXAMPLE
    ./Build/Publish-Module.ps1 -WhatIf

    DESCRIPTION: Stages the shipping tree and reports exactly what would be published
    OUTPUT: The staged file list, total size, and the resolved version
    USE CASE: The rehearsal to run before every real publish

.EXAMPLE
    ./Build/Publish-Module.ps1

    DESCRIPTION: Stages, verifies the staged tree imports in a fresh process, and publishes,
                 taking the API key from the secret vault
    OUTPUT: A confirmation naming the published version
    USE CASE: The actual release, after the tests pass and CHANGELOG.md is updated

.EXAMPLE
    ./Build/Publish-Module.ps1 -Repository LocalTest -ApiKey ignored

    DESCRIPTION: Publishes to a local file-system repository registered with
                 Register-PSResourceRepository
    OUTPUT: A .nupkg in the local repository folder
    USE CASE: Inspecting the real package contents without consuming a Gallery version

.INPUTS
    None.

.OUTPUTS
    None. What the script does is written to the information stream.

.NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter()]
    [string]$ApiKey,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$SecretName = 'PSGallery-ApiKey',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$VaultName,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$Repository = 'PSGallery',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$StagingPath,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ModuleRoot = (Split-Path -Path $PSScriptRoot -Parent),

    [Parameter()]
    [switch]$SkipHelpBuild
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$moduleName = 'TestEnvironment'

# The complete shipping set. Anything not named here stays out of the package.
$shipFiles = @(
    "$moduleName.psd1"
    "$moduleName.psm1"
    'LICENSE'
    'README.md'
    'CHANGELOG.md'
)
$shipFolders = @(
    'Core'
    'Providers'
    'Public'
    'en-US'
)

if (-not $StagingPath) {
    $StagingPath = Join-Path -Path $ModuleRoot -ChildPath 'out'
}

# --- 0. Resolve the API key -------------------------------------------------------
# Resolved first, so a missing key costs a second rather than failing after the PlatyPS
# help build and the whole staging pass. Skipped under -WhatIf, which publishes nothing.
#
# The key is never stored in this repository, and is kept off the command line where
# possible. PSReadLine does hold a typed '-ApiKey oy2...' to MemoryOnly so it misses
# ConsoleHost_history.txt - but that is a property of one interactive host and does
# nothing for a scripted call, a transcript, or a different shell. Hence the vault first
# and the parameter as the override.
$storedKey = $null
if (-not $WhatIfPreference -and -not $ApiKey) {
    # Why the vault gave no key, and which advice fits it. A store that may be locked and a
    # secret that is not in the vault that was read need different advice, and a reason this
    # script found for itself (no default vault, a secret of the wrong kind, an empty one)
    # needs neither.
    $vault = $VaultName
    $vaultError = $null
    $vaultMayBeLocked = $false
    $secretNotFound = $false
    $vaultNotRegistered = $false

    if ($env:PSGALLERY_API_KEY) {
        $ApiKey = $env:PSGALLERY_API_KEY
        Write-Information 'API key: $env:PSGALLERY_API_KEY.' -InformationAction Continue
    } elseif (Get-Module -ListAvailable -Name Microsoft.PowerShell.SecretManagement) {
        Import-Module -Name Microsoft.PowerShell.SecretManagement

        # try/catch, not -ErrorAction SilentlyContinue. A locked SecretStore throws from
        # the vault extension and SilentlyContinue does not suppress it, so the bare
        # cmdlet aborts the release with 'A valid password is required' and none of the
        # guidance below. Worse, silently treating a locked vault as an absent key would
        # tell someone to store a key they have already stored.
        #
        # The vault is named, so the key is read from one place and not from whichever registered
        # vault answers first, and it stays a SecureString until the publish call (SEC-50, SEC-07).
        $stored = $null
        try {
            if (-not $vault) {
                $default = @(Get-SecretVault -ErrorAction Stop | Where-Object -Property IsDefault -EQ -Value $true)
                if ($default.Count -gt 0) {
                    $vault = $default[0].Name
                }
            }
            if ($vault) {
                $stored = Get-Secret -Name $SecretName -Vault $vault -ErrorAction Stop
            }
        } catch {
            $secretNotFound = ($_.Exception -is [System.Management.Automation.ItemNotFoundException] -or
                $_.FullyQualifiedErrorId -like 'GetSecretNotFound*')
            # A vault name that is not registered, which is what a mistyped -VaultName gives.
            # There is no such vault to unlock.
            $vaultNotRegistered = $_.FullyQualifiedErrorId -like 'GetSecretVaultNotFound*'
            $vaultMayBeLocked = -not $secretNotFound -and -not $vaultNotRegistered
            if ($vaultNotRegistered) {
                $vaultError = "No vault named '$vault' is registered. Get-SecretVault lists the registered vaults."
            } elseif ($vault) {
                $vaultError = ("The secret '$SecretName' could not be read from vault '$vault': " +
                    $_.Exception.Message)
            } else {
                $vaultError = "The registered vaults could not be listed: $($_.Exception.Message)"
            }
        }

        if (-not $vaultError) {
            if (-not $vault) {
                $vaultError = ('No vault is registered as the default. Pass -VaultName <vault> to name the one ' +
                    'that holds the key.')
            } elseif ($stored -isnot [System.Security.SecureString]) {
                $vaultError = ("The secret '$SecretName' in vault '$vault' is not a string secret, so it is " +
                    'not an API key.')
            } elseif ($stored.Length -eq 0) {
                # An empty SecureString is an object, so it would count as a key, pass every
                # check below and fail only at the publish call.
                $vaultError = "The secret '$SecretName' in vault '$vault' is empty."
            } else {
                $storedKey = $stored
            }
        }

        if ($storedKey) {
            Write-Information "API key: the '$SecretName' secret in vault '$vault'." -InformationAction Continue
        }
    }

    if (-not $ApiKey -and -not $storedKey) {
        $lines = @(
            'No PowerShell Gallery API key found.'
        )
        if ($vaultError) {
            $lines += $vaultError
            if ($vaultMayBeLocked) {
                $lines += 'If the key is already stored there, run Unlock-SecretStore and try again.'
            }
            if ($secretNotFound -and -not $VaultName) {
                $lines += ('Only the default vault was read. If the key is in another vault, pass ' +
                    '-VaultName <vault>.')
            }
            $lines += ''
        }
        $lines += 'Create a key at https://www.powershellgallery.com/account/apikeys, then supply it by any of:'
        $lines += "  Set-Secret -Name $SecretName -Vault <vault> -Secret '<key>'   (stored once, recommended;"
        $lines += '      then pass -VaultName <vault> on each run, unless <vault> is the default vault)'
        $lines += '  $env:PSGALLERY_API_KEY = ''<key>''            (this session only)'
        $lines += "  ./Build/Publish-Module.ps1 -ApiKey '<key>'    (one-off)"

        throw ($lines -join [Environment]::NewLine)
    }
}

# --- 1. Help gates ----------------------------------------------------------------
# Before staging, because a stale-MAML failure should stop the release rather than leave a
# staged tree that nobody notices is wrong.
#
# $WhatIfPreference is cleared for the duration. Preference variables are inherited by
# child scopes, so under -WhatIf it reaches Export-MamlCommandHelp inside Build-Help.ps1,
# which then compiles nothing - and the rehearsal silently stops verifying the very help
# build it exists to verify. Build-Help.ps1 writes only to maml/ and en-US/, both of which
# are rebuilt from committed Markdown, so running it for real under -WhatIf is safe.
# It cannot take -WhatIf:$false directly: it declares [CmdletBinding()] without
# SupportsShouldProcess, so the parameter does not exist on it.
if (-not $SkipHelpBuild) {
    $priorWhatIf = $WhatIfPreference
    $WhatIfPreference = $false
    try {
        & (Join-Path -Path $PSScriptRoot -ChildPath 'Build-Help.ps1') -ModuleRoot $ModuleRoot | Out-Null
    } finally {
        $WhatIfPreference = $priorWhatIf
    }
    Write-Information 'Help gates passed and MAML rebuilt.' -InformationAction Continue
}

# --- 2. Manifest ------------------------------------------------------------------
$manifestPath = Join-Path -Path $ModuleRoot -ChildPath "$moduleName.psd1"
$manifest = Test-ModuleManifest -Path $manifestPath
$version = $manifest.Version

# Catches the empty-string trap, which otherwise fails the pack with NuGet's opaque
# 'IconUrl cannot be empty' - a message that names neither the manifest nor the key.
foreach ($uriKey in 'IconUri', 'ProjectUri', 'LicenseUri', 'HelpInfoUri') {
    $value = $manifest.PSObject.Properties[$uriKey].Value
    if ($null -ne $value -and [string]::IsNullOrWhiteSpace([string]$value)) {
        throw "$uriKey is present but empty in the manifest. Remove the key entirely - an empty URI fails the NuGet pack."
    }
}

if (-not $manifest.Description) {
    throw 'The manifest needs a Description; the Gallery rejects a package without one.'
}
if (-not $manifest.Tags) {
    throw 'The manifest needs Tags for the module to be discoverable.'
}

# Limits the Gallery enforces only on upload, after the tag is pushed and the workflow has run.
# ReleaseNotes grew by a paragraph a release until 1.5.0 was refused at 12699 characters.
$galleryLimit = @{ ReleaseNotes = 10600; Description = 4000 }
foreach ($field in $galleryLimit.Keys) {
    $length = ([string]$manifest.PSObject.Properties[$field].Value).Length
    if ($length -gt $galleryLimit[$field]) {
        throw "The manifest's $field is $length characters; the Gallery refuses more than $($galleryLimit[$field]). Keep the current release in ReleaseNotes and the history in CHANGELOG.md."
    }
}

# --- 3. Already published? --------------------------------------------------------
# A version number is consumed forever on first publish. Learning that from a rejected
# upload is worse than a check costing one request.
if (-not $WhatIfPreference) {
    $existing = Find-PSResource -Name $moduleName -Repository $Repository -Version "$version" -ErrorAction SilentlyContinue
    if ($existing) {
        throw "$moduleName $version is already on $Repository. Gallery versions cannot be replaced - bump ModuleVersion and update CHANGELOG.md."
    }
}

# --- 4. Stage ---------------------------------------------------------------------
# Every staging cmdlet is pinned to -WhatIf:$false. SupportsShouldProcess on this script
# propagates $WhatIfPreference to each of them, so an unpinned -WhatIf run would copy
# nothing and then fail on the empty folder - turning the rehearsal into a check of
# nothing. Staging is not the destructive step and always runs for real; only the publish
# at the end is gated by ShouldProcess.
if (Test-Path -LiteralPath $StagingPath) {
    Remove-Item -LiteralPath $StagingPath -Recurse -Force -WhatIf:$false
}
$stageModule = Join-Path -Path $StagingPath -ChildPath $moduleName
New-Item -Path $stageModule -ItemType Directory -Force -WhatIf:$false | Out-Null

foreach ($file in $shipFiles) {
    $source = Join-Path -Path $ModuleRoot -ChildPath $file
    if (-not (Test-Path -LiteralPath $source)) {
        throw "Shipping file '$file' is missing from the repository root."
    }
    Copy-Item -LiteralPath $source -Destination $stageModule -Force -WhatIf:$false
}

foreach ($folder in $shipFolders) {
    $source = Join-Path -Path $ModuleRoot -ChildPath $folder
    if (-not (Test-Path -LiteralPath $source)) {
        throw "Shipping folder '$folder' is missing from the repository root."
    }
    Copy-Item -LiteralPath $source -Destination $stageModule -Recurse -Force -WhatIf:$false
}

# -Force, so that a hidden file is named here as well: it is packed like any other.
$staged = Get-ChildItem -LiteralPath $stageModule -Recurse -File -Force
$totalKb = [math]::Round(($staged | Measure-Object -Property Length -Sum).Sum / 1KB, 1)

Write-Information "Staged $($staged.Count) file(s), $totalKb KB, to $stageModule" -InformationAction Continue
$staged |
    ForEach-Object { $_.FullName.Substring($stageModule.Length + 1) } |
    Sort-Object |
    ForEach-Object { Write-Information "  $_" -InformationAction Continue }

# --- 5. Prove the staged tree imports ----------------------------------------------
# The staged copy is what users get. If the allowlist dropped something the module needs -
# a provider's Data folder, say, or the en-US folder holding the MAML - it should fail here
# in a fresh process, not after someone installs it. Every provider must be discovered with
# seed data, and every command must serve the compiled help: with .EXTERNALHELP on each
# export there is no comment block to fall back on, so a missing or misnamed
# TestEnvironment-Help.xml shows up as a command with no description.
$stagedManifest = Join-Path -Path $stageModule -ChildPath "$moduleName.psd1"
$expectedCount = @($manifest.ExportedFunctions.Keys).Count
$expectedProviders = @(Get-ChildItem -LiteralPath (Join-Path -Path $ModuleRoot -ChildPath 'Providers') -Directory).Count

$check = @"
`$ErrorActionPreference = 'Stop'
Import-Module '$stagedManifest' -Force
`$commands = @((Get-Module $moduleName).ExportedFunctions.Keys) | Sort-Object
if (`$commands.Count -ne $expectedCount) {
    throw "Staged module exported `$(`$commands.Count) command(s); the manifest declares $expectedCount."
}
`$providers = @(Get-TestEnvironmentProvider)
if (`$providers.Count -ne $expectedProviders) {
    throw "Staged module discovered `$(`$providers.Count) provider(s); the repository holds $expectedProviders."
}
`$noSeed = @(`$providers | Where-Object { `$_.SeedFiles -le 0 })
if (`$noSeed) {
    throw "Staged providers with no seed data: `$(`$noSeed.Name -join ', ')"
}
`$noHelp = @(foreach (`$name in `$commands) {
    if (-not (Get-Help `$name -Full -ErrorAction SilentlyContinue).Description) { `$name }
})
if (`$noHelp) {
    throw "Staged module served no MAML help for: `$(`$noHelp -join ', ')"
}
'STAGED-OK'
"@

$result = pwsh -NoProfile -NonInteractive -Command $check 2>&1
if ($LASTEXITCODE -ne 0 -or "$result" -notmatch 'STAGED-OK') {
    throw "The staged module failed verification:`n$($result -join [Environment]::NewLine)"
}
Write-Information 'Staged module imports, exports the declared commands, discovers every provider, and serves MAML help for every command.' -InformationAction Continue

# --- 6. Publish -------------------------------------------------------------------
if (-not $PSCmdlet.ShouldProcess("$moduleName $version -> $Repository", 'Publish')) {
    Write-Information "WhatIf: nothing published. Staged tree left at $stageModule for inspection." -InformationAction Continue
    return
}

$publishArgs = @{
    Path = $stageModule
    Repository = $Repository
    SkipDependenciesCheck = $true
}
if ($storedKey) {
    # Publish-PSResource takes the key as text, so this is the call it is decrypted for.
    $publishArgs['ApiKey'] = ConvertFrom-SecureString -SecureString $storedKey -AsPlainText
} else {
    $publishArgs['ApiKey'] = $ApiKey
}
Publish-PSResource @publishArgs

Write-Information "Published $moduleName $version to $Repository." -InformationAction Continue
Write-Information "Indexing takes a few minutes, then: Install-PSResource -Name $moduleName" -InformationAction Continue
