function Get-OktaCredentialRecordAccount {
    <#
    .SYNOPSIS
        Gets the label of the Okta app a credential record names, when that app still exists

    .DESCRIPTION
        A credential record is kept for each org, so it can belong to another app than the one the
        caller is working with: one made with a -Label of its own. The app id in the record decides.
        The bootstrap asks before it writes over the record and the teardown before it deletes it, and
        both ask through this one function, so the two cannot come to read a record differently.

        The label is returned when the app still exists, and nothing when Okta answers 404 or the app
        is one of -SkipAppId. A record that names no app, and a lookup that fails, end the function
        with an error, because neither says whether the credential in the record still works.

    .PARAMETER Record
        The record, as the object its JSON holds.

    .PARAMETER SkipAppId
        App ids that are not another app: the one a bootstrap replaces, or the ones a teardown deleted.
        They are not asked for, because a teardown's session may have ended with the app it deleted.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The label of the app, or its id when it has no label.

    .EXAMPLE
        Get-OktaCredentialRecordAccount -Record $record -SkipAppId $removedAppIds

        DESCRIPTION: Asks Okta for the app the record names, unless the teardown deleted it
        OUTPUT: The app's label, or nothing when it is gone
        USE CASE: Given to Remove-TestCredentialRecord and Assert-TestCredentialRecordFree as -FindAccount

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [object]$Record,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SkipAppId = @()
    )

    $appId = $null
    if ($Record.PSObject.Properties['appId']) { $appId = [string]$Record.appId }
    if ([string]::IsNullOrWhiteSpace($appId)) {
        $errorArgs = @{
            Message = 'The file does not name its app.'
            ErrorId = 'OktaCredentialRecordNamesNoApp'
            Category = [System.Management.Automation.ErrorCategory]::InvalidData
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }
    if ($SkipAppId -contains $appId) { return }

    try {
        $appPath = '/api/v1/apps/{0}' -f [uri]::EscapeDataString($appId)
        $app = Invoke-OktaRequest -Method GET -Path $appPath -IgnoreStatus 404 -ErrorAction Stop
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }

    if ($null -eq $app) { return }
    if ($app.PSObject.Properties['label'] -and $app.label) { return [string]$app.label }
    $appId
}
