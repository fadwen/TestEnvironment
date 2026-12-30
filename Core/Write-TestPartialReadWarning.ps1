function Write-TestPartialReadWarning {
    <#
    .SYNOPSIS
        Warns that a verification could not make one of the reads of a check

    .DESCRIPTION
        A verification asks for some things in parts, such as the members of one group at a time. This is the
        one text for a part that could not be read, and it says what that means for the check. After a refusal
        nobody knows what the part holds, so it is not judged. When the directory answers that the group or
        the zone is not there, what the data puts in it is missing, and the check counts it so.

    .PARAMETER What
        What was asked for: "the members of 'ZZ-TEST-Finance'"

    .PARAMETER Reason
        The message of the failure

    .PARAMETER NotFound
        The directory answered that the object does not exist

    .INPUTS
        None.

    .OUTPUTS
        None. A warning is written.

    .EXAMPLE
        Write-TestPartialReadWarning -What "the members of 'ZZ-TEST-Finance'" -Reason 'HTTP 429'

        Warns "Could not read the members of 'ZZ-TEST-Finance', so they are not judged: HTTP 429"

    .EXAMPLE
        Write-TestPartialReadWarning -What "the members of 'ZZ-TEST-Finance'" -Reason 'HTTP 404' -NotFound

        Warns that it was not found, and that what the data puts there counts as missing.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$What,

        [Parameter()]
        [AllowEmptyString()]
        [string]$Reason,

        [Parameter()]
        [switch]$NotFound
    )

    $consequence = if ($NotFound) {
        'because it was not found, so what the data puts there counts as missing'
    } else {
        'so they are not judged'
    }
    $separator = if ($NotFound) { ' ' } else { ', ' }
    Write-Warning "Could not read $What$separator${consequence}: $Reason"
}
