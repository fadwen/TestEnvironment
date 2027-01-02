function Write-OktaUnprovedWarning {
    <#
    .SYNOPSIS
    Warns about an Okta object that has a name from the seed and not its proof.

    .DESCRIPTION
    The teardown, the report and the verifier leave such an object alone. They name it here, in the
    same words for every type, because nobody else tells a person that it is still there.

    .PARAMETER Type
    The kind of object, a key of $script:OktaProvedTypeLabel.

    .PARAMETER Name
    The name of the object.

    .EXAMPLE
    Write-OktaUnprovedWarning -Type Groups -Name 'ZZ-TEST-Engineering'

    Warns that the group is left alone.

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
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$Type,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $label = $script:OktaProvedTypeLabel[$Type]
    Write-Warning ("The $label '$Name' is named like a seeded one but is not proved to be the seed's, so it " +
        'is left alone. Delete it by hand if it is.')
}
