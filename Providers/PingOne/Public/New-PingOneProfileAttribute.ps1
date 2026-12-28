function New-PingOneProfileAttribute {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the custom user attributes the seed needs, its ownership marker included
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('PingOneProfileAttributeResult')]
    param(
        [Parameter()]
        [string[]]$Name,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-PingOneConnection
    # Every listing below is a paged GET on this connection.
    $listing = @{ Method = 'GET'; Paginate = $true; Connection = $connection; ErrorAction = 'Stop' }

    $dataFile = Join-Path -Path (Get-PingOneDataPath) -ChildPath 'PingOneProfileAttributes.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($Name) { $rows = @($rows | Where-Object { $Name -contains $_.Name }) }

    try {
        $schema = @(Invoke-PingOneRequest @listing -Path 'schemas' |
                Where-Object { $_.name -eq 'User' })
        if (-not $schema) {
            # Every environment has exactly one user schema, but its name has changed before.
            $schema = @(Invoke-PingOneRequest @listing -Path 'schemas')
        }
        $schemaId = $schema[0].id

        $existing = @{}
        foreach ($attribute in (Invoke-PingOneRequest @listing -Path "schemas/$schemaId/attributes")) {
            $existing[[string]$attribute.name] = $attribute
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $created = [System.Collections.Generic.List[object]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()
    $errors = [System.Collections.Generic.List[string]]::new()

    foreach ($row in $rows) {
        if ($existing.ContainsKey($row.Name)) {
            # Left alone rather than replaced: replacing an attribute drops the value every
            # seeded user holds in it, which would orphan the whole directory from its marker.
            Write-Verbose "Attribute $($row.Name) already exists; leaving it as it is"
            $skipped.Add($row.Name)
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($row.Name, 'Create PingOne user attribute')) { continue }

        $body = @{
            name = $row.Name
            displayName = $row.DisplayName
            description = $row.Purpose
            type = $row.Type
            unique = [bool]::Parse($row.Unique)
            multiValued = [bool]::Parse($row.MultiValued)
            required = [bool]::Parse($row.Required)
            enabled = $true
        }

        try {
            $requestArgs = @{
                Method = 'POST'
                Path = "schemas/$schemaId/attributes"
                Body = $body
                Connection = $connection
            }
            $result = Invoke-PingOneRequest @requestArgs
            $created.Add([PSCustomObject]@{
                    PSTypeName = 'PingOneProfileAttribute'
                    Name = $row.Name
                    Id = $result.id
                    Type = $row.Type
                })
            Write-Verbose "Created attribute $($row.Name)"
        } catch {
            $errors.Add("Could not create attribute $($row.Name): $($_.Exception.Message)")
            Write-Warning "Could not create attribute $($row.Name): $($_.Exception.Message)"
        }
    }

    if ($PassThru) {
        return [PSCustomObject]@{
            PSTypeName = 'PingOneProfileAttributeResult'
            SchemaId = $schemaId
            TotalAttributes = @($rows).Count
            CreatedAttributes = $created.Count
            ExistingAttributes = $skipped.Count
            Attributes = $created.ToArray()
            Errors = $errors.ToArray()
        }
    }
}
