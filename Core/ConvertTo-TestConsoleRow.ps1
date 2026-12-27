function ConvertTo-TestConsoleRow {
    <#
    .SYNOPSIS
        Gives a report row as the console shows it, with unknown for what was not read

    .DESCRIPTION
        A row of a report keeps a value that could not be read as $null and names it in its Unread
        property. In a table that is an empty cell, which reads as none. This function gives a copy of
        the row in which each of those values is the word unknown, without the Unread property. The row
        itself is not changed, because -PassThru returns it.

        A row that has no Unread property is passed on as it is.

    .PARAMETER InputObject
        The row, from a section of a report

    .INPUTS
        System.Management.Automation.PSObject. You can pipe the rows of a section to this function.

    .OUTPUTS
        System.Object. The row, or a copy of it.

    .EXAMPLE
        $report.Groups | ConvertTo-TestConsoleRow | Format-Table -Property Name, MemberCount

        Prints the groups, with unknown as the count of each whose members could not be read.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [PSObject[]]$InputObject
    )

    process {
        foreach ($row in $InputObject) {
            $unreadProperty = $row.PSObject.Properties['Unread']
            if ($null -eq $unreadProperty) {
                $row
                continue
            }

            $unreadNames = @($unreadProperty.Value)
            $copy = [System.Collections.Specialized.OrderedDictionary]::new(
                [System.StringComparer]::OrdinalIgnoreCase)
            foreach ($property in $row.PSObject.Properties) {
                if ($property.Name -eq 'Unread') { continue }
                $isUnread = $unreadNames -contains $property.Name
                $copy[$property.Name] = if ($isUnread) { 'unknown' } else { $property.Value }
            }
            [PSCustomObject]$copy
        }
    }
}
