function Get-EntraCredentialRecordAccount {
    <#
    .SYNOPSIS
        Gets the Entra service app a credential record names, if the app exists

    .DESCRIPTION
        The credential record and the vault secret of the Entra service app are named after the
        tenant alone, so a tenant has one service app. A second bootstrap, under another display name
        or prefix, would write over the record and the private key of the first, which would stay in
        the tenant with its granted permissions and no credential anyone holds.

        The client id in the record decides, because an application can be renamed. Its display name
        is returned when the application still exists, and nothing when Graph answers 404 or the
        application is one of -SkipClientId. A record that names no application, and a lookup that
        fails, end the function with an error, because neither says whether the credential in the
        record still works. Get-EntraServiceApp asks through this function as well, so that its status
        and a bootstrap cannot come to read a record differently.

    .PARAMETER Record
        The record, as the object its JSON holds.

    .PARAMETER Connection
        The Entra connection to ask Graph with.

    .PARAMETER SkipClientId
        Client ids that are not another app: the one a bootstrap replaces under -Force.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The display name of the application, or its client id when it has none.

    .EXAMPLE
        Get-EntraCredentialRecordAccount -Record $record -Connection $connection -SkipClientId $replacedId

        DESCRIPTION: Asks Graph for the application the record names, unless it is being replaced
        OUTPUT: The application's display name, or nothing when it is gone
        USE CASE: Given to Assert-TestCredentialRecordFree as -FindAccount by New-EntraServiceApp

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

        [Parameter(Mandatory = $true)]
        [hashtable]$Connection,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SkipClientId = @()
    )

    $clientId = $null
    if ($Record.PSObject.Properties['clientId']) { $clientId = [string]$Record.clientId }
    if ([string]::IsNullOrWhiteSpace($clientId)) {
        $errorArgs = @{
            Message = 'The record does not name its application.'
            ErrorId = 'EntraCredentialRecordNamesNoApp'
            Category = [System.Management.Automation.ErrorCategory]::InvalidData
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }
    if ($SkipClientId -contains $clientId) { return }

    $application = $null
    try {
        $requestArgs = @{
            Method = 'GET'
            Path = "/applications(appId='$($clientId.Replace("'", "''"))')"
            Query = @{ '$select' = 'id,appId,displayName' }
            Connection = $Connection
            ErrorAction = 'Stop'
        }
        $application = Invoke-EntraRequest @requestArgs
    } catch {
        # Not there is a clean answer; anything else is passed on, because the record may hold
        # the only credential of an application that still exists.
        if (-not (Test-EntraNotFoundError -ErrorRecord $_)) {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    if ($null -eq $application) { return }
    if ($application.PSObject.Properties['displayName'] -and $application.displayName) {
        return [string]$application.displayName
    }
    $clientId
}
