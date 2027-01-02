function Remove-OktaObject {
    <#
    .SYNOPSIS
    Deactivates and deletes one Okta object that has to be inactive first.

    .DESCRIPTION
    Okta refuses to delete an active app, group rule, network zone, trusted origin or event hook. An
    object that is gone already counts as deleted.

    When the deletion is refused, the error also says what came before it: that this run deactivated the
    object, which is inactive now, or why it could not be deactivated. Without that the refusal says only
    that the object is active. The error is passed on as it is when the object was inactive before.

    The caller has proved that the object is the seed's and has asked for confirmation.

    .PARAMETER Path
    The path of the object.

    .PARAMETER InputObject
    The object as Okta listed it, for its status.

    .EXAMPLE
    Remove-OktaObject -Path "/api/v1/apps/$($app.id)" -InputObject $app

    Deactivates the app unless it is inactive, and deletes it.

    .INPUTS
    None.

    .OUTPUTS
    None.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Its callers ask ShouldProcess for each object, with what they call it.')]
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [object]$InputObject
    )

    $deactivation = Invoke-OktaDeactivation -Path $Path -InputObject $InputObject
    try {
        $null = Invoke-OktaRequest -Method DELETE -IgnoreStatus 404 -Path $Path -ErrorAction Stop
    } catch {
        if (-not $deactivation.Deactivated -and -not $deactivation.Refusal) {
            $PSCmdlet.ThrowTerminatingError($_)
        }

        $errorArgs = @{
            Message = Get-OktaRefusalMessage -ErrorRecord $_ -Deactivation $deactivation
            ErrorId = 'OktaObjectNotDeleted'
            Category = $_.CategoryInfo.Category
            TargetObject = $Path
            InnerException = $_.Exception
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }
}
