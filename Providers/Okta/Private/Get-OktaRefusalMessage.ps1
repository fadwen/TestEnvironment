function Get-OktaRefusalMessage {
    <#
    .SYNOPSIS
    Gets the message of a refused change or deletion, with what happened before it.

    .DESCRIPTION
    Okta changes or deletes some objects only when they are inactive, so they are deactivated first. When
    the request after that is refused, its message alone hides what a person has to know: that this run
    left the object inactive, or that the deactivation was refused before it, which is why Okta says that
    the object is active. An object that was inactive before gives the message unchanged.

    .PARAMETER ErrorRecord
    The error of the refused change or deletion, usually $_ in a catch block.

    .PARAMETER Deactivation
    What Invoke-OktaDeactivation answered for the object, or nothing when it was not asked.

    .EXAMPLE
    Get-OktaRefusalMessage -ErrorRecord $_ -Deactivation $deactivation

    Gets the message of the error, followed by the state that the deactivation left the object in.

    .INPUTS
    None.

    .OUTPUTS
    System.String.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter()]
        [AllowNull()]
        [object]$Deactivation
    )

    $state = ''
    if ($null -ne $Deactivation) {
        if ($Deactivation.Deactivated) {
            $state = 'It was deactivated before that and is inactive now.'
        } elseif ($Deactivation.Refusal) {
            $state = "It could not be deactivated before that: $($Deactivation.Refusal)"
        }
    }
    if (-not $state) {
        return $ErrorRecord.Exception.Message
    }

    "$(Get-TestErrorMessage -ErrorRecord $ErrorRecord). $state"
}
