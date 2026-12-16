function Remove-AuthentikObject {
    <#
    .SYNOPSIS
        Deletes Authentik objects, several at a time, and says what became of each

    .DESCRIPTION
        Asks about each object with ShouldProcess, and deletes the confirmed ones on a worker pool:
        the instance answers one request in about a second, and within one type the order seldom
        matters. A caller whose order does matter passes -ThrottleLimit 1.

        An object that is already gone counts as deleted. A DELETE that worked and lost its reply is
        sent again and answered with a 404.

        Nothing is written as an error. A failure comes back in its result, so the caller can record
        every outcome before it reports the first one.

    .PARAMETER Item
        The objects, each with a Name to report and the Path to delete.

    .PARAMETER Kind
        What one of them is called in the confirmation, such as 'outpost'.

    .PARAMETER Connection
        The connection to use. It travels into the workers, which have none of the session's state.

    .PARAMETER ThrottleLimit
        How many are deleted at once.

    .INPUTS
        None.

    .OUTPUTS
        AuthentikObjectRemoval, one for each object that was confirmed, with Name, Success and Error.

    .EXAMPLE
        Remove-AuthentikObject -Item $items -Kind 'outpost' -Connection $connection

        DESCRIPTION: Deletes the outposts in $items, four at a time
        OUTPUT: One result for each
        USE CASE: A teardown

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('AuthentikObjectRemoval')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Item,

        [Parameter(Mandatory)]
        [string]$Kind,

        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter()]
        [ValidateRange(1, 32)]
        [int]$ThrottleLimit = 4
    )

    $approved = @(foreach ($candidate in $Item) {
            if ($PSCmdlet.ShouldProcess($candidate.Name, "Delete Authentik $Kind")) { $candidate }
        })
    if ($approved.Count -eq 0) { return }

    $parallel = @{
        InputObject = $approved
        ThrottleLimit = $ThrottleLimit
        Parameter = @{ Connection = $Connection }
    }
    foreach ($answer in @(Invoke-TestParallel @parallel -ScriptBlock {
                param($Item, $Parameter)
                $requestArgs = @{
                    Method = 'DELETE'
                    Path = $Item.Path
                    Connection = $Parameter.Connection
                    IgnoreStatus = 404
                }
                $null = Invoke-AuthentikRequest @requestArgs
            })) {
        [PSCustomObject]@{
            PSTypeName = 'AuthentikObjectRemoval'
            Name = $answer.Input.Name
            Success = [bool]$answer.Success
            Error = $answer.Error
        }
    }
}
