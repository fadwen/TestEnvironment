function New-AuthentikEntitlement {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded application entitlements from Data\AuthentikEntitlements.csv
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikEntitlementResult')]
    param(
        [Parameter()]
        [string[]]$EntitlementName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikEntitlements.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
    $keyOf = { param($row) '{0}/{1}' -f $row.Application, $row.Name }

    if ($EntitlementName) {
        $rows = @($rows | Where-Object { $EntitlementName -contains (& $keyOf $_) })
        $unknown = @($EntitlementName | Where-Object { @($rows | ForEach-Object { & $keyOf $_ }) -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikEntitlementResult'
        TotalEntitlements = $rows.Count
        CreatedEntitlements = 0
        UpdatedEntitlements = 0
        Entitlements = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $applicationBySlug = @{}
        foreach ($application in (Get-AuthentikSeededObject -Type Applications @listArgs)) {
            $applicationBySlug[[string]$application.slug] = $application
        }

        $existingByKey = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Entitlements @listArgs)) {
            if ($existing.attributes.PSObject.Properties['labKey']) {
                $existingByKey[[string]$existing.attributes.labKey] = $existing
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $entitlements = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $key = & $keyOf $row
        $name = '{0}{1}' -f $marker.Prefix, $row.Name
        $slug = '{0}-{1}' -f $marker.SlugPrefix, $row.Application

        $action = if ($existingByKey.ContainsKey($key)) { 'update' } else { 'create' }
        if (-not $PSCmdlet.ShouldProcess("$name on $slug", 'Create Authentik application entitlement')) {
            continue
        }

        try {
            if (-not $applicationBySlug.ContainsKey($slug)) {
                $message = ("Entitlement '$key' belongs to application '$slug', which does not exist, or is " +
                    'not one the seed may use. Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }
            $application = $applicationBySlug[$slug]

            $attributes = [ordered]@{}
            $attributes[$marker.Attribute] = $marker.Tag
            $attributes['labKey'] = $key

            $body = @{
                name = $name
                app = [string]$application.pk
                attributes = $attributes
            }

            $entitlement = $null
            if ($existingByKey.ContainsKey($key)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/core/application_entitlements/$($existingByKey[$key].pbm_uuid)/"
                    Body = $body
                    Connection = $connection
                }
                $entitlement = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedEntitlements++
                Write-Verbose "Updated entitlement $key"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/core/application_entitlements/'
                    Body = $body
                    Connection = $connection
                }
                $entitlement = Invoke-AuthentikRequest @requestArgs
                $result.CreatedEntitlements++
                Write-Verbose "Created entitlement $key"
            }

            $entitlements.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikEntitlement'
                    PbmUuid = [string]$entitlement.pbm_uuid
                    Key = $key
                    Name = $name
                    Application = $slug
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action entitlement '$key': $($_.Exception.Message)"
                ErrorId = 'AuthentikEntitlementNotCreated'
                TargetObject = $key
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Entitlements = $entitlements.ToArray()

    Write-Verbose ("Entitlements: $($result.CreatedEntitlements) created, " +
        "$($result.UpdatedEntitlements) updated, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
