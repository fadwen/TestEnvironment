function Get-OktaSeededGroup {
    <#
    .SYNOPSIS
        Finds the groups this module created, and only those

    .DESCRIPTION
        Okta group profiles hold nothing but a name and a description, so there is no custom
        attribute to hang a seed tag on the way there is for users. Both markers therefore
        have to live in those two fields, and both are required rather than either:

        - the name starts with the prefix and a hyphen
        - the description ends with the seed marker

        Test-OktaSeededObject holds the proof, so that a seed step that finds the name of a group taken
        asks the same question.

        Requiring both is the point. A real group could plausibly be called OKTALAB-Something
        after somebody copies a naming convention, and a real group could plausibly carry a
        description mentioning the module. A group with both was written by this module.

        Built-in groups are excluded by type: Everyone is a BUILT_IN group and deleting it is
        not possible anyway, but filtering to OKTA_GROUP keeps the intent visible.

    .PARAMETER Prefix
        The group name prefix to match

    .PARAMETER SeedMarker
        The description suffix that confirms ownership

    .PARAMETER WarnUnproven
        Writes a warning for each Okta group that has the prefix in its name and not the proof, saying
        that it is left alone. A group imported from an app or a directory gets none: the seed never
        makes one, and in a hybrid lab the seeded groups of the directory arrive that way. The
        teardown, the report and the verifier ask for the warning. The seed steps that look groups up
        do not. New-OktaGroup refuses an unproved group of a name it is about to create by itself.

    .PARAMETER UnprovenName
        A list that receives the name of each group that has the prefix in its name and not the proof, an
        imported one among them. Get-OktaSeedReference tells with it a group that is not there from one
        that is not the seed's.

    .INPUTS
        None.

    .OUTPUTS
        Array of Okta group objects

    .EXAMPLE
        Get-OktaSeededGroup -Prefix 'OKTALAB' -SeedMarker '[seed:OKTALAB]'

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prefix,

        [Parameter(Mandatory = $true)]
        [string]$SeedMarker,

        [Parameter()]
        [switch]$WarnUnproven,

        [Parameter()]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$UnprovenName
    )

    $requestArgs = @{
        Method = 'GET'
        Path = '/api/v1/groups'
        Query = @{ limit = 200; q = $Prefix }
        Paginate = $true
    }
    $groups = @(Invoke-OktaRequest @requestArgs)

    $proofArgs = @{ Type = 'Groups'; Connection = @{ Prefix = $Prefix; SeedMarker = $SeedMarker } }
    return @(foreach ($group in $groups) {
            if ($null -eq $group) { continue }
            if (Test-OktaSeededObject -InputObject $group @proofArgs) {
                $group
                continue
            }

            $name = [string](Get-OktaObjectProperty -InputObject $group -Path 'profile.name')
            if (-not (Test-OktaSeedName -Name $name @proofArgs)) { continue }
            if ($null -ne $UnprovenName) { $UnprovenName.Add($name) }
            $isOktaGroup = (Get-OktaObjectProperty -InputObject $group -Path 'type') -eq 'OKTA_GROUP'
            if ($WarnUnproven -and $isOktaGroup) { Write-OktaUnprovedWarning -Type Groups -Name $name }
        })
}
