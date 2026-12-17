function Set-ADTestSeedTag {
    <#
    .SYNOPSIS
        Stamps the seed tag onto objects this module created but did not tag at creation

    .DESCRIPTION
        Every object the AD provider creates carries the seed tag in adminDescription, because
        teardown refuses to delete anything that does not. The main seeding paths set it in the
        creation call itself, which is the right place - the object is never untagged, not even
        for an instant.

        The edge cases are the exception. New-ADTestEdgeCase creates a dozen objects across
        several nested containers, some through helpers that take no attribute hashtable, and
        threading the tag through every one of those calls would leave a thirteenth to be
        forgotten later. Sweeping the subtree once, after the fact, is the version that cannot
        rot: an object added to that function tomorrow is tagged without anybody remembering to.

        Objects already carrying the tag are left alone rather than rewritten, so this is cheap
        to call twice.

        It stamps a subtree and nothing else. The tag is what teardown takes as proof that the
        module made an object, so an object outside the seed's own tree gets it as it is created,
        where nobody else's can be mistaken for it.

        Nothing is written as an error. Teardown leaves what has no tag, so whatever was missed is in
        the result, for the step to report with its own failures.

    .PARAMETER SearchBase
        Distinguished name of a subtree to stamp, base included.

    .INPUTS
        None.

    .OUTPUTS
        ADTestSeedTagResult. Stamped, the number of objects stamped, and Failures, one error record for
        each object that could not be, or one for a search that failed.

    .EXAMPLE
        Set-ADTestSeedTag -SearchBase 'OU=EdgeCases,OU=ZZ-TEST-TestData,DC=ad,DC=contoso,DC=com'

        DESCRIPTION: Tags everything the edge cases created under their own container
        OUTPUT: The count stamped, and what could not be
        USE CASE: Called at the end of New-ADTestEdgeCase

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ADTestSeedTagResult')]
    param(
        [Parameter(Mandatory)]
        [string]$SearchBase
    )

    $tag = (Get-ADTestSeedMarker).Tag
    $stamped = 0
    $failures = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $objects = @()

    $objectArgs = @{
        Filter = '*'
        SearchBase = $SearchBase
        Properties = 'adminDescription'
        ErrorAction = 'Stop'
    }
    try {
        $objects = @(Get-ADObject @objectArgs)
    } catch {
        $message = "Could not search $SearchBase for objects without the seed tag: " +
        "$(Get-TestErrorMessage -ErrorRecord $_). Teardown will not remove one that has none."
        $failures.Add([System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new($message, $_.Exception),
                'ADTestSeedTagNotSearched', $_.CategoryInfo.Category, $SearchBase))
    }

    foreach ($object in $objects) {
        if ($object.adminDescription -eq $tag) { continue }

        if ($PSCmdlet.ShouldProcess($object.DistinguishedName, "Stamp the seed tag $tag")) {
            try {
                $adObjectArgs = @{
                    Identity = $object.DistinguishedName
                    Replace = @{ adminDescription = $tag }
                    ErrorAction = 'Stop'
                }
                Set-ADObject @adObjectArgs
                $stamped++
            } catch {
                # A failure here costs ownership proof rather than the object, so it is worth
                # naming loudly: teardown will refuse to remove whatever was missed.
                $message = "Could not stamp the seed tag on $($object.DistinguishedName): " +
                "$(Get-TestErrorMessage -ErrorRecord $_). Teardown will not remove it."
                $failures.Add([System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new($message, $_.Exception),
                        'ADTestSeedTagNotSet', $_.CategoryInfo.Category, $object.DistinguishedName))
            }
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'ADTestSeedTagResult'
        Stamped = $stamped
        Failures = $failures.ToArray()
    }
}
