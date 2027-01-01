function New-OktaTrustedOrigin {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded trusted origins
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaTrustedOriginResult')]
    param(
        [Parameter()]
        [string[]]$OriginName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaTrustedOrigins.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($OriginName) {
        $rows = @($rows | Where-Object { $OriginName -contains $_.Name })
        $unknown = @($OriginName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No trusted origin definition for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaTrustedOriginResult'
        TotalOrigins = $rows.Count
        CreatedOrigins = 0
        ExistingOrigins = 0
        Origins = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    try {
        $requestArgs = @{
            Method = 'GET'
            Path = '/api/v1/trustedOrigins'
            Query = @{ limit = 200 }
            Paginate = $true
            ErrorAction = 'Stop'
        }
        $existingOrigins = @(Invoke-OktaRequest @requestArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $origins = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}-{1}' -f $connection.Prefix, $row.Name

        if (-not $PSCmdlet.ShouldProcess($name, 'Create Okta trusted origin')) { continue }

        try {
            $proofArgs = @{ Type = 'TrustedOrigins'; Connection = $connection }
            $existing = Select-OktaSeededObject -Name $name -Existing $existingOrigins @proofArgs

            if ($null -ne $existing) {
                $origin = $existing
                $result.ExistingOrigins++
                Write-Verbose "Reusing trusted origin $name"
            } else {
                $scopes = @(
                    foreach ($scope in @($row.Scopes -split ';' | Where-Object { $_ })) {
                        @{ type = $scope }
                    }
                )

                $origin = Invoke-OktaRequest -Method POST -Path '/api/v1/trustedOrigins' -Body @{
                    name = $name
                    origin = $row.Origin
                    scopes = $scopes
                }
                $result.CreatedOrigins++
                Write-Verbose "Created trusted origin $name"
            }

            $origins.Add([PSCustomObject]@{
                    PSTypeName = 'OktaTrustedOrigin'
                    Id = $origin.id
                    Key = $row.Name
                    Name = $name
                    Origin = $row.Origin
                    Scopes = @($row.Scopes -split ';' | Where-Object { $_ })
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to create trusted origin '$name': $($_.Exception.Message)"
                ErrorId = 'OktaTrustedOriginNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Origins = $origins.ToArray()

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
