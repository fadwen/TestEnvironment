function Get-EntraExtensionProperty {
    <#
    .SYNOPSIS
        Gets the directory extension properties an application holds

    .DESCRIPTION
        Lists the extension properties of one application. With -Settled the listing is repeated until
        several in a row agree, because for some seconds after a property is created two requests can be
        answered by two copies of the directory that hold different properties. One of the copies wins,
        and what only the other one held is gone. A single listing in that time therefore shows
        properties that will not last and leaves out ones that will.

        When the listings never agree the last one is returned. When none could be read, the error of
        the last one ends the function.

    .PARAMETER ApplicationId
        The object id of the application that owns the properties.

    .PARAMETER Connection
        The connection to read through.

    .PARAMETER Settled
        Lists until the directory agrees, instead of once. This takes at least nine seconds.

    .EXAMPLE
        Get-EntraExtensionProperty -ApplicationId $schemaApp.id -Connection $connection -Settled

        DESCRIPTION: Lists the properties of the schema application once the directory agrees on them
        OUTPUT: One object for each property, with its id and name
        USE CASE: Finding out which of the properties that were just created exist

    .INPUTS
        None.

    .OUTPUTS
        System.Object. The extensionProperty objects as Graph returns them.

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [string]$ApplicationId,

        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter()]
        [switch]$Settled
    )

    # Measured on a tenant: within 13 seconds of the last creation every listing gave the same
    # properties, and went on doing so. Four that agree span nine seconds.
    $wantedAgreement = if ($Settled) { 4 } else { 1 }
    $maximumReads = if ($Settled) { 20 } else { 1 }
    $requestArgs = @{
        Method = 'GET'
        Connection = $Connection
        Paginate = $true
        Path = "/applications/$ApplicationId/extensionProperties"
    }

    $properties = $null
    $lastNames = $null
    $agreed = 0
    $failure = $null
    foreach ($read in 1..$maximumReads) {
        if ($read -gt 1) { Start-Sleep -Seconds 3 }
        try {
            $listed = @(Invoke-EntraRequest @requestArgs)
        } catch {
            $failure = $_
            $agreed = 0
            Write-Verbose "Could not list the extension properties: $(Get-TestErrorMessage -ErrorRecord $_)"
            continue
        }

        $names = [string[]]@($listed | ForEach-Object { [string]$_.name })
        [Array]::Sort($names, [System.StringComparer]::Ordinal)
        $joinedNames = $names -join ','
        $isSame = ($null -ne $lastNames -and
            [string]::Equals($joinedNames, $lastNames, [System.StringComparison]::Ordinal))
        $agreed = if ($isSame) { $agreed + 1 } else { 1 }
        $lastNames = $joinedNames
        $properties = $listed
        if ($agreed -ge $wantedAgreement) { break }
    }

    if ($null -eq $properties) {
        $PSCmdlet.ThrowTerminatingError($failure)
    }
    if ($agreed -lt $wantedAgreement) {
        Write-Verbose "The listings of the extension properties did not agree in $maximumReads reads"
    }
    $properties
}
