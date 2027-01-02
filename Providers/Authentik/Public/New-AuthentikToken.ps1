function New-AuthentikToken {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Creates the seeded user tokens from Data\AuthentikTokens.csv
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType('AuthentikTokenResult')]
    param(
        [Parameter()]
        [string[]]$Identifier,

        [Parameter()]
        [switch]$PassThru
    )

    $connection = Get-AuthentikConnection
    $marker = Get-AuthentikSeedMarker -Connection $connection

    $csvPath = Join-Path -Path (Get-AuthentikDataPath) -ChildPath 'AuthentikTokens.csv'
    $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

    if ($Identifier) {
        $rows = @($rows | Where-Object { $Identifier -contains $_.Identifier })
        $unknown = @($Identifier | Where-Object { $rows.Identifier -notcontains $_ })
        if ($unknown) { throw "No definition in $csvPath for: $($unknown -join ', ')" }
    }

    $result = [PSCustomObject]@{
        PSTypeName = 'AuthentikTokenResult'
        TotalTokens = $rows.Count
        CreatedTokens = 0
        UpdatedTokens = 0
        Tokens = @()
        Errors = [System.Collections.Generic.List[string]]::new()
    }
    # Written last, after the result: under an error preference of Stop the first of them ends the step.
    $passOn = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()

    $listArgs = @{ Connection = $connection; ErrorAction = 'Stop' }
    try {
        $userByName = @{}
        foreach ($user in (Get-AuthentikSeededObject -Type Users @listArgs)) {
            $userByName[[string]$user.username] = $user
        }

        $existingByIdentifier = @{}
        foreach ($existing in (Get-AuthentikSeededObject -Type Tokens @listArgs)) {
            $existingByIdentifier[[string]$existing.identifier] = $existing
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $tokens = [System.Collections.Generic.List[object]]::new()

    foreach ($row in $rows) {
        $tokenIdentifier = '{0}-{1}' -f $marker.SlugPrefix, $row.Identifier

        $action = if ($existingByIdentifier.ContainsKey($tokenIdentifier)) { 'update' } else { 'create' }
        if (-not $PSCmdlet.ShouldProcess("$tokenIdentifier for $($row.User)", 'Create Authentik token')) {
            continue
        }

        try {
            if (-not $userByName.ContainsKey($row.User)) {
                $message = ("Token '$tokenIdentifier' belongs to user '$($row.User)', which does not exist, " +
                    'or is not one the seed may use. Skipped.')
                Add-TestStepFailure -ErrorList $result.Errors -Message $message
                continue
            }

            $expires = $null
            $body = @{
                identifier = $tokenIdentifier
                intent = $row.Intent
                user = [int]$userByName[$row.User].pk
                description = $row.Description
                expiring = $false
            }
            # Minutes, not days: an instance caps an app password at its default token
            # duration, thirty minutes out of the box, and refuses anything longer. An API
            # token's expiry is set by the server whatever is sent, so only the app passwords
            # carry one here.
            if ($row.ExpiresInMinutes -match '^-?\d+$') {
                $expires = [DateTimeOffset]::UtcNow.AddMinutes([int]$row.ExpiresInMinutes)
                $body.expiring = $true
                $body.expires = $expires.ToString('o')
            }

            # The response is discarded on purpose: it never carries the secret, and nothing
            # here needs the object back.
            if ($existingByIdentifier.ContainsKey($tokenIdentifier)) {
                $requestArgs = @{
                    Method = 'PATCH'
                    Path = "/core/tokens/$tokenIdentifier/"
                    Body = $body
                    Connection = $connection
                }
                $null = Invoke-AuthentikRequest @requestArgs
                $result.UpdatedTokens++
                Write-Verbose "Updated token $tokenIdentifier"
            } else {
                $requestArgs = @{ Method = 'POST'; Path = '/core/tokens/'; Body = $body; Connection = $connection }
                $null = Invoke-AuthentikRequest @requestArgs
                $result.CreatedTokens++
                Write-Verbose "Created token $tokenIdentifier"
            }

            $tokens.Add([PSCustomObject]@{
                    PSTypeName = 'AuthentikToken'
                    Identifier = $tokenIdentifier
                    Key = $row.Identifier
                    User = $row.User
                    Intent = $row.Intent
                    Expires = $(if ($expires) { $expires.UtcDateTime } else { $null })
                    Expired = ($null -ne $expires -and $expires -lt [DateTimeOffset]::UtcNow)
                })
        } catch {
            $errorArgs = @{
                Message = "Failed to $action token '$tokenIdentifier': $($_.Exception.Message)"
                ErrorId = 'AuthentikTokenNotCreated'
                TargetObject = $tokenIdentifier
                InnerException = $_.Exception
            }
            Add-TestStepError -ErrorList $result.Errors -RecordList $passOn @errorArgs
        }
    }

    $result.Tokens = $tokens.ToArray()

    Write-Verbose ("Tokens: $($result.CreatedTokens) created, $($result.UpdatedTokens) updated, " +
        "$($result.Errors.Count) problems")

    if ($PassThru) { Complete-TestResult -Result $result }
    foreach ($errorRecord in $passOn) { $PSCmdlet.WriteError($errorRecord) }
}
