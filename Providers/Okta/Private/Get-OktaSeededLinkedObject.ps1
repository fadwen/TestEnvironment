function Get-OktaSeededLinkedObject {
    <#
    .SYNOPSIS
    Finds the linked object definitions the seed created.

    .DESCRIPTION
    Lists every definition of the org and emits the ones Test-OktaSeededLinkedObject proves. The report
    and the teardown both find them here, so they agree on what is seeded.

    .PARAMETER Connection
    The connection, for its Prefix and SeedMarker.

    .PARAMETER WarnUnproven
    Writes a warning for each definition that has a name from the seed data, with the prefix or without
    it, and not the proof, saying that it is left alone. A release before the prefix used the bare name.

    .EXAMPLE
    Get-OktaSeededLinkedObject -Connection (Get-OktaConnection) -WarnUnproven

    Emits the seeded definitions, and warns about one that only shares their naming.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.PSCustomObject. Each proved definition as Okta returned it.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter()]
        [switch]$WarnUnproven
    )

    $linkFile = Join-Path -Path (Get-OktaDataPath) -ChildPath 'OktaLinkedObjects.csv'
    $seedNames = @(foreach ($row in Import-Csv -LiteralPath $linkFile -Encoding UTF8) {
            $row.PrimaryName
            Get-OktaLinkedObjectName -Prefix $Connection.Prefix -Name $row.PrimaryName
        })

    $proofArgs = @{ Prefix = $Connection.Prefix; SeedMarker = $Connection.SeedMarker }
    foreach ($definition in Invoke-OktaRequest -Method GET -Path '/api/v1/meta/schemas/user/linkedObjects') {
        if ($null -eq $definition) {
            continue
        }

        if (Test-OktaSeededLinkedObject -Definition $definition @proofArgs) {
            $definition
            continue
        }

        # Deleting a definition takes every link made with it, on every user, so one that has only the
        # name is somebody else's until a person says otherwise.
        $name = [string](Get-OktaObjectProperty -InputObject $definition -Path 'primary.name')
        if ($WarnUnproven -and $seedNames -ccontains $name) {
            Write-OktaUnprovedWarning -Type LinkedObjects -Name $name
        }
    }
}
