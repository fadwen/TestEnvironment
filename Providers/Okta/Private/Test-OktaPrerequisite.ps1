function Test-OktaPrerequisite {
    <#
    .SYNOPSIS
        Verifies that the module can do what it is about to be asked to do

    .DESCRIPTION
        Checks the things that are cheap to check and expensive to discover halfway through a
        seed run: an established connection, reachable data files, and enough licence
        headroom for the users about to be created.

        Every failure is collected before any is reported, so a first run against a fresh
        tenant tells you about all of the problems at once rather than one per attempt.

    .PARAMETER CheckDataFiles
        Also verify that the CSV seed files exist

    .PARAMETER RequiredUserSlots
        Also verify that this many user slots are free under the tenant's active user limit

    .PARAMETER ActiveUserLimit
        The tenant's active user ceiling, used with -RequiredUserSlots

    .INPUTS
        None.

    .OUTPUTS
        Boolean indicating whether all prerequisites are met

    .EXAMPLE
        if (-not (Test-OktaPrerequisite -CheckDataFiles -RequiredUserSlots 8)) {
            throw 'Prerequisites not met'
        }

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [switch]$CheckDataFiles,

        [Parameter()]
        [int]$RequiredUserSlots = 0,

        [Parameter()]
        [int]$ActiveUserLimit = 10
    )

    $issues = [System.Collections.Generic.List[string]]::new()

    $connection = Get-OktaConnection -AllowNone
    if (-not $connection) {
        $issues.Add('Not connected to Okta. Run Connect-TestEnvironment -Provider Okta first.')
    }

    if ($CheckDataFiles) {
        try {
            $dataPath = Get-OktaDataPath
            $requiredFiles = @(
                'OktaUsers.csv', 'OktaGroups.csv', 'OktaGroupRules.csv', 'OktaProfileAttributes.csv',
                'OktaApps.csv', 'OktaUserTypes.csv', 'OktaNetworkZones.csv',
                'OktaPolicies.csv', 'OktaLinkedObjects.csv', 'OktaTrustedOrigins.csv',
                'OktaEventHooks.csv')

            foreach ($file in $requiredFiles) {
                $filePath = Join-Path -Path $dataPath -ChildPath $file
                if (-not (Test-Path -LiteralPath $filePath)) {
                    $issues.Add("Required data file missing: $filePath")
                }
            }
        } catch {
            $issues.Add("Data path validation failed: $($_.Exception.Message)")
        }
    }

    if ($connection -and $RequiredUserSlots -gt 0) {
        try {
            # AvailableForSeed, not Available. Users this module already created are updated
            # rather than duplicated, so they need no new slot. Checking Available instead made
            # the module refuse to re-run against the environment it had just built.
            $headroom = Get-OktaUserHeadroom -ActiveUserLimit $ActiveUserLimit
            if ($headroom.AvailableForSeed -lt $RequiredUserSlots) {
                $reuse = if ($headroom.SeededInUse -gt 0) {
                    " ($($headroom.SeededInUse) of them already seeded and reusable)"
                } else { '' }

                $issues.Add("The tenant holds $($headroom.InUse) of its $($headroom.Limit) active " +
                    "users$reuse, leaving room for $($headroom.AvailableForSeed). Seeding needs " +
                    "$RequiredUserSlots. Remove users, lower -UserCount, or raise " +
                    '-ActiveUserLimit if this tenant is not on the Integrator Free Plan.')
            }
        } catch {
            $issues.Add("Could not read the tenant's current user count: $($_.Exception.Message)")
        }
    }

    if ($issues.Count -gt 0) {
        foreach ($issue in $issues) { Write-Error $issue }
        return $false
    }

    return $true
}
