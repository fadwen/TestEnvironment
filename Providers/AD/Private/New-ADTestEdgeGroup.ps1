function New-ADTestEdgeGroup {
    <#
    .SYNOPSIS
    Creates one global security group for an edge case.

    .DESCRIPTION
    Creates the group for New-ADTestEdgeCase, or nothing when an earlier run has made it. A group of
    this name outside OU=EdgeCases is somebody else's and is an error: see Get-ADTestEdgeObject.

    .PARAMETER Name
    Common name of the group.

    .PARAMETER SamAccountName
    Account name of the group, by which an earlier run's group is found.

    .PARAMETER Path
    Distinguished name of the organizational unit to create the group in.

    .PARAMETER Description
    What makes this group an edge case.

    .EXAMPLE
    New-ADTestEdgeGroup -Name 'EdgeCase One' -SamAccountName 'EdgeCaseOne' -Path $edgeOU -Description 'One'

    Creates the group, or leaves the one of an earlier run as it is.

    .INPUTS
    None.

    .OUTPUTS
    None.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$SamAccountName,

        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Description
    )

    try {
        if (Get-ADTestEdgeObject -SamAccountName $SamAccountName -ErrorAction Stop) {
            Write-Verbose "Group already exists: $SamAccountName"
            return
        }

        $groupArgs = @{
            Name = $Name
            SamAccountName = $SamAccountName
            GroupScope = 'Global'
            GroupCategory = 'Security'
            Path = $Path
            Description = $Description
            ErrorAction = 'Stop'
        }
        if ($PSCmdlet.ShouldProcess($Name, 'Create edge case group')) {
            New-ADGroup @groupArgs
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
}
