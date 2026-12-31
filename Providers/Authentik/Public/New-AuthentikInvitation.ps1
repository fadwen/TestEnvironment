function New-AuthentikInvitation {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded enrolment invitations from Data\AuthentikInvitations.csv
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikInvitationResult')]
    param(
        [Parameter()]
        [string[]]$InvitationName,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikInvitations.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($InvitationName) {
        $rows = @($rows | Where-Object { $InvitationName -contains $_.Name })
        $unknown = @($InvitationName | Where-Object { $rows.Name -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikInvitationResult'
        TotalInvitations = $rows.Count
        CreatedInvitations = 0
        UpdatedInvitations = 0
        Invitations = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $existingByName = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Invitations @listArgs)) {
            $existingByName[[string]$existing.name] = $existing
        }

        # An invitation tied to a flow can be redeemed only through that flow. The seeded flows
        # are resolved by the slug the flows file gives them, so the CSV never sees a UUID.
        $flowPkByKey = @{}
        if (@($rows | Where-Object { $_.Flow }).Count -gt 0) {
            $flowFile = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikFlows.csv'
            $flowRows = @(Import-Csv -LiteralPath $flowFile -Encoding UTF8)
            $seededFlows = @(Get-AuthentikSeededObject -Type Flows @listArgs)
            foreach ($flowRow in $flowRows) {
                $slug = '{0}-{1}' -f $marker.SlugPrefix, $flowRow.Slug
                $match = @($seededFlows | Where-Object { $_.slug -eq $slug })
                if ($match.Count -gt 0) { $flowPkByKey[$flowRow.Name] = [string]$match[0].pk }
            }
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $invitations = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $name = '{0}-{1}' -f $marker.SlugPrefix, $row.Name
        $action = if ($existingByName.ContainsKey($name)) { 'update' } else { 'create' }

        if (-not $PSCmdlet.ShouldProcess($name, 'Create Authentik invitation')) { continue }

        try {
            $fixedData = ConvertFrom-AuthentikSetting -Text $row.FixedData
            $fixedData[$marker.Attribute] = $marker.Tag

            $expires = [DateTimeOffset]::UtcNow.AddDays([int]$row.ExpiresInDays)
            $body = @{
                name = $name
                expires = $expires.ToString('o')
                single_use = ($row.SingleUse -eq 'TRUE')
                fixed_data = $fixedData
            }
            # Named in an update only when the seeded flow is there. A PATCH without it leaves the invitation
            # with the flow it has, which is the narrower outcome: an invitation is a credential, and one
            # that somebody tied to a flow is not opened to every flow by a run of the seed.
            $flow = $null
            if ($row.Flow -and $flowPkByKey.ContainsKey($row.Flow)) {
                $body.flow = $flowPkByKey[$row.Flow]
                $flow = $row.Flow
            }

            $invitation = $null
            if ($existingByName.ContainsKey($name)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/stages/invitation/invitations/$($existingByName[$name].pk)/"
                    Body = $body
                    Connection = $connection
                }
                $invitation = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedInvitations++
                Write-Verbose "Updated invitation $name"
            } else {
                $requestArgs = @{
                    Method = 'POST'
                    Path = '/stages/invitation/invitations/'
                    Body = $body
                    Connection = $connection
                }
                $invitation = Invoke-AuthentikRequest @requestArgs
                $result.CreatedInvitations++
                Write-Verbose "Created invitation $name"
            }

            # Read from the answer, for the result and for the message below alike.
            $keptFlow = $invitation.PSObject.Properties['flow']
            if (-not $flow -and $null -ne $keptFlow -and $keptFlow.Value) { $flow = [string]$keptFlow.Value }

            $invitations.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikInvitation'
                    Id = [string]$invitation.pk
                    Key = $row.Name
                    Name = $name
                    Expires = $expires.UtcDateTime
                    SingleUse = ($row.SingleUse -eq 'TRUE')
                    Flow = $flow
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action invitation '$name': $($_.Exception.Message)"
                ErrorId = 'AuthentikInvitationNotCreated'
                TargetObject = $name
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
            continue
        }

        # Said once the invitation stands, because what is left depends on the answer.
        if ($row.Flow -and -not $flowPkByKey.ContainsKey($row.Flow)) {
            $outcome = if ($flow) { 'It keeps the flow it had.' } else { 'It can be redeemed through any flow.' }
            $message = "Invitation '$name' is tied to flow '$($row.Flow)', which does not exist. $outcome"
            Add-TestStepFailure -ErrorList $result.Errors -Message $message
        }
    }

    $result.Invitations = $invitations.ToArray()

    Write-Verbose ("Invitations: $($result.CreatedInvitations) created, $($result.UpdatedInvitations) updated, " +
        "$($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
