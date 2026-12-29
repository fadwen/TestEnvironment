function Select-EntraLiveObject {
    <#
    .SYNOPSIS
        Leaves out the listed objects that were deleted a moment ago

    .DESCRIPTION
        Entra goes on listing an object for a while after it was deleted, for some seconds as a rule and
        sometimes for minutes. A seed step that reuses such an object ends without an error, and the object
        is gone. This asks Graph about each listed object in another way, and passes on those that exist.

        Three answers decide, the cheap ones first, because a seed lists a few hundred users several times:

        1. The recycle bin, for what was deleted in the last hour. What is in it is deleted, whatever
           another copy of the directory still says. Devices have no recycle bin.
        2. The other objects by id, a thousand to a request. Those it returns exist.
        3. What that leaves out, one by one. It was deleted for good, or it was made a moment ago, and Graph
           can answer 404 for either. So a 404 is asked about again after 5 and 10 seconds, and only an
           object that is still not there is left out.

        A read that is refused, or that fails in another way, does not show that an object is gone. The
        object is passed on as it was listed, and a warning says why it could not be checked.

        For some 10 seconds after a deletion all three can still answer as if nothing had happened.

    .PARAMETER InputObject
        The listed objects, each with an id

    .PARAMETER Type
        What they are

    .PARAMETER Connection
        Connection to use instead of the module's active one

    .INPUTS
        None.

    .OUTPUTS
        System.Object. The objects that exist, unchanged and in the same order.

    .EXAMPLE
        Select-EntraLiveObject -InputObject $listed -Type Users

        Emits the listed users that were not deleted.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$InputObject,

        [Parameter(Mandatory)]
        [ValidateSet('Users', 'Groups', 'Devices', 'Applications')]
        [string]$Type,

        [Parameter()]
        [hashtable]$Connection
    )

    if ($InputObject.Count -eq 0) { return }
    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-EntraConnection }

    $graphType = @{ Users = 'user'; Groups = 'group'; Devices = 'device'; Applications = 'application' }[$Type]
    $label = $Type.ToLowerInvariant()
    $ordinal = [System.StringComparer]::OrdinalIgnoreCase
    $deleted = [System.Collections.Generic.HashSet[string]]::new($ordinal)

    if ($Type -ne 'Devices') {
        $since = [System.DateTime]::UtcNow.AddHours(-1).ToString(
            'yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        $binArgs = @{
            Method = 'GET'
            Path = "/directory/deletedItems/microsoft.graph.$graphType"
            Connection = $activeConnection
            Paginate = $true
            ConsistencyLevel = $true
            Query = @{ '$filter' = "deletedDateTime ge $since"; '$count' = 'true'; '$select' = 'id' }
            ErrorAction = 'Stop'
        }
        try {
            foreach ($item in @(Invoke-EntraRequest @binArgs)) { $null = $deleted.Add([string]$item.id) }
        } catch {
            Write-Warning ("Could not read which $label were deleted in the last hour, so one that Entra still " +
                "lists may be reused: $(Get-TestErrorMessage -ErrorRecord $_)")
        }
    }

    $alive = [System.Collections.Generic.HashSet[string]]::new($ordinal)
    $unsettled = @($InputObject | ForEach-Object { [string]$_.id } | Where-Object { -not $deleted.Contains($_) })
    for ($start = 0; $start -lt $unsettled.Count; $start += 1000) {
        $chunk = @($unsettled[$start..([Math]::Min($start + 999, $unsettled.Count - 1))])
        $idArgs = @{
            Method = 'POST'
            Path = '/directoryObjects/getByIds'
            Connection = $activeConnection
            Body = @{ ids = $chunk; types = @($graphType) }
            ErrorAction = 'Stop'
        }
        try {
            foreach ($item in @((Invoke-EntraRequest @idArgs).value)) {
                if ($null -ne $item) { $null = $alive.Add([string]$item.id) }
            }
        } catch {
            # The objects are asked for one by one below, which gives the reason if it lasts.
            Write-Verbose "Could not read $($chunk.Count) $label by id at once: $(Get-TestErrorMessage -ErrorRecord $_)"
        }
    }

    foreach ($seconds in 0, 5, 10) {
        $unsettled = @($unsettled | Where-Object { -not $alive.Contains($_) })
        if ($unsettled.Count -eq 0) { break }
        if ($seconds -gt 0) { Start-Sleep -Seconds $seconds }

        $requests = @(foreach ($id in $unsettled) {
                [PSCustomObject]@{ Reference = $id; Method = 'GET'; Url = "/$label/${id}?`$select=id"; Body = $null }
            })
        $refused = [System.Collections.Generic.List[string]]::new()
        foreach ($answer in @(Invoke-EntraBatch -Request $requests -Connection $activeConnection)) {
            if ($answer.Success) {
                $null = $alive.Add([string]$answer.Reference)
            } elseif ($answer.Status -ne 404) {
                $null = $alive.Add([string]$answer.Reference)
                $refused.Add([string]$answer.Error)
            }
        }
        if ($refused.Count -gt 0) {
            Write-Warning ("Could not check whether $($refused.Count) of the listed $label still exist, so they " +
                "are taken for existing ones: $($refused[0])")
        }
    }

    $live = @($InputObject | Where-Object { $alive.Contains([string]$_.id) })
    if ($live.Count -lt $InputObject.Count) {
        Write-Verbose "$($InputObject.Count - $live.Count) of the $($InputObject.Count) listed $label were deleted"
    }
    $live
}
