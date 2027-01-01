function New-OktaEventHook {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded event hooks
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('OktaEventHookResult')]
    param(
        [Parameter()]
        [string[]]$HookName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-OktaConnection

    $dataFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaEventHooks.csv'
    $rows = @(Import-Csv -LiteralPath $dataFile -Encoding UTF8)
    if ($HookName) {
        $rows = @($rows | Where-Object { $HookName -contains $_.Name })
        $unknown = @($HookName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No event hook definition for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'OktaEventHookResult'
        TotalHooks = $rows.Count
        CreatedHooks = 0
        ExistingHooks = 0
        Hooks = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written once the result is out: under -ErrorAction Stop an error ends the function where it is written.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    try {
        $requestArgs = @{
            Method = 'GET'
            Path = '/api/v1/eventHooks'
            Query = @{ limit = 200 }
            Paginate = $true
            ErrorAction = 'Stop'
        }
        $existingHooks = @(Invoke-OktaRequest @requestArgs)
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    $hooks = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}-{1}' -f $connection.Prefix, $row.Name

        if (-not $PSCmdlet.ShouldProcess($name, 'Create Okta event hook')) { continue }

        try {
            $proofArgs = @{ Type = 'EventHooks'; Connection = $connection }
            $existing = Select-OktaSeededObject -Name $name -Existing $existingHooks @proofArgs

            if ($null -ne $existing) {
                $hook = $existing
                $result.ExistingHooks++
                Write-Verbose "Reusing event hook $name"
            } else {
                $events = @($row.Events -split ';' | Where-Object { $_ })

                $hook = Invoke-OktaRequest -Method POST -Path '/api/v1/eventHooks' -Body @{
                    name = $name
                    events = @{ type = 'EVENT_TYPE'; items = $events }
                    channel = @{
                        type = 'HTTP'
                        version = '1.0.0'
                        config = @{ uri = $row.Uri }
                    }
                }
                $result.CreatedHooks++
                Write-Verbose "Created event hook $name"
            }

            $hooks.Add([PSCustomObject]@{
                    PSTypeName = 'OktaEventHook'
                    Id = $hook.id
                    Key = $row.Name
                    Name = $name
                    Uri = $row.Uri
                    Status = $hook.status
                    Events = @($row.Events -split ';' | Where-Object { $_ })
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to create event hook '$name': $($_.Exception.Message)"
                ErrorId = 'OktaEventHookNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Hooks = $hooks.ToArray()

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
