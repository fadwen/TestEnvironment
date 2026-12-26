function ConvertTo-TestDateText {
    <#
    .SYNOPSIS
        Copies a value with every date in it written as ISO 8601 text

    .DESCRIPTION
        ConvertTo-Json writes a date in a form of its own on each edition. PowerShell 7 writes ISO 8601.
        Windows PowerShell writes "\/Date(1798300800000)\/", and for a date from Get-Date, which carries
        members that PowerShell added, an object with the keys value, DisplayHint and DateTime. A file
        written there could not be read as one written on the other.

        This function goes through dictionaries, objects and lists, and gives back a copy in which each
        date is text, with its offset from UTC, so that both editions write the same. Every other value
        is passed on as it is, and the value that came in is not changed.

    .PARAMETER InputObject
        The value to copy

    .INPUTS
        None. A list is one value, and the pipeline would take it apart.

    .OUTPUTS
        System.Object. The copy, or the value itself when it cannot hold a date.

    .EXAMPLE
        ConvertTo-TestDateText -InputObject $report | ConvertTo-Json -Depth 10

        Gives the report as JSON with the same dates on both editions.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [AllowEmptyCollection()]
        [object]$InputObject
    )

    if ($InputObject -is [datetime] -or $InputObject -is [System.DateTimeOffset]) {
        return $InputObject.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    # The full name of the class: [PSCustomObject] is an accelerator for PSObject, and a string that came
    # through a pipeline is one as well.
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $copy = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $InputObject.PSObject.Properties) {
            $copy[$property.Name] = ConvertTo-TestDateText -InputObject $property.Value
        }
        return [PSCustomObject]$copy
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        $copy = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::Ordinal)
        foreach ($entry in $InputObject.GetEnumerator()) {
            $copy[[string]$entry.Key] = ConvertTo-TestDateText -InputObject $entry.Value
        }
        return $copy
    }

    if ($InputObject -is [System.Collections.IList]) {
        $items = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $InputObject) {
            $items.Add((ConvertTo-TestDateText -InputObject $item))
        }
        # The comma keeps a list of one item, or of none, a list.
        return , $items.ToArray()
    }

    return $InputObject
}
