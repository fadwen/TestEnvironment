function New-AuthentikOutpost {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded outposts, carrying the seeded providers
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikOutpostResult')]
    param(
        [Parameter()]
        [string[]]$OutpostName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikOutposts.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($OutpostName) {
        $rows = @($rows | Where-Object { $OutpostName -contains $_.Name })
        $unknown = @($OutpostName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikOutpostResult'
        TotalOutposts = $rows.Count
        CreatedOutposts = 0
        UpdatedOutposts = 0
        Outposts = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Outposts @listArgs)) {
            $existingByName[[string]$existing.name] = $existing
        }

        # Each application's provider, with the type the outpost list reports, so a provider of
        # the wrong kind is caught before the API refuses it less clearly.
        $providerBySlug = @{}
        foreach ($application in (Get-AuthentikSeededObject -Type Applications @listArgs)) {
            if ($application.provider) {
                $component = ''
                if ($application.provider_obj) { $component = [string]$application.provider_obj.component }
                $providerBySlug[[string]$application.slug] = @{
                    Pk = [int]$application.provider
                    Component = $component
                }
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $componentOfType = @{
        proxy = 'ak-provider-proxy-form'
        ldap = 'ak-provider-ldap-form'
        radius = 'ak-provider-radius-form'
        rac = 'ak-provider-rac-form'
    }

    $outposts = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}{1}' -f $marker.Prefix, $row.Name

        $action = if ($existingByName.ContainsKey($name)) { 'update' } else { 'create' }
        if (-not $PSCmdlet.ShouldProcess($name, "Create Authentik $($row.Type) outpost")) { continue }

        try {
            $providers = [System.Collections.Generic.List[int]]::new()
            $carried = [System.Collections.Generic.List[string]]::new()
            foreach ($applicationKey in @($row.Applications -split ';' | Where-Object { $_ })) {
                $slug = '{0}-{1}' -f $marker.SlugPrefix, $applicationKey
                if (-not $providerBySlug.ContainsKey($slug)) {
                    $message = ("Outpost '$name' names application '$slug', which does not exist, is not one " +
                        'the seed may use, or has no provider. Skipped.')
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                    continue
                }
                $provider = $providerBySlug[$slug]
                if ($provider.Component -and $componentOfType.ContainsKey($row.Type) -and
                    $provider.Component -ne $componentOfType[$row.Type]) {
                    $message = ("Outpost '$name' is a $($row.Type) outpost and cannot carry the provider of " +
                        "'$slug'. Skipped.")
                    Add-TestStepFailure -ErrorList $result.Errors -Message $message
                    continue
                }
                $providers.Add($provider.Pk)
                $carried.Add($slug)
            }

            $body = @{
                name = $name
                type = $row.Type
                providers = $providers.ToArray()
                config = @{ authentik_host = $connection.BaseUrl; log_level = 'info' }
            }

            $outpost = $null
            if ($existingByName.ContainsKey($name)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/outposts/instances/$($existingByName[$name].pk)/"
                    Body = $body
                    Connection = $connection
                }
                $outpost = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedOutposts++
                Write-Verbose "Updated outpost $name"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/outposts/instances/'
                    Body = $body
                    Connection = $connection
                }
                $outpost = Invoke-AuthentikRequest @requestArgs
                $result.CreatedOutposts++
                Write-Verbose "Created outpost $name"
            }

            $outposts.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikOutpost'
                    Id = [string]$outpost.pk
                    Key = $row.Name
                    Name = $name
                    Type = $row.Type
                    Applications = $carried.ToArray()
                    Deployed = $false
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action outpost '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikOutpostNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Outposts = $outposts.ToArray()

    Write-Verbose ("Outposts: $($result.CreatedOutposts) created, $($result.UpdatedOutposts) updated, " +
        "$($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
