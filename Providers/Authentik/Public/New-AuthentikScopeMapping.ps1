function New-AuthentikScopeMapping {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded OAuth2 scope mappings and attaches them to providers
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikScopeMappingResult')]
    param(
        [Parameter()]
        [string[]]$MappingName,

        [Parameter()]
        [switch]$SkipProvider,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikScopeMappings.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($MappingName) {
        $rows = @($rows | Where-Object { $MappingName -contains $_.Name })
        $unknown = @($MappingName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikScopeMappingResult'
        TotalMappings = $rows.Count
        CreatedMappings = 0
        UpdatedMappings = 0
        ProvidersUpdated = 0
        Mappings = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type ScopeMappings @listArgs)) {
            $existingByName[[string]$existing.name] = $existing
        }

        $providerBySlug = @{}
        if (-not $SkipProvider) {
            foreach ($application in (Get-AuthentikSeededObject -Type Applications @listArgs)) {
                if ($application.provider) {
                    $providerBySlug[[string]$application.slug] = [string]$application.provider
                }
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $mappings = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.Name.Replace('-', ' ')

        if (-not $PSCmdlet.ShouldProcess($name, 'Create Authentik scope mapping')) { continue }

        try {
            $body = @{
                name = $name
                scope_name = $row.ScopeName
                description = $row.Description
                expression = $row.Expression.Replace('`n', "`n")
            }

            $mapping = $null
            if ($existingByName.ContainsKey($name)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/propertymappings/provider/scope/$($existingByName[$name].pk)/"
                    Body = $body
                    Connection = $connection
                }
                $mapping = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedMappings++
                Write-Verbose "Updated scope mapping $name"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/propertymappings/provider/scope/'
                    Body = $body
                    Connection = $connection
                }
                $mapping = Invoke-AuthentikRequest @requestArgs
                $result.CreatedMappings++
                Write-Verbose "Created scope mapping $name"
            }

            $attached = [System.Collections.Generic.List[string]]::new()
            if (-not $SkipProvider) {
                foreach ($applicationKey in @($row.Applications -split ';' | Where-Object { $_ })) {
                    $slug = '{0}-{1}' -f $marker.SlugPrefix, $applicationKey
                    if (-not $providerBySlug.ContainsKey($slug)) {
                        $message = ("Scope mapping '$name' names application '$slug', which does not exist or " +
                            'has no provider. Skipped.')
                        Add-TestStepFailure -ErrorList $result.Errors -Message $message
                        continue
                    }

                    # Only an OAuth2 provider has scope mappings. Reading it first keeps the
                    # standard openid, email and profile scopes it was created with.
                    $providerPk = $providerBySlug[$slug]
                    $provider = $null
                    try {
                        $requestArgs = @{
                            Method = 'GET'
                            Path = "/providers/oauth2/$providerPk/"
                            Connection = $connection
                        }
                        $provider = Invoke-AuthentikRequest @requestArgs
                    } catch {
                        $message = ("Scope mapping '$name' names application '$slug', whose provider is not " +
                            'OAuth2. Skipped.')
                        Add-TestStepFailure -ErrorList $result.Errors -Message $message
                        continue
                    }

                    $current = @($provider.property_mappings | ForEach-Object { [string]$_ })
                    if ($current -notcontains [string]$mapping.pk) {
                        $requestArgs = @{
                            Method = 'PATCH'
                            Path = "/providers/oauth2/$providerPk/"
                            Body = @{ property_mappings = @($current + [string]$mapping.pk) }
                            Connection = $connection
                        }
                        $null = Invoke-AuthentikRequest @requestArgs
                        $result.ProvidersUpdated++
                    }
                    $attached.Add($slug)
                }
            }

            $mappings.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikScopeMapping'
                    Id = [string]$mapping.pk
                    Key = $row.Name
                    Name = $name
                    ScopeName = $row.ScopeName
                    Applications = $attached.ToArray()
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to create scope mapping '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikScopeMappingNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Mappings = $mappings.ToArray()

    Write-Verbose ("Scope mappings: $($result.CreatedMappings) created, $($result.UpdatedMappings) updated, " +
        "$($result.ProvidersUpdated) providers updated, $($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
