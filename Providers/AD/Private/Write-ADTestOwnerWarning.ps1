function Write-ADTestOwnerWarning {
    <#
    .SYNOPSIS
    Warns about seeded objects that were made without the owner in the data

    .DESCRIPTION
    Writes one warning that counts the objects and names the first three. The person that the data names
    is not seeded, which is no failure: -Tier Core leaves most owners out on purpose, and a user who could
    not be created is reported by the users step. The step puts every name into OwnersNotFound of its
    result.

    .PARAMETER Name
    The objects without an owner.

    .PARAMETER What
    What the objects are, in the singular.

    .EXAMPLE
    Write-ADTestOwnerWarning -Name 'Sales', 'Finance' -What 'group'

    Warns that two groups were made without an owner.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    None.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string[]]$Name,

        [Parameter(Mandatory)]
        [string]$What
    )

    $shown = @($Name | Select-Object -First 3) -join "', '"
    $more = ''
    if ($Name.Count -gt 3) { $more = " and $($Name.Count - 3) more" }
    Write-Warning ("$($Name.Count) $What(s) were created without the owner in the data, who is not seeded: " +
        "'$shown'$more.")
}
