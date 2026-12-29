#Requires -Version 5.1

# TestEnvironment PowerShell Module
#
# One module, several identity providers. The shared concerns - SecretStore, password
# generation, certificate handling, progress, base64url - live in Core and have exactly one
# implementation. Everything that genuinely differs between an on-premises directory, Okta and
# Entra lives in its own provider.
#
# The dependency stance is what makes this possible. RequiredModules is empty and a contract
# test enforces it, so importing this module installs and requires nothing. The AD provider
# needs RSAT's ActiveDirectory and GroupPolicy modules, and imports them LAZILY at connect time
# rather than declaring them - otherwise a Windows-only, RSAT-only dependency would be imposed
# on somebody who only wanted to seed an Okta org from a Linux container.

# What the scope held before the module put anything in it. OnRemove clears every variable that
# is not in this list, so a variable a provider adds later is cleared without being named there.
# State that is not a variable of the module's own - a client to dispose, a secret to zero, an
# entry in a table the scope already had - is released first, by that provider's
# Clear-<Provider>Connection.
$script:TestEnvironmentInitialVariable = @((Get-Variable -Scope Script).Name) + 'TestEnvironmentInitialVariable'

$ModuleRoot = $PSScriptRoot
# Kept in module scope for Invoke-TestParallel, whose worker runspaces import the module by this path.
$script:TestEnvironmentModuleRoot = $PSScriptRoot
Write-Verbose "Initializing TestEnvironment module from: $ModuleRoot"

# The naming prefix every provider stamps on everything it creates except human user accounts,
# and the root the seed tag is derived from. Defined once here rather than three times in three
# Connect functions, because a prefix that differs by provider is a prefix that cannot be used
# to find this module's objects across a hybrid estate.
#
# ZZ- leads so that seeded objects sort to the bottom of an alphabetical console listing, out of
# the way in a directory that also holds real work. No asterisks or other wildcard characters:
# they have to be escaped in an LDAP distinguished name and are rejected outright in an Entra
# group's mailNickname.
$script:TestEnvironmentDefaultPrefix = 'ZZ-TEST-'

# --- Core -------------------------------------------------------------------------------
# Loaded first, because providers call into it.
# Exception to MOD-01: the functions live in Core, in a Private and a Public folder for each
# provider under Providers, and in Public for the shared dispatchers, not in one Private and one
# Public folder. A provider appears by existing under Providers and is loaded and shipped as a
# unit with its data; one pair of folders would mix every provider's functions together.
# Exception to MOD-05: the load order is Core, then each provider's Private, Public and
# Initialize.ps1, then the shared dispatchers in Public, not Classes, Private, Public, because
# providers call into Core and the dispatchers into the providers. Only the order is excused;
# strict mode and failing the import when a file fails to load are not.
#
# Each listing below keeps only the files whose extension is exactly .ps1. On Windows PowerShell
# the file system matches -Filter '*.ps1' against a longer extension too, so a .ps1xml file in
# one of these folders would be dot-sourced there and not on PowerShell 7.
#
# A file that fails to load fails the import. Without the try, PowerShell 7 reports a file that
# does not parse and carries on, and the module imports with that file's function missing; the
# listings stop on an error for the same reason, so a folder that cannot be read is not an
# empty one. The error names the file, which the parser's own message does not always do.
$loadFolder = Join-Path -Path $ModuleRoot -ChildPath 'Core'
$loadFiles = Get-ChildItem -LiteralPath $loadFolder -Filter '*.ps1' -File -ErrorAction Stop |
    Where-Object { $_.Extension -eq '.ps1' }
foreach ($function in $loadFiles) {
    Write-Verbose "Loading core function: $($function.Name)"
    try {
        . $function.FullName
    } catch {
        throw [System.InvalidOperationException]::new(
            "TestEnvironment could not load '$($function.FullName)': $($_.Exception.Message)", $_.Exception)
    }
}

# Which PowerShell this is and what the module will do about it, decided once. Every HTTP call
# reads this rather than testing $PSVersionTable for itself; Get-TestEnvironmentRuntime shows it.
$script:TestEnvironmentRuntime = $null
$null = Get-TestRuntime

# --- Providers --------------------------------------------------------------------------
# Every provider is dot-sourced at import. That costs nothing: a provider's functions only
# reference their platform's cmdlets when actually invoked, so loading the AD provider on a
# host with no RSAT is harmless right up until somebody connects to a domain.
$script:TestEnvironmentProvider = @{}

