function Write-TestUnreadWarning {
    <#
    .SYNOPSIS
        Warns how many reads of one kind a report could not make

    .DESCRIPTION
        The one text for the values that a report shows as unknown. A report reads many of them in one
        go, so there is one warning for each kind of read, with the number that failed, the number that
        was asked for and the first error. Nothing is written when none failed.

    .PARAMETER What
        What was read, with {0} for the number that failed and {1} for the number that was asked for:
        'members of {0} out of {1} group(s)'

    .PARAMETER UnreadCount
        How many reads failed

    .PARAMETER RequestCount
        How many reads were asked for

    .PARAMETER FirstError
        The message of the first failure

    .INPUTS
        None.

    .OUTPUTS
        None. A warning is written.

    .EXAMPLE
        $unread = @{ UnreadCount = 2; RequestCount = 90; FirstError = 'HTTP 429' }
        Write-TestUnreadWarning -What 'members of {0} out of {1} group(s)' @unread

        Warns "Could not read the members of 2 out of 90 group(s), reported as unknown. First error: HTTP 429"
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$What,

        [Parameter(Mandatory)]
        [int]$UnreadCount,

        [Parameter(Mandatory)]
        [int]$RequestCount,

        [Parameter()]
        [AllowEmptyString()]
        [string]$FirstError
    )

    if ($UnreadCount -eq 0) { return }

    $unreadText = $What -f $UnreadCount, $RequestCount
    Write-Warning "Could not read the $unreadText, reported as unknown. First error: $FirstError"
}
