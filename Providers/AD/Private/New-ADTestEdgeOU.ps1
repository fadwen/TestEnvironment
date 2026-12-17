function New-ADTestEdgeOU {
    <#
    .SYNOPSIS
    Creates one organizational unit for the edge cases and returns its name.

    .DESCRIPTION
    Creates the unit for New-ADTestEdgeCase through New-ADTestOU, or uses the one of an earlier run.
    New-ADTestOU answers a failure with a record that names the unit all the same. Here it is a
    terminating error, so that an edge case without its unit is reported and not listed as created.
    The unit is not protected from deletion, because teardown removes it with the tree.

    .PARAMETER Name
    Name of the unit.

    .PARAMETER Path
    Distinguished name of the unit to create it in.

    .PARAMETER Description
    What the unit is for.

    .EXAMPLE
    New-ADTestEdgeOU -Name 'Delegated' -Path $edgeOU -Description 'Objects a group holds rights over'

    Creates the unit, or finds the one of an earlier run, and returns its distinguished name.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The distinguished name of the unit.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Description
    )

    if (-not $PSCmdlet.ShouldProcess("OU=$Name,$Path", 'Create edge case OU')) {
        return
    }

    # The error New-ADTestOU writes says what its record says, and would be a second one.
    $ouArgs = @{
        Name = $Name
        Path = $Path
        Description = $Description
        Unprotected = $true
        Confirm = $false
        ErrorAction = 'SilentlyContinue'
    }
    $result = New-ADTestOU @ouArgs
    if (-not $result.Success) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.InvalidOperationException]::new($result.Message), 'ADTestEdgeOUNotCreated',
            [System.Management.Automation.ErrorCategory]::WriteError, $result.DistinguishedName)
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }
    $result.DistinguishedName
}
