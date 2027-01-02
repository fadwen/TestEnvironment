function Request-ADTestNewRow {
    <#
    .SYNOPSIS
    Requests approval for each seed row that is not in the directory yet.

    .DESCRIPTION
    The user and device steps create their objects in background jobs, and a job can neither ask for
    confirmation nor write a What if line that names the object. This runs before the jobs start. It reads
    which objects of the rows exist, with one search for each hundred rows, and asks ShouldProcess about
    each of the others. The steps send the approved rows only, so a preview starts no job.

    The searches cover the whole domain, as the check in the job does, because a name that is taken
    anywhere is not free. A search that fails ends the function: a row taken for new by mistake would be
    previewed, or asked about, as one to create.

    .PARAMETER Row
    The rows of the step: with Name and SamAccountName for a user, with DeviceName for a computer.

    .PARAMETER ObjectClass
    What the rows describe. A user is looked up by sAMAccountName and a computer by its name.

    .PARAMETER Prefix
    What the step puts in front of a DeviceName.

    .EXAMPLE
    $newUsers = Request-ADTestNewRow -Row $users -ObjectClass user
    $newUsers.Approved

    Asks about each user that does not exist, and gives the rows of those to create.

    .INPUTS
    None.

    .OUTPUTS
    ADTestNewRow. Approved is the rows to create, Existing the ones whose object is there, and Declined the
    ones that were refused at the prompt. A preview approves and declines none.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ADTestNewRow')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Row,

        [Parameter(Mandatory)]
        [ValidateSet('user', 'computer')]
        [string]$ObjectClass,

        [Parameter()]
        [string]$Prefix = ''
    )

    $isUser = $ObjectClass -eq 'user'
    $attribute = if ($isUser) { 'SamAccountName' } else { 'Name' }
    $keys = @(foreach ($item in $Row) {
            if ($isUser) { [string]$item.SamAccountName } else { "$Prefix$($item.DeviceName)" }
        })

    $taken = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    try {
        for ($start = 0; $start -lt $keys.Count; $start += 100) {
            $last = [math]::Min($start + 100, $keys.Count) - 1
            $clauses = foreach ($key in $keys[$start..$last]) {
                # The characters that mean something in a filter, as their code.
                $value = [regex]::Replace($key, '[\\*()\0]', {
                        param($match)
                        '\{0:x2}' -f [int][char]$match.Value
                    })
                "($attribute=$value)"
            }
            $searchArgs = @{ LDAPFilter = "(|$(-join $clauses))"; ErrorAction = 'Stop' }
            $found = if ($isUser) { Get-ADUser @searchArgs } else { Get-ADComputer @searchArgs }
            foreach ($object in $found) { $null = $taken.Add([string]$object.$attribute) }
        }
    } catch {
        $message = "Could not read which ${ObjectClass}s are there already: $($_.Exception.Message)"
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($message, $_.Exception),
                'ADTestExistingNotRead', $_.CategoryInfo.Category, $ObjectClass))
    }

    $approved = [System.Collections.Generic.List[object]]::new()
    $existing = [System.Collections.Generic.List[object]]::new()
    $declined = [System.Collections.Generic.List[object]]::new()
    $action = if ($isUser) { 'Create AD User' } else { 'Create AD Computer' }
    for ($index = 0; $index -lt $keys.Count; $index++) {
        $item = $Row[$index]
        $target = if ($isUser) { [string]$item.Name } else { $keys[$index] }
        if ($taken.Contains($keys[$index])) {
            $existing.Add($item)
        } elseif ($PSCmdlet.ShouldProcess($target, $action)) {
            $approved.Add($item)
        } elseif (-not $WhatIfPreference) {
            $declined.Add($item)
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'ADTestNewRow'
        Approved = $approved.ToArray()
        Existing = $existing.ToArray()
        Declined = $declined.ToArray()
    }
}
