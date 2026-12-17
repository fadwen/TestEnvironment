function Update-ADTestOwner {
    <#
    .SYNOPSIS
        Gives seeded objects that exist the owner the data names

    .DESCRIPTION
        The directory clears managedBy and manager when the account they name is deleted, because both
        are linked attributes. A seed step makes an object with its owner and skips one that exists, so
        an owner that was deleted and created again owned nothing. Each step that writes owners calls
        this for the objects that are already there, before it creates the rest.

        One search reads the objects and one the people, both under the seed OU, and only an object
        whose owner differs from the data is written. An object without the seed tag is left alone, as
        is one whose owner is not seeded: -Tier Core leaves owners out on purpose.

        Nothing is written as an error. What failed is in the result, for the step to report with its
        own failures.

    .PARAMETER Row
        What the data says: Label, the name in the data; Name, the name in the directory; and Owner, the
        owner's name, with or without a leading CN=. A row without an owner is passed over.

    .PARAMETER ObjectClass
        The class of the objects.

    .PARAMETER Container
        The OU under the seed OU that holds them, such as 'Devices'.

    .PARAMETER Attribute
        The attribute that holds the owner.

    .INPUTS
        None.

    .OUTPUTS
        ADTestOwnerUpdate. Updated, the labels of the objects that were written, and Failures, one error
        record for each that could not be, or one for a search that failed.

    .EXAMPLE
        Update-ADTestOwner -Row $rows -ObjectClass computer -Container Devices

        DESCRIPTION: Writes the owner of each seeded computer that does not have the one in the data
        OUTPUT: The names of the computers that were changed
        USE CASE: The devices step of a repair

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('ADTestOwnerUpdate')]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Row,

        [Parameter(Mandatory)]
        [ValidateSet('computer', 'group', 'user')]
        [string]$ObjectClass,

        [Parameter(Mandatory)]
        [string]$Container,

        [Parameter()]
        [ValidateSet('managedBy', 'manager')]
        [string]$Attribute = 'managedBy'
    )

    $updated = [System.Collections.Generic.List[string]]::new()
    $failures = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $tag = (Get-ADTestSeedMarker).Tag
    $seedRoot = 'OU={0},{1}' -f $script:ADTestRootName, (Get-ADTestDomain).DomainDN
    $ignoreCase = [System.StringComparer]::OrdinalIgnoreCase
    $objectByName = [System.Collections.Generic.Dictionary[string, object]]::new($ignoreCase)
    $ownerByName = [System.Collections.Generic.Dictionary[string, string]]::new($ignoreCase)

    try {
        $objectArgs = @{
            LDAPFilter = "(objectClass=$ObjectClass)"
            SearchBase = "OU=$Container,$seedRoot"
            Properties = 'adminDescription', $Attribute
            ErrorAction = 'Stop'
        }
        foreach ($object in @(Get-ADObject @objectArgs | Where-Object { $_.adminDescription -eq $tag })) {
            $objectByName[[string]$object.Name] = $object
        }
        if ($objectByName.Count -gt 0) {
            $personArgs = @{
                Filter = '*'
                SearchBase = "OU=Users,$seedRoot"
                Properties = 'adminDescription'
                ErrorAction = 'Stop'
            }
            foreach ($person in @(Get-ADUser @personArgs | Where-Object { $_.adminDescription -eq $tag })) {
                $ownerByName[[string]$person.Name] = [string]$person.DistinguishedName
            }
        }
    } catch {
        # A search base that does not exist holds nothing to update, as on the first seed of a domain.
        if (-not (Test-ADTestNotFoundError -ErrorRecord $_)) {
            $message = "Could not compare the owners of the seeded objects in OU=${Container}: " +
            $_.Exception.Message
            $failures.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    'ADTestOwnerNotRead', $_.CategoryInfo.Category, $Container))
        }
        $objectByName.Clear()
    }

    foreach ($item in $Row) {
        $ownerName = ([string]$item.Owner) -replace '^CN=', ''
        if ([string]::IsNullOrWhiteSpace($ownerName) -or
            -not $objectByName.ContainsKey([string]$item.Name) -or
            -not $ownerByName.ContainsKey($ownerName)) {
            continue
        }
        $object = $objectByName[[string]$item.Name]
        if ($ignoreCase.Equals([string]$object.$Attribute, $ownerByName[$ownerName])) { continue }
        if (-not $PSCmdlet.ShouldProcess($item.Label, "Set the owner to $ownerName")) { continue }

        $setArgs = @{
            Identity = $object.DistinguishedName
            Replace = @{ $Attribute = $ownerByName[$ownerName] }
            ErrorAction = 'Stop'
        }
        try {
            Set-ADObject @setArgs
            $updated.Add([string]$item.Label)
        } catch {
            # The wording Invoke-ADTestTransientRetry knows, so the devices step tries a lost one again.
            $message = "Managed by error for $($item.Label): $($_.Exception.Message)"
            $failures.Add([System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new($message, $_.Exception),
                    'ADTestOwnerNotSet', $_.CategoryInfo.Category, $item.Label))
        }
    }

    [PSCustomObject]@{
        PSTypeName = 'ADTestOwnerUpdate'
        Updated = $updated.ToArray()
        Failures = $failures.ToArray()
    }
}
