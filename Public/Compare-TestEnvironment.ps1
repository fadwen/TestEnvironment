function Compare-TestEnvironment {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Compares the people two connected providers hold, as a hybrid match would
    #>

    [CmdletBinding()]
    [OutputType('TestEnvironmentComparison')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [ValidateCount(2, 2)]
        [string[]]$Provider,

        [Parameter()]
        [switch]$Quiet
    )

    $names = @($Provider | ForEach-Object { [string]$_ })
    foreach ($name in $names) {
        if (-not $script:TestEnvironmentProvider.ContainsKey($name)) {
            $loaded = ($script:TestEnvironmentProvider.Keys | Sort-Object) -join ', '
            $errorArgs = @{
                Message = "No provider called '$name' is loaded. Available: $loaded"
                ErrorId = 'TestEnvironmentProviderNotLoaded'
                Category = [System.Management.Automation.ErrorCategory]::ObjectNotFound
                TargetObject = $name
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }
    }
    if ($names[0] -eq $names[1]) {
        $errorArgs = @{
            Message = 'Name two different providers to compare.'
            ErrorId = 'CompareSameProvider'
            Category = [System.Management.Automation.ErrorCategory]::InvalidArgument
            TargetObject = $names[0]
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }

    $snapshots = foreach ($name in $names) {
        try {
            $reader = Resolve-TestProviderCommand -NameFormat 'Get-{0}IdentitySnapshot' -Provider $name
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        try {
            & $reader
        } catch {
            $errorArgs = @{
                Message = ("Could not read the seeded people from $name. " +
                    "Both providers must be connected in this session: $($_.Exception.Message)")
                ErrorId = 'ComparePeopleNotRead'
                Category = $_.CategoryInfo.Category
                TargetObject = $name
                InnerException = $_.Exception
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }
    }

    $result = Compare-TestIdentitySnapshot -Left $snapshots[0] -Right $snapshots[1]

    if (-not $Quiet) {
        $left = $result.Left
        $right = $result.Right
        $header = "Comparing the seeded people of $($left.Provider) and $($right.Provider)"
        Write-TestMessage -Message $header -Type Header
        foreach ($snapshot in $left, $right) {
            $line = '{0}: {1} people in {2}' -f $snapshot.Provider, $snapshot.Count, $snapshot.Target
            Write-TestMessage -Message $line -Type Info
        }
        $line = ('Matched {0}: {1} by login key, {2} by display name' -f
            $result.Matched, $result.MatchedByKey, $result.MatchedByName)
        Write-TestMessage -Message $line -Type Info
        $sides = @(
            @{ Label = "Only in $($left.Provider)"; Items = $result.OnlyLeft }
            @{ Label = "Only in $($right.Provider)"; Items = $result.OnlyRight }
        )
        foreach ($side in $sides) {
            $count = @($side.Items).Count
            if ($count -eq 0) {
                Write-TestMessage -Message ('{0}: none' -f $side.Label) -Type Info
            } else {
                $sample = Format-TestEnvironmentSample -Item $side.Items
                Write-TestMessage -Message ('{0}: {1} ({2})' -f $side.Label, $count, $sample) -Type Info
            }
        }
        if (@($result.StateDifference).Count -gt 0) {
            $sample = Format-TestEnvironmentSample -Item $result.StateDifference -Limit 3
            $line = ('Enabled differs for {0}, which the seed does on purpose ({1})' -f
                @($result.StateDifference).Count, $sample)
            Write-TestMessage -Message $line -Type Info
        }
        if ($result.Passed) {
            $line = ('Names agree by codepoint for all {0} matched people whose names both sides hold.' -f
                $result.NamesCompared)
            Write-TestMessage -Message $line -Type Success
        } else {
            $sample = Format-TestEnvironmentSample -Item $result.NameMismatch -Limit 3
            $line = ('Names differ for {0} of {1} matched people: {2}' -f
                @($result.NameMismatch).Count, $result.NamesCompared, $sample)
            Write-TestMessage -Message $line -Type Error
        }
    }

    return $result
}
