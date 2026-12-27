function Test-EntraNotFoundError {
    <#
    .SYNOPSIS
        Tells a Graph lookup that found nothing from one that failed

    .DESCRIPTION
        Invoke-EntraRequest raises an error for an object that does not exist, and it raises one when Graph
        refuses the read or cannot answer. The first is a clean answer. The second means that nobody knows,
        and a step that takes it for the first goes on as if the object were not there.

        The status that the request function puts on its exception separates them. An error without one,
        such as a connection that dropped, is a failed lookup.

    .PARAMETER ErrorRecord
        The error the lookup raised

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean. True when Graph answered that the object does not exist.

    .EXAMPLE
        try { Invoke-EntraRequest -Method GET -Path "/users/$id" } catch { Test-EntraNotFoundError $_ }

        DESCRIPTION: Asks whether the user was missing
        OUTPUT: True for HTTP 404, False for any other failure
        USE CASE: Every lookup whose answer decides what a step creates, reuses or removes

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $data = $ErrorRecord.Exception.Data
    $data.Contains('EntraStatusCode') -and [int]$data['EntraStatusCode'] -eq 404
}
