function Split-ADTestBatch {
    <#
    .SYNOPSIS
    Splits the rows of a seed step into the batches its jobs are given.

    .DESCRIPTION
    Emits the input in consecutive batches of at most Size items, in order, each batch as one
    array. The user, manager and device steps of the AD provider hand one batch to each
    Start-Job, and a batch that unrolled into its items would start one job per item with
    one object in its argument list, and nothing would fail. Emitting each batch whole is the
    point of the function, and its tests pin it.

    .PARAMETER InputObject
    The rows to split, in the order they are to be processed. An empty array emits nothing.

    .PARAMETER Size
    The most items a batch holds, from 1 up. The last batch holds the remainder.

    .EXAMPLE
    $batches = @(Split-ADTestBatch -InputObject $users -Size 50)

    Splits the users into batches of 50; $batches[0] is the first 50 users as one array.

    .INPUTS
    None.

    .OUTPUTS
    System.Object[]. One array per batch.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$InputObject,

        [Parameter(Mandatory)]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$Size
    )

    for ($start = 0; $start -lt $InputObject.Count; $start += $Size) {
        $end = [Math]::Min($start + $Size, $InputObject.Count) - 1
        # The comma keeps the batch one object on the way out instead of unrolling it.
        , @($InputObject[$start..$end])
    }
}
