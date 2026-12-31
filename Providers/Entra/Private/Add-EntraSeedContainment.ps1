function Add-EntraSeedContainment {
    <#
    .SYNOPSIS
        Places seeded objects of one type in the administrative unit of that type

    .DESCRIPTION
        Places the objects for each seed step that has any to place. It looks up the administrative unit that
        the seed made for the type and places the objects in it. A unit that does not
        exist is a warning, because teardown finds the objects by their prefix as well and
        Update-EntraContainment, the last step of a seed, places them again and reports it as an error.

        A lookup that Graph refuses ends the function with one error. A step calls it in a try and writes
        that error after its own result, so that what it created and what it had kept until then is not lost.

    .PARAMETER Type
        The type whose unit to use

    .PARAMETER ObjectId
        Directory object ids of what to place

    .PARAMETER What
        What the objects are called in messages, such as users or external identities

    .PARAMETER Connection
        Connection to use

    .PARAMETER ShowProgress
        Shows a progress bar

    .INPUTS
        None.

    .OUTPUTS
        None.

    .EXAMPLE
        Add-EntraSeedContainment -Type Users -ObjectId $ids -What 'users' -Connection $connection

        Places the users in the administrative unit for users.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Users', 'Groups', 'Devices', 'Applications')]
        [string]$Type,

        [Parameter(Mandatory)]
        [string[]]$ObjectId,

        [Parameter(Mandatory)]
        [string]$What,

        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter()]
        [switch]$ShowProgress
    )

    $unitName = '{0}{1}' -f (Get-EntraSeedMarker -Connection $Connection).Prefix, $Type
    try {
        $unitArgs = @{
            Type = 'AdministrativeUnits'
            SkipDeleted = $true
            Connection = $Connection
            ErrorAction = 'Stop'
        }
        $unit = @(Get-EntraSeededObject @unitArgs) |
            Where-Object { $_.displayName -eq $unitName } | Select-Object -First 1

        if ($unit) {
            $memberArgs = @{
                UnitId = $unit.id
                UnitName = $unit.displayName
                ObjectId = $ObjectId
                Connection = $Connection
                Activity = "Placing $What in their administrative unit"
                ShowProgress = $ShowProgress
                ErrorAction = 'Stop'
            }
            $placed = Add-EntraUnitMember @memberArgs
            Write-Verbose "Placed $placed $What in '$($unit.displayName)'"
        } else {
            Write-Warning ("No $unitName administrative unit exists, so the seeded $What are not contained. " +
                'Teardown will fall back to matching on the prefix. Run New-EntraAdministrativeUnit first.')
        }
    } catch {
        $errorArgs = @{
            Message = "The seeded $What were not placed in '$unitName': $(Get-TestErrorMessage -ErrorRecord $_)"
            ErrorId = 'EntraContainmentFailed'
            Category = [System.Management.Automation.ErrorCategory]::WriteError
            TargetObject = $unitName
            InnerException = $_.Exception
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }
}