$loadFolder = Join-Path -Path $ModuleRoot -ChildPath 'Providers'
$providerFolders = Get-ChildItem -LiteralPath $loadFolder -Directory -ErrorAction Stop
foreach ($providerFolder in $providerFolders) {
    $providerName = $providerFolder.Name
    Write-Verbose "Loading provider: $providerName"

    foreach ($subFolder in 'Private', 'Public') {
        # A provider need not have both folders, so a missing one is skipped and not an error.
        $loadFolder = Join-Path -Path $providerFolder.FullName -ChildPath $subFolder
        if (-not (Test-Path -LiteralPath $loadFolder -PathType Container)) { continue }
        $loadFiles = Get-ChildItem -LiteralPath $loadFolder -Filter '*.ps1' -File -ErrorAction Stop |
            Where-Object { $_.Extension -eq '.ps1' }
        foreach ($function in $loadFiles) {
            try {
                . $function.FullName
            } catch {
                $message = "TestEnvironment could not load '$($function.FullName)': $($_.Exception.Message)"
                throw [System.InvalidOperationException]::new($message, $_.Exception)
            }
        }
    }

    # A provider may ship module-scope constants its functions read. They are dot-sourced last,
    # and the file is optional. This exists because the Okta provider's seed domain lived in its
    # old root module and was lost in the move - nothing failed at import, and the -replace that
    # used it silently matched an empty pattern instead. A contract test now proves every
    # script-scope variable a provider reads is assigned somewhere.
    $providerInit = Join-Path -Path $providerFolder.FullName -ChildPath 'Initialize.ps1'
    if (Test-Path -LiteralPath $providerInit) {
        Write-Verbose "Loading provider constants: $providerName"
        try {
            . $providerInit
        } catch {
            throw [System.InvalidOperationException]::new(
                "TestEnvironment could not load '$providerInit': $($_.Exception.Message)", $_.Exception)
        }
    }

    $script:TestEnvironmentProvider[$providerName] = @{
        Name = $providerName
        Root = $providerFolder.FullName
        DataPath = Join-Path -Path $providerFolder.FullName -ChildPath 'Data'
    }
}

# --- Shared dispatch --------------------------------------------------------------------
$loadFolder = Join-Path -Path $ModuleRoot -ChildPath 'Public'
$loadFiles = Get-ChildItem -LiteralPath $loadFolder -Filter '*.ps1' -File -ErrorAction Stop |
    Where-Object { $_.Extension -eq '.ps1' }
foreach ($function in $loadFiles) {
    Write-Verbose "Loading public function: $($function.Name)"
    try {
        . $function.FullName
    } catch {
        throw [System.InvalidOperationException]::new(
            "TestEnvironment could not load '$($function.FullName)': $($_.Exception.Message)", $_.Exception)
    }
}

# The loader's own variables are gone once it has run. Left in module scope they outlive the
# import, and a variable named like a parameter - $providerName is one - answers for that
# parameter wherever it is read without being bound, as a Pester mock filter does, instead of
# reading as $null. Every name here exists after an import, so a name that does not is an
# error. A contract test imports the module and finds every variable this file assigns
# without $script: gone, so a loader variable added above and left off this list fails it.
$loaderVariable = @('ModuleRoot', 'loadFolder', 'loadFiles', 'function', 'providerFolders',
    'providerFolder', 'providerName', 'subFolder', 'providerInit')
Remove-Variable -Name $loaderVariable -Scope Script
Remove-Variable -Name loaderVariable -Scope Script

# --- Module state -----------------------------------------------------------------------
# Which provider the session is connected through. Set by Connect-TestEnvironment and read by
# every dispatching function, so the provider is named once rather than on every call.
$script:ActiveProvider = $null
# The failures that the seed step now running has kept so far, for the seed that runs it. $null while no
# seed runs a step. Set by Invoke-TestSeedStep and filled by Add-TestStepFailure.
$script:TestSeedStepFailure = $null

