function Invoke-ADTestTransientRetry {
    <#
    .SYNOPSIS
    Runs a batch once more for the rows that lost their directory connection.

    .DESCRIPTION
    The user and device steps create their objects in background jobs, and a job reports a row it
    could not finish as a message. When the message says that the connection to the directory was
    lost, the row was not refused and is worth one more attempt. This function picks those rows
    out, waits, and runs the job's own script block again for them, in this session and one after
    another, so the retry cannot drift from what the job does.

    A message about anything else is passed on unchanged, and so is one that names no row.

    .PARAMETER Message
    The messages the batches of the step reported.

    .PARAMETER Kind
    What the batch creates: User, Manager or Device. It decides which messages name a row that
    the script block can do again.

    .PARAMETER Row
    Every row of the step.

    .PARAMETER NameProperty
    The property of a row that its messages name it by.

    .PARAMETER ScriptBlock
    The script block of the job. Its first parameter takes the rows.

    .PARAMETER ArgumentList
    The arguments of the script block after the rows.

    .PARAMETER DelaySeconds
    How long to wait before the attempt.

    .EXAMPLE
    $retryArgs = @{
        Message = $errors
        Kind = 'User'
        Row = $users
        NameProperty = 'Name'
        ScriptBlock = $createUsers
        ArgumentList = $jobArguments
    }
    $retry = Invoke-ADTestTransientRetry @retryArgs

    Runs the user batch again for the users whose creation lost its connection.

    .INPUTS
    None.

    .OUTPUTS
    TestEnvironment.ADTransientRetry. Retried is the number of rows attempted again, Result is what
    the script block returned for them or $null, and Errors is every message that still stands.
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironment.ADTransientRetry')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$Message,

        [Parameter(Mandatory)]
        [ValidateSet('User', 'Manager', 'Device')]
        [string]$Kind,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Row,

        [Parameter(Mandatory)]
        [string]$NameProperty,

        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock,

        [Parameter()]
        [object[]]$ArgumentList = @(),

        [Parameter()]
        [ValidateRange(0, 60)]
        [int]$DelaySeconds = 5
    )

    $subject = @{
        User = 'User creation error'
        Manager = 'Manager assignment error'
        Device = 'Device creation error|OU check error|Managed by error'
    }[$Kind]
    $transient = 'transient condition|connection to the directory.*was unavailable|' +
    'server is not operational|RPC server is unavailable|unable to contact the server|' +
    'unable to find a default server'

    $standing = [System.Collections.Generic.List[string]]::new()
    $lostNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $knownNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Row) {
        $null = $knownNames.Add([string]$item.$NameProperty)
    }

    foreach ($entry in $Message) {
        $named = [regex]::Match($entry, "^(?:$subject) for ([^:]+): ")
        if ($named.Success -and $entry -match $transient -and $knownNames.Contains($named.Groups[1].Value)) {
            $null = $lostNames.Add($named.Groups[1].Value)
        } else {
            $standing.Add($entry)
        }
    }

    $result = $null
    if ($lostNames.Count -gt 0) {
        $lostRows = @($Row | Where-Object { $lostNames.Contains([string]$_.$NameProperty) })
        Write-TestMessage -Type Info -Message ("Trying $($lostRows.Count) $($Kind.ToLowerInvariant()) row(s) " +
            'once more after a lost directory connection...')
        Start-Sleep -Seconds $DelaySeconds

        # The rows were approved before the jobs got them, and a job has no -Confirm of the caller. In this
        # session the cmdlets of the block would inherit it and ask about each row again.
        $ConfirmPreference = 'None'
        $result = & $ScriptBlock $lostRows @ArgumentList
        $batchErrorArgs = @{ Kind = $Kind; JobName = 'retry'; State = 'Completed'; Result = $result }
        foreach ($entry in @(Get-ADTestBatchError @batchErrorArgs)) {
            $standing.Add($entry)
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'TestEnvironment.ADTransientRetry'
        Retried = $lostNames.Count
        Result = $result
        Errors = $standing.ToArray()
    }
}
