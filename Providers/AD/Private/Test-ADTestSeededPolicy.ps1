function Test-ADTestSeededPolicy {
    <#
    .SYNOPSIS
        Tells whether this module created a Group Policy object

    .DESCRIPTION
        A Group Policy object lives outside the seed OU and has no adminDescription to carry the
        seed tag, so the marker that New-ADTestGroupPolicy writes into its comment is the proof.
        The name alone proves nothing: a real policy can share it, and the seed would replace its
        security settings and teardown would delete it. Both ask here, so they cannot disagree.

    .PARAMETER Policy
        The Group Policy object, as Get-GPO returns it.

    .PARAMETER Setting
        The definition of the seeded policy, from Get-ADTestPolicySetting.

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean. True when the comment of the policy holds the marker.

    .EXAMPLE
        Test-ADTestSeededPolicy -Policy $gpo -Setting (Get-ADTestPolicySetting -DomainDN $domainDN)

        DESCRIPTION: Asks whether the policy of the seed's name is the seed's
        OUTPUT: True for a policy with the marker in its comment
        USE CASE: Before the seed reuses a policy, and before teardown deletes one

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Policy,

        [Parameter(Mandatory = $true)]
        [object]$Setting
    )

    $description = $Policy.PSObject.Properties['Description']
    if ($null -eq $description) { return $false }
    ([string]$description.Value).Contains([string]$Setting.Marker)
}
