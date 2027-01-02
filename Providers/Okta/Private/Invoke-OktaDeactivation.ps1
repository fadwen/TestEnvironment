function Invoke-OktaDeactivation {
    <#
    .SYNOPSIS
    Deactivates an Okta object before it is changed or deleted.

    .DESCRIPTION
    Okta changes a group rule, and deletes most objects, only when they are inactive. One that is
    listed as inactive already is left as it is, without a request.

    A refusal does not end the function. A deactivation that worked and lost its reply is refused when
    it is sent again, so only the change or the deletion that follows shows whether the object was still
    active. The refusal is in the result instead, so that the caller can name it when that request is
    refused too: it is the one that says what went wrong first.

    .PARAMETER Path
    The path of the object, without /lifecycle/deactivate.

    .PARAMETER InputObject
    The object as Okta listed it, for its status.

    .EXAMPLE
    Invoke-OktaDeactivation -Path "/api/v1/groups/rules/$($rule.id)" -InputObject $rule

    Deactivates the rule unless it is inactive.

    .INPUTS
    None.

    .OUTPUTS
    OktaDeactivation. Deactivated says whether this call deactivated the object, and Refusal is why it
    could not be, or an empty string.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType('OktaDeactivation')]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [object]$InputObject
    )

    $deactivated = $false
    $refusal = ''
    if ((Get-OktaObjectProperty -InputObject $InputObject -Path 'status') -ne 'INACTIVE') {
        try {
            $null = Invoke-OktaRequest -Method POST -Path "$Path/lifecycle/deactivate" -ErrorAction Stop
            $deactivated = $true
        } catch {
            $refusal = $_.Exception.Message
            Write-Verbose "$Path could not be deactivated: $refusal"
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'OktaDeactivation'
        Deactivated = $deactivated
        Refusal = $refusal
    }
}
