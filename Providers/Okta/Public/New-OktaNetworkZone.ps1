function New-OktaNetworkZone {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded network zones that policies condition on
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaNetworkZoneResult')]
    param(
        [Parameter()]
        [string[]]$ZoneName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaNetworkZones.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($ZoneName) {
        $rows = @($rows | Where-Object { $ZoneName -contains $_.Name })
        $unknown = @($ZoneName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No network zone definition for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaNetworkZoneResult'
        TotalZones = $rows.Count
        CreatedZones = 0
        ExistingZones = 0
        Zones = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    try {
        $requestArgs = @{
            Method = 'GET'
            Path = '/api/v1/zones'
            Query = @{ limit = 200 }
            Paginate = $true
            ErrorAction = 'Stop'
        }
        $existingZones = @(Invoke-OktaRequest @requestArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $zones = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}-{1}' -f $connection.Prefix, $row.Name

        if (-not $PSCmdlet.ShouldProcess($name, "Create Okta network zone ($($row.Usage))")) { continue }

        try {
            $proofArgs = @{ Type = 'NetworkZones'; Connection = $connection }
            $existing = Select-OktaSeededObject -Name $name -Existing $existingZones @proofArgs

            if ($null -ne $existing) {
                $zone = $existing
                $result.ExistingZones++
                Write-Verbose "Reusing network zone $name"
            } else {
                # A CIDR and a bare range are different gateway types, and Okta rejects the
                # wrong one, so the shape is inferred from the value rather than configured.
                $gateways = @(
                    foreach ($value in @($row.Gateways -split ';' | Where-Object { $_ })) {
                        @{ type = $(if ($value -like '*-*') { 'RANGE' } else { 'CIDR' }); value = $value }
                    }
                )

                $body = [ordered]@{
                    type = $row.Type
                    name = $name
                    status = 'ACTIVE'
                    usage = $row.Usage
                    gateways = $gateways
                }

                $zone = Invoke-OktaRequest -Method POST -Path '/api/v1/zones' -Body $body
                $result.CreatedZones++
                Write-Verbose "Created network zone $name"
            }

            $zones.Add([PSCustomObject]@{
                    PSTypeName = 'OktaNetworkZone'
                    Id = $zone.id
                    Key = $row.Name
                    Name = $name
                    Usage = $row.Usage
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to create network zone '$name': $($_.Exception.Message)"
                ErrorId = 'OktaNetworkZoneNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Zones = $zones.ToArray()

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
