function Get-ADTestEdgeObject {
    <#
    .SYNOPSIS
    Gets the edge case object that has an account name, if it exists.

    .DESCRIPTION
    Looks for a user, group or computer by its sAMAccountName. The name is unique in the domain, so
    the search covers all of it, and what it finds can be somebody else's. Only an object under
    OU=EdgeCases is written to the output. One that is somewhere else is a terminating error, so that
    the caller does not change it or give it rights, and so is a search that failed.

    .PARAMETER SamAccountName
    The account name to look for. That of a computer ends in a dollar sign.

    .EXAMPLE
    Get-ADTestEdgeObject -SamAccountName 'EdgeCaseFgppSubjects'

    Gets the group of an earlier run, or nothing when there is none.

    .INPUTS
    None.

    .OUTPUTS
    Microsoft.ActiveDirectory.Management.ADObject. Nothing when no object has the name.
    #>
    [CmdletBinding()]
    [OutputType('Microsoft.ActiveDirectory.Management.ADObject')]
    param(
        [Parameter(Mandatory)]
        [string]$SamAccountName
    )

    try {
        $edgeRoot = ('OU={0},OU={1},{2}' -f $script:ADTestEdgeCaseOUName, $script:ADTestRootName,
            (Get-ADTestDomain).DomainDN)
        $found = Get-ADObject -Filter "SamAccountName -eq '$SamAccountName'" -ErrorAction Stop
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
    if (-not $found) { return }

    $foundDN = [string]$found.DistinguishedName
    if (-not $foundDN.EndsWith(",$edgeRoot", [System.StringComparison]::OrdinalIgnoreCase)) {
        $message = ("'$SamAccountName' already exists as '$foundDN', which is outside '$edgeRoot', so this " +
            'module did not create it. Leaving it alone.')
        $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($message), 'ADTestEdgeObjectNotOwned',
                [System.Management.Automation.ErrorCategory]::ResourceExists, $foundDN))
    }

    $found
}