Export-ModuleMember -Function @(
    # Shared, provider-agnostic
    'Connect-TestEnvironment',
    'Disconnect-TestEnvironment',
    'Get-TestEnvironmentProvider',
    'New-TestEnvironment',
    'Remove-TestEnvironment',
    'Get-TestEnvironmentReport',
    'Test-TestEnvironment',
    'Compare-TestEnvironment',
    'Repair-TestEnvironment',
    'Get-TestEnvironmentRuntime',
    'Get-TestAccessToken',
    'New-TestServiceApp',
    'Get-TestServiceApp',
    'Update-TestContainment',

    # Entra provider components. Exposed under their own names because the objects they create
    # genuinely have no counterpart in the other providers - an administrative unit is not an
    # OU and a Conditional Access policy is not an Okta sign-on policy. Pretending otherwise
    # behind a shared noun would be a worse abstraction than naming them honestly.
    'New-EntraAdministrativeUnit',
    'New-EntraUser',
    'New-EntraGuestUser',
    'New-EntraGroup',
    'New-EntraDevice',
    'New-EntraApplication',
    'New-EntraNamedLocation',
    'New-EntraConditionalAccessPolicy',
    'New-EntraAuthenticationStrength',
    'New-EntraDirectoryRole',
    'New-EntraRoleEligibility',
    'New-EntraDirectoryExtension',
    'Set-EntraLicense',

    # Active Directory provider components. The Test infix survives here where Entra's did
    # not, because New-ADUser, New-ADGroup and Get-ADDomain are real cmdlets from the RSAT
    # module this provider imports, and shadowing one would be found ahead of the real
    # cmdlet by everything else in the session.
    'New-ADTestOUStructure',
    'New-ADTestUser',
    'New-ADTestDevice',
    'New-ADTestSecurityGroups',
    'New-ADTestServiceAccount',
    'New-ADTestEdgeCase',
    'New-ADTestGroupPolicy',
    'New-ADTestDnsZone',
    'New-ADTestPasswordPolicy',
    'Get-ADTestPasswordFromVault',

    # Okta provider components. These drop the Test infix as the Entra ones did, because Okta
    # ships no PowerShell cmdlets of its own for them to collide with.
    'New-OktaProfileAttribute',
    'New-OktaUser',
    'New-OktaGroup',
    'New-OktaGroupRule',
    'New-OktaApp',
    'New-OktaUserType',
    'New-OktaNetworkZone',
    'New-OktaPolicy',
    'New-OktaLinkedObject',
    'New-OktaTrustedOrigin',
    'New-OktaEventHook',

    # Authentik provider components. No Test infix, for the same reason as Entra and Okta:
    # Authentik ships no PowerShell cmdlets to collide with.
    'New-AuthentikGroup',
    'New-AuthentikUser',
    'New-AuthentikRole',
    'New-AuthentikApplication',
    'New-AuthentikOutpost',
    'New-AuthentikFlow',
    'New-AuthentikScopeMapping',
    'New-AuthentikEntitlement',
    'New-AuthentikPolicy',
    'New-AuthentikNotificationRule',
    'New-AuthentikBinding',
    'New-AuthentikToken',
    'New-AuthentikInvitation',

    # FreeIPA provider components. No Test infix, for the same reason as Entra and Okta: FreeIPA
    # ships no PowerShell cmdlets of its own for them to collide with.
    'New-FreeIPAGroup',
    'New-FreeIPAUser',
    'New-FreeIPAHostgroup',
    'New-FreeIPAHost',
    'New-FreeIPANetgroup',
    'New-FreeIPAHbacRule',
    'New-FreeIPASudoRule',
    'New-FreeIPARole',
    'New-FreeIPAPasswordPolicy',
    'New-FreeIPAService',
    'New-FreeIPAIdView',
    'New-FreeIPAOtpToken',
    'New-FreeIPAAutomemberRule',
    'New-FreeIPAAutomount',
    'New-FreeIPASelinuxUserMap',
    'New-FreeIPACertMapRule',
    'New-FreeIPACaAcl',
    'New-FreeIPACertificate',
    'New-FreeIPADnsZone',
    'New-FreeIPAIdentityProvider',

    # PingOne provider components. No Test infix, for the same reason as Entra, Okta and
    # Authentik: PingOne ships no PowerShell cmdlets for these names to collide with.
    'New-PingOneProfileAttribute',
    'New-PingOnePopulation',
    'New-PingOneUser',
    'New-PingOneGroup',
    'New-PingOneResource',
    'New-PingOneApplication',

    # OneLogin provider components. No Test infix, for the same reason as the other REST
    # providers: OneLogin ships no PowerShell cmdlets for these names to collide with.
    'New-OneLoginCustomAttribute',
    'New-OneLoginRole',
    'New-OneLoginGroup',
    'New-OneLoginApp',
    'New-OneLoginMapping',
    'New-OneLoginUser',
    'New-OneLoginPolicy',
    'New-OneLoginAppRule',
    'New-OneLoginApiAuthorization',
    'New-OneLoginSmartHook',
    'New-OneLoginSelfRegistration',
    'New-OneLoginMfaFactor',
    'Get-OneLoginAppCredential'
)

$ExecutionContext.SessionState.Module.OnRemove = {
    Write-Verbose 'Cleaning up TestEnvironment module'

    # The local half of every provider's disconnect, from the one copy its Disconnect command
    # uses: the FreeIPA HttpClient is disposed, the PingOne and OneLogin client secrets are
    # zeroed, and the AD server pin leaves $PSDefaultParameterValues. A provider that holds
    # something is covered by having a private Clear-<Provider>Connection; nothing is named
    # here. None of them makes a request, so the OneLogin token is not revoked: removing a
    # module should not wait on a network call, and Disconnect-TestEnvironment is the way to
    # revoke it.
    $moduleRoot = $script:TestEnvironmentModuleRoot
    $cleanups = @(Get-Command -Name 'Clear-*Connection' -CommandType Function -ErrorAction SilentlyContinue |
            Where-Object { $_.ScriptBlock.File -and $_.ScriptBlock.File.StartsWith($moduleRoot) })
    foreach ($cleanup in $cleanups) {
        try {
            & $cleanup
        } catch {
            Write-Verbose "$($cleanup.Name) did not finish: $($_.Exception.Message)"
        }
    }

    # Then every variable the module added to its scope since it was imported: what is left of
    # each connection, the runtime, and each provider's constants.
    $initial = $script:TestEnvironmentInitialVariable
    foreach ($variable in @(Get-Variable -Scope Script)) {
        if ($initial -contains $variable.Name) { continue }
        Remove-Variable -Name $variable.Name -Scope Script -Force -ErrorAction SilentlyContinue
    }
}
