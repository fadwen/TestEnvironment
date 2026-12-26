function New-TestEnvironmentReport {
    <#
    .SYNOPSIS
        Builds the report object every Get-<Provider>EnvironmentReport returns
    .DESCRIPTION
        One shape for six providers: Provider, Target and GeneratedOn first, then whatever the
        provider adds about itself, then Counts, Sections, and one property per section holding
        its rows. Sections is the ordered list of section names, and it is what the console
        renderer, the CSV writer and the HTML writer walk, so the three formats cannot drift
        from each other or from the object a script receives with -PassThru. Counts has one
        entry per section in the same order, the number of its rows.

        A section given as $null is one that could not be read. Its rows and its count are $null in
        the report, so that it is not taken for a section that is there and empty, whose count is 0.
        One that is named in -PartialSection has rows, but not all of them could be read. The rows stay
        and the count is $null, because a number would be taken for the whole.

        The report carries the shared type name TestEnvironmentReport and, in front of it, the
        provider's own, so a script can test for either.
    .PARAMETER Provider
        The provider the report came from, as Get-TestEnvironmentProvider names it
    .PARAMETER Target
        The tenant, domain, org, instance, realm or environment the report describes
    .PARAMETER Property
        Provider-specific facts about the estate as a whole - a prefix, a licence ceiling, a
        UPN suffix - in the order they should appear
    .PARAMETER Section
        The sections, in the order they are rendered: name to rows. An empty array is an empty
        section, and $null is a section that could not be read.
    .PARAMETER PartialSection
        The names of the sections that some rows are missing from, because they could not be read
    .PARAMETER TypeName
        The provider's own type name for the report, inserted ahead of the shared one
    .INPUTS
        None.

    .OUTPUTS
        TestEnvironmentReport
    .EXAMPLE
        $sections = [ordered]@{ Users = $users; Groups = $groups }
        $facts = [ordered]@{ Prefix = 'OKTALAB' }
        New-TestEnvironmentReport -Provider Okta -Target $connection.OrgUrl -Property $facts -Section $sections

        A report with two sections, Counts of each, and Sections of ('Users', 'Groups').
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds a report object in memory and changes nothing outside it.')]
    [CmdletBinding()]
    [OutputType('TestEnvironmentReport')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Provider,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Target,

        [Parameter()]
        [System.Collections.IDictionary]$Property,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Section,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$PartialSection = @(),

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$TypeName
    )

    $report = [ordered]@{
        PSTypeName = 'TestEnvironmentReport'
        Provider = $Provider
        Target = $Target
        GeneratedOn = Get-Date
    }
    if ($Property) {
        foreach ($entry in $Property.GetEnumerator()) { $report[[string]$entry.Key] = $entry.Value }
    }

    $counts = [ordered]@{}
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $Section.GetEnumerator()) {
        $name = [string]$entry.Key
        $names.Add($name)
        if ($null -eq $entry.Value) {
            $report[$name] = $null
            $counts[$name] = $null
            continue
        }
        $rows = @($entry.Value | Where-Object { $null -ne $_ })
        $report[$name] = $rows
        $counts[$name] = if ($PartialSection -contains $name) { $null } else { $rows.Count }
    }
    $report['Counts'] = [PSCustomObject]$counts
    $report['Sections'] = $names.ToArray()

    $object = [PSCustomObject]$report
    if ($TypeName) { $object.PSObject.TypeNames.Insert(0, $TypeName) }
    return $object
}
