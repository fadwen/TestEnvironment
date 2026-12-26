#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'ConvertTo-TestDateText' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'writes <Label> as ISO 8601 text' -ForEach @(
            @{
                Label = 'a UTC date'
                Date = [datetime]::new(2026, 12, 26, 9, 5, 7, [System.DateTimeKind]::Utc)
                Expected = '2026-12-26T09:05:07.0000000Z'
            }
            @{
                Label = 'a date with an offset'
                Date = [System.DateTimeOffset]::new(2026, 12, 26, 9, 5, 7, [timespan]::FromHours(-5))
                Expected = '2026-12-26T09:05:07.0000000-05:00'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Date = $Date; Expected = $Expected } {
                param($Date, $Expected)
                ConvertTo-TestDateText -InputObject $Date | Should-Be $Expected
            }
        }

        It 'reaches a date in an object, a dictionary and a list, and leaves the input as it was' {
            InModuleScope TestEnvironment {
                $date = [datetime]::new(2026, 12, 26, 9, 5, 7, [System.DateTimeKind]::Utc)
                $text = '2026-12-26T09:05:07.0000000Z'
                $row = [PSCustomObject]@{
                    Name = 'a'; Count = 3; Empty = $null; Facts = @{ When = $date }; Dates = @($date); None = @()
                }

                $copy = ConvertTo-TestDateText -InputObject $row

                @($copy.PSObject.Properties.Name) |
                    Should-BeCollection @('Name', 'Count', 'Empty', 'Facts', 'Dates', 'None')
                $copy.Name | Should-Be 'a'
                $copy.Count | Should-Be 3
                $null -eq $copy.Empty | Should-BeTrue
                $copy.Facts.When | Should-Be $text
                # A list of one stays a list, and so does an empty one.
                Should-HaveType -Actual $copy.Dates -Expected ([object[]])
                $copy.Dates[0] | Should-Be $text
                Should-HaveType -Actual $copy.None -Expected ([object[]])
                $copy.None.Count | Should-Be 0
                $row.Facts.When | Should-HaveType ([datetime])
                $row.Dates[0] | Should-HaveType ([datetime])
            }
        }
    }
}
